/*
 * Reverb network kernel for MB::Sound::GraphNode::Reverb: diffusion stages
 * and a feedback delay network (FDN), run one sample at a time so the
 * feedback loops are exactly the line delays at every buffer size, with
 * modulated delay reads and processing inside the feedback loop.
 *
 * Per sample (pos counts samples since the start of the stream):
 *
 *   1. Every LFO_STEP samples of the stream, the LFOs compute their value
 *      LFO_STEP samples ahead; in between the value ramps linearly (one add
 *      per LFO per sample), so the modulation doesn't depend on the buffer
 *      size.
 *   2. x[j] = input[j] * in_gain[j] * (1 - freeze)
 *   3. Each diffusion stage s: x[j] is written to line (s, j), read back
 *      delay[s][j] + depth * (1 + lfo) samples later (cubic interpolation
 *      when fractional), multiplied by its polarity, mixed by a normalized
 *      Hadamard matrix (fast Walsh-Hadamard transform times +diff_scale+),
 *      and shuffled: x[k] = mixed[order[s][k]].
 *   4. Without feedback the outputs are x.  With it, each FDN line j is
 *      read at its loop delay loop[j] * size + depth * lfo (the line's
 *      input that many samples ago), shimmer-pitch-shifted, filtered
 *      (damping lowpass, highpass), saturated, bit-crushed, and scaled by
 *      its gain (raised toward 1 by +freeze+): r[j].  u = x + r is mixed by
 *      a Householder reflection (u - 2 n (n . u)), shuffled into the lines'
 *      inputs (w[i] = h[order[i]]), and written.  The outputs are the lines
 *      read at their output taps tap[i] * size + depth * lfo (after the
 *      write, so a tap may be 0 samples; taps equal to the loops read the
 *      same samples as the loops).
 *   5. With dynamics on, a peak follower on the inputs ducks or gates the
 *      outputs (see rev_dynamics).
 *
 * Frequency shifters (reverb-shift-1): line j's loop read moves by
 * amount[shift_from[j]] * shift_scale[j] Hz (after shimmer, before damping),
 * where the amounts are shift_amounts signals that follow the rev_param
 * ones in #process's params (one for a plain number, one per line for a
 * range, one per element for an array), with
 * the shared single-sideband step of include/mb_freq_shift.h, one state per
 * line, plus drains after the highpass: a one-pole DC drain (shift_drain
 * Hz) and a lowpass biquad near Nyquist (shift_top, include/mb_biquad.h's
 * step).  The Hilbert network's sidebands overlap near 0 Hz and Nyquist,
 * where repeated shifts add up coherently and a lossless (frozen) loop
 * grows without them; both stay on in freeze.  Past those, an SSB shifter
 * built on a real Hilbert network is not exactly lossless (its leftover
 * sideband can add up coherently over many passes: a frozen 4 ms loop
 * shifted 300 Hz grew 4.5 dB a second), so a power guard follows each
 * shifter: one-pole power averages (shift_guard seconds) of its input and
 * output, and the output scaled by sqrt(in / out) whenever out is above in,
 * so the shifter never adds energy on average.  With a bass cut
 * (shift_low: a highpass biquad's coefficients, reverb-shift-2), only the
 * part of the line above it reaches the shifter, and the rest (lo = v -
 * highpass(v)) fades out with the shift's fade: the lows of a +/- pair
 * can't beat against each other (a kick's tail cancelling itself), and
 * energy shifted down leaves the loop there instead of folding at 0 Hz
 * into rumble.  With low_always (Reverb's low_cut:, reverb-shift-3) the
 * same highpass runs in every pass, shifting or not, and the lows are cut
 * (kept in freeze, like the in-loop highpass), so delay modulation can't
 * sweep low modes across a bass tone into a swell.  (Lows kept beside the
 * shifter fail: its output is its Hilbert network's allpass of its input,
 * so lo + shifted no longer sums to the line; the sum swelled near the
 * crossover and, guarded, turned whole lines down: mid-band T60 2.5 -> 0.3
 * s.  So the lows low_cut: keeps in freeze go through the shifter with the
 * rest.)
 * (A shimmering loop, once frozen, holds the same way; its own drain and guard:
 * SHIM_DRAIN_HZ, SHIM_GUARD_TIME.)
 * Frozen (freeze 1), the drains and the guard would let the loop fade
 * slowly, so a hold follows the drains: the loop's level (the lines' summed power there, averaged
 * over shift_guard) is taken as a reference shift_hold_wait samples after
 * freeze reaches 1 with a shift running, and every line is then scaled by
 * (reference / level) ** shift_hold_rate (a proportional control: the
 * rate is a fraction of a pass, so the level settles over a few passes
 * and never chases its own lag), at most shift_hold_boost either way, then
 * a soft limiter (hold_limit) keeps the line under shift_hold_limit.  (A
 * per-line hold matching each line's power after the drains to its power
 * before them, tried first, drifted up: averages lag a rising level, so
 * it read growth as loss and fed it, +25 dB in 20 s.)  And the diffusion
 * lines' reads (after their polarity) the same way, from diff_shift_amounts
 * more signals, diff_shift_from, and diff_shift_scale.  Off is decided by
 * value, per sample: while every amount has been 0 for longer than
 * shift_hold samples and its fade is out, its shifters don't run at all (the
 * samples are those of a network without them).  A nonzero value starts
 * them from cleared allpass states and fades the shifted read in over
 * shift_fade samples (the fade back out starts after shift_hold samples
 * of 0), so a knob leaving 0 doesn't click (see struct rev_fade).
 *
 * The diffusion stages (steps 2-3) have no feedback, so #process runs
 * them a block at a time, line by line (the same samples as the order
 * above; each LFO has its own random stream so the order of lines doesn't
 * matter), and only the feedback network one sample at a time.
 *
 * MB::Sound::FastReverb::Network.new(config) builds the state (see
 * Reverb::Network for the config Hash); #process(inputs, outputs, params)
 * runs a block.  The exact Ruby mirror is Reverb::Network::RubyKernel,
 * which does the same double operations in the same order and rounds to
 * float32 where this stores floats (ring buffers and outputs); built with
 * -ffp-contract=off so specs can compare them for exact equality.
 */
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <ruby.h>
#include "numo/narray.h"

#include "mb_ext_helpers.h"
#include "mb_freq_shift.h"
#include "mb_biquad.h"

// LFOs compute a new target every this many samples of the stream.
#define LFO_STEP 16

// Loop values and filter states below this are flushed to zero
// (subnormal arithmetic is slow).
#define REV_FLUSH 1e-30

// Parameter signals passed to #process, in order.
enum rev_param {
	P_DIFF_DEPTH = 0, // diffusion modulation depth (samples)
	P_DIFF_RATE, // diffusion modulation rate (Hz)
	P_FDN_DEPTH, // feedback modulation depth (samples)
	P_FDN_RATE, // feedback modulation rate (Hz)
	P_DAMPING, // damping lowpass cutoff (Hz; <= 0 off; ignored with per-line damping)
	P_HIGHPASS, // highpass cutoff (Hz; <= 0 off)
	P_DRIVE, // saturation drive (<= 0 off)
	P_SHIMMER, // shimmer amount (0..1)
	P_SHIMMER_RATIO, // shimmer pitch ratio (2 = an octave up)
	P_FREEZE, // freeze (0..1)
	P_SIZE, // delay scale for the FDN lines (1 = as built)
	P_CRUSH, // bit depth in the loop (<= 0 off; below 1, see CRUSH_OFF_BITS)
	P_DUCK, // wet reduction in dB while the input is above the threshold
	P_GATE, // gate hold time in seconds after the input falls below the threshold (<= 0 off)
	P_THRESHOLD, // input level (linear peak) for ducking and the gate
	P_DECAY, // the lines' gains are raised to this power (1 = as built; see set_decay)
	P_COUNT // (then the frequency shift amounts, see struct rev_net's sh_amounts)
};

// LFO shapes.
enum rev_shape {
	SHAPE_SINE = 0,
	SHAPE_TRIANGLE = 1,
	SHAPE_RANDOM = 2, // random targets, linear in between
	SHAPE_SMOOTH = 3, // random targets, smoothstep in between
};

// Saturation shapes.
enum rev_drive {
	DRIVE_SOFT = 0, // rational tanh approximation
	DRIVE_HARD = 1, // clip at +/-1
	DRIVE_FOLD = 2, // triangle wavefolder
};

struct rev_line {
	float *buf;
	uint64_t mask;
};

struct rev_lfo {
	uint64_t rng; // this LFO's random targets (so LFOs never share a stream)
	double phase;
	double value;
	double slope;
	double prev;
	double next;
	double scale; // rate multiplier
};

// Between off (0) and one bit the crush goes down from 1 + this many bits
// (below hearing) to 1, so it leaves 0 from clean: under one bit every pass
// would round to silence (RubyKernel::CRUSH_OFF_BITS).
#define CRUSH_OFF_BITS 23.0

// The shimmer's drain: below about 1 / shimmer_window the shifted grains are
// the loop's own sound again, in step with it and with each other, so there
// dry sqrt(1 - s) and wet sqrt(s) add as amplitudes, not powers: up to 1.62
// a pass, and what lies near 0 Hz grew without end wherever the line gains
// didn't make up for it.  SHIM_DRAIN_HZ is a one-pole highpass (as the
// shifters' drain) after the mix, there only as far as the loop's gain at
// SHIM_LOW_HZ, its line gains, freeze, highpass, and bass cut included,
// passes 1; under it the samples are those without a drain.  (While the lines
// shift, the shift's own drain does it.)
#define SHIM_DRAIN_HZ 5.0
#define SHIM_LOW_HZ 10.0

// The shimmer's guard: at any pitch the grains can also come back in step (they
// repeat every shimmer_window, so multiples of 20 Hz lock to it in a loop
// nothing modulates), and the same sum grows there.  Averages of
// SHIM_GUARD_TIME seconds measure the lines' power as they are read and as it
// goes back, at their gains; where more goes back than was read (ratio over
// 1), the pass, dry and shifted together, is turned down by the ratio, so
// its power dies away at the rate it would have grown.  A steady tone in a
// passive loop can read over 1 too, so that alone is no growth: the guard
// waits until the lines hold more than SHIM_OVER times the power their input
// can have left there (each pass at the lines' gains), and is whole at twice
// that.  A modulated loop's tones wander, so its runaway is rare and slow, and
// it gets SHIM_OVER_MODULATED (the :shimmer preset stays under 10).
#define SHIM_GUARD_TIME 0.1
#define SHIM_OVER 2.0
#define SHIM_OVER_MODULATED 16.0
#define SHIM_QUIET 1e-12 // (power: the guard leaves what is under -120 dB alone, and a loop it holds goes to sleep)

static double shimmer_drain(double shimmer, double freeze, double hp_hz, double gain, double low_hz, int cut)
{
	double d = sqrt(1.0 - shimmer), w = sqrt(shimmer);
	// (the mean square of d + w (sin + cos) over a grain)
	double mix = sqrt(d * d + d * w * 8.0 / M_PI + w * w * (1.0 + 2.0 / M_PI));
	double h = hp_hz > 0 ? SHIM_LOW_HZ / sqrt(SHIM_LOW_HZ * SHIM_LOW_HZ + hp_hz * hp_hz) : 1.0;
	if (cut) {
		double t = low_hz / SHIM_LOW_HZ;
		h /= sqrt(1.0 + t * t * t * t);
	}
	h += (1.0 - h) * freeze;
	double loop = (gain + (1.0 - gain) * freeze) * mix * h;
	double a = 4.0 * (loop - 1.0);
	return !(a > 0) ? 0.0 : (a > 1.0 ? 1.0 : a);
}

// When a group of frequency shifters runs (one per group: the feedback
// lines, the diffusion lines).  Off (running 0) until the shift is nonzero;
// then running, with the shifted read faded in by k / fade (k counts up one
// per sample to fade) and, once the shift has been 0 for hold samples, out
// again (k counts down; at 0 the shifters stop).  The fade is a counter, so
// every buffer size gives the same samples.
struct rev_fade {
	int running;
	long k;
	long idle;
};

// Steps +f+ one sample with shift +hz+ (NaN reads as 0).  Returns 0 while
// the shifters are off, 1 while they run, 2 on the sample they start (the
// caller clears their states).
static inline int fade_step(struct rev_fade *f, double hz, long fade, long hold)
{
	if (hz != 0 && !isnan(hz)) {
		int entered = !f->running;
		f->running = 1;
		f->idle = 0;
		if (f->k < fade) {
			f->k++;
		}
		return entered ? 2 : 1;
	}
	if (!f->running) {
		return 0;
	}
	if (f->idle < hold) {
		f->idle++;
		return 1;
	}
	if (f->k > 0) {
		f->k--;
	}
	if (f->k == 0) {
		f->running = 0;
		return 0;
	}
	return 1;
}

// The shift amount fade_step reads for a group of shifters with +k+ amounts
// +sig+ at sample +i+: the first that isn't 0 (or NaN), else 0, so the group
// runs while any line is shifted.
static inline double fade_amount(const struct mb_signal *sig, long k, long i)
{
	for (long a = 0; a < k; a++) {
		double hz = mb_signal_at(&sig[a], i);
		if (hz != 0 && !isnan(hz)) {
			return hz;
		}
	}
	return 0;
}

// True when +f+ is off and its +k+ amounts +sig+ are all constant 0s (or
// NaN): fade_step would return 0 for every sample of the block, so callers
// skip it.
static inline int fade_idle(const struct rev_fade *f, const struct mb_signal *sig, long k)
{
	if (f->running) {
		return 0;
	}
	for (long a = 0; a < k; a++) {
		if (sig[a].ptr != NULL || !(sig[a].scalar == 0 || isnan(sig[a].scalar))) {
			return 0;
		}
	}
	return 1;
}

// The crossfade from +v+ to +shifted+ at fade position +a+ (0..1).
static inline double fade_mix(double v, double shifted, double a)
{
	return a >= 1.0 ? shifted : v + a * (shifted - v);
}

// One sample of a one-pole highpass (the in-loop highpass and the shift
// drain): +state+ follows +v+ by coefficient +c+; returns the lowpassed
// part (the caller subtracts it).
static inline double onepole_lp(double *state, double c, double v)
{
	double lp = *state + c * (v - *state);
	if (fabs(lp) < REV_FLUSH) {
		lp = 0;
	}
	*state = lp;
	return lp;
}

struct rev_net {
	int ready; // set when initialize finished
	long n;
	long stages;
	int feedback;
	double sample_rate;
	uint64_t pos;
	uint64_t rng;

	struct rev_line *diff; // stages * n
	double *diff_delay; // stages * n (samples)
	double *diff_pol; // stages * n
	long *diff_order; // stages * n
	double diff_scale;

	struct rev_line *fdn; // n
	double *tap; // n (samples)
	double *loop; // n (samples)
	double *gain; // n
	double *gain0; // n: the gains as built
	double decay; // the power of gain0 that gain is
	double *normal; // n
	long *order; // n
	double *in_gain; // n
	double *damp_a; // n (per-line one-pole coefficients) or NULL
	double *damp_a0; // n: those as built, or NULL
	int damp_jot; // damp_a is Jot's design

	int diff_mod;
	int fdn_mod;
	int diff_shape;
	int fdn_shape;
	struct rev_lfo *dlfo; // stages * n
	struct rev_lfo *flfo; // n

	int drive_mode;
	double shimmer_window; // samples
	double *shim_phase; // n

	double *lp; // n damping states
	double *hp; // n highpass states

	// Coefficient caches (NAN never equals, so the first sample computes them)
	double damp_hz;
	double damp_c;
	double hp_hz;
	double hp_c;
	double crush_bits;
	double crush_q;

	// Ducking and gate (see rev_dynamics)
	int dynamics;
	double env;
	double dyn_gain;
	double hold;
	double duck_db;
	double duck_g;

	double *x; // n scratch
	double *u; // n scratch
	double *raw; // n loop reads before processing
	double *raw_d; // n their delays

	// Frequency shifters (see the top comment): the Hilbert network's
	// coefficients (2 * sh_sections), per-line scales and states (4 *
	// sh_sections + 2 doubles each, as mb_freq_shift.h keeps them)
	long sh_sections;
	double *sh_coeffs;
	long sh_amounts; // the feedback lines' shift amounts (signals in #process's params)
	long dsh_amounts; // the diffusion lines'
	long *sh_from; // n: the amount each feedback line reads
	long *dsh_from; // stages * n: the amount each diffusion line reads
	struct mb_signal *par; // P_COUNT + sh_amounts + dsh_amounts: #process's parameters
	double *sh_scale; // n
	double *sh_state; // n * (4 sections + 2)
	double *dsh_scale; // stages * n
	double *dsh_state; // stages * n * (4 sections + 2)
	double drain_c; // the DC drain's one-pole coefficient (0 off)
	double *shim_drain; // n states of the shimmer's drain (see shimmer_drain)
	double shim_drain_c;
	double shim_drain_a; // how much of it runs (0..1; 0 where the loop dies away without it)
	double shim_at[3]; // the shimmer, freeze, and highpass shim_drain_a is for
	double gain_max; // the largest line gain
	int shim_on; // the shimmer has run: its guard follows the loop from there
	double shim_read, shim_back; // the guard's averages (see SHIM_GUARD_TIME)
	double shim_guard_c;
	double shim_left; // the power the input can have left in the lines
	double loop_mean, gain_sq; // the lines' mean loop (samples) and squared gain
	double low_hz; // the bass cut's frequency
	double *drain; // n drain states
	double guard_c; // the power guard's one-pole coefficient
	double *guard; // n * 2: the line's power averages before and after the
	               // shift stage
	int top; // the top drain is on
	double top_c[5]; // its b0, b1, b2, a1, a2
	double *top_st; // n * 4: x1, x2, y1, y2
	int low; // the bass cut is on
	int low_always; // ... in every pass, not only while shifting (low_cut:)
	double low_c[5]; // its highpass's b0, b1, b2, a1, a2
	double *low_st; // n * 4: x1, x2, y1, y2
	double hold_boost; // frozen: the largest makeup gain (either way)
	double hold_limit; // frozen: the loop limiter's ceiling (0 off)
	double hold_rate; // frozen: the makeup's exponent of ref / level
	long hold_wait; // frozen: samples before the reference is taken
	long hold_count; // samples frozen and shifting so far (to hold_wait)
	double hold_level; // the loop's power (sum of the lines'), averaged
	double hold_ref; // the level the frozen loop holds
	long sh_fade; // samples
	long sh_hold; // samples
	struct rev_fade fade; // the feedback lines' shifters
	struct rev_fade dfade; // the diffusion lines' shifters
	signed char *dmode; // blk_cap: fade_step's result for each sample of a block (diffusion)
	double *dpos; // blk_cap: the diffusion fade position for each sample

	double *blk; // n * blk_cap: the block through the diffusion stages
	double *tmp; // n * blk_cap scratch
	long blk_cap;
};

static void rev_free(void *p)
{
	struct rev_net *r = p;
	if (r == NULL) {
		return;
	}
	if (r->diff) {
		for (long i = 0; i < r->stages * r->n; i++) {
			free(r->diff[i].buf);
		}
	}
	if (r->fdn) {
		for (long i = 0; i < r->n; i++) {
			free(r->fdn[i].buf);
		}
	}
	free(r->diff);
	free(r->diff_delay);
	free(r->diff_pol);
	free(r->diff_order);
	free(r->fdn);
	free(r->tap);
	free(r->loop);
	free(r->gain);
	free(r->gain0);
	free(r->normal);
	free(r->order);
	free(r->in_gain);
	free(r->damp_a);
	free(r->damp_a0);
	free(r->dlfo);
	free(r->flfo);
	free(r->shim_phase);
	free(r->lp);
	free(r->hp);
	free(r->x);
	free(r->u);
	free(r->raw);
	free(r->raw_d);
	free(r->sh_coeffs);
	free(r->sh_from);
	free(r->dsh_from);
	free(r->par);
	free(r->sh_scale);
	free(r->sh_state);
	free(r->dsh_scale);
	free(r->dsh_state);
	free(r->drain);
	free(r->shim_drain);
	free(r->top_st);
	free(r->low_st);
	free(r->guard);
	free(r->dmode);
	free(r->dpos);
	free(r->blk);
	free(r->tmp);
	free(r);
}

static size_t rev_memsize(const void *p)
{
	const struct rev_net *r = p;
	size_t total = sizeof(*r);
	if (r == NULL) {
		return 0;
	}
	if (r->diff) {
		for (long i = 0; i < r->stages * r->n; i++) {
			total += (r->diff[i].mask + 1) * sizeof(float);
		}
	}
	if (r->fdn) {
		for (long i = 0; i < r->n; i++) {
			total += (r->fdn[i].mask + 1) * sizeof(float);
		}
	}
	return total;
}

static const rb_data_type_t rev_type = {
	.wrap_struct_name = "MB::Sound::FastReverb::Network",
	.function = {
		.dmark = NULL,
		.dfree = rev_free,
		.dsize = rev_memsize,
	},
	.flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

static VALUE rev_alloc(VALUE klass)
{
	struct rev_net *r = calloc(1, sizeof(struct rev_net));
	if (r == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate a reverb network");
	}
	return TypedData_Wrap_Struct(klass, &rev_type, r);
}

static struct rev_net *rev_get(VALUE self)
{
	struct rev_net *r;
	TypedData_Get_Struct(self, struct rev_net, &rev_type, r);
	if (!r->ready) {
		rb_raise(rb_eRuntimeError, "Reverb network not initialized");
	}
	return r;
}

static void *rev_calloc(size_t count, size_t size)
{
	void *p = calloc(count ? count : 1, size);
	if (p == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate reverb state");
	}
	return p;
}

// Config value +key+ (a Symbol name) from +config+, raising if missing.
static VALUE cfg(VALUE config, const char *key)
{
	VALUE v = rb_hash_aref(config, ID2SYM(rb_intern(key)));
	if (NIL_P(v)) {
		rb_raise(rb_eArgError, "Missing reverb config :%s", key);
	}
	return v;
}

// Returns config Array +key+, checked to hold +len+ real numbers (raising
// before anything is allocated, so a bad config leaks nothing).
static VALUE cfg_array(VALUE config, const char *key, long len)
{
	VALUE ary = cfg(config, key);
	Check_Type(ary, T_ARRAY);
	if (RARRAY_LEN(ary) != len) {
		rb_raise(rb_eArgError, "Reverb config :%s needs %ld values, got %ld", key, len, RARRAY_LEN(ary));
	}
	for (long i = 0; i < len; i++) {
		VALUE v = rb_ary_entry(ary, i);
		if (!RB_FLOAT_TYPE_P(v) && !RB_INTEGER_TYPE_P(v)) {
			rb_raise(rb_eArgError, "Reverb config :%s needs numbers", key);
		}
	}
	return ary;
}

// Element +i+ of an Array checked by cfg_array.
static inline double cfg_at(VALUE ary, long i)
{
	return NUM2DBL(rb_ary_entry(ary, i));
}

// Copies config Array +key+ of +len+ numbers into a new double array.
static double *cfg_doubles(VALUE config, const char *key, long len)
{
	VALUE ary = cfg_array(config, key, len);
	double *out = rev_calloc(len, sizeof(double));
	for (long i = 0; i < len; i++) {
		out[i] = cfg_at(ary, i);
	}
	return out;
}

// Copies config Array +key+ of +len+ indices below +limit+ into a new array
// (checked before allocating).
static long *cfg_indices(VALUE config, const char *key, long len, long limit)
{
	VALUE ary = cfg_array(config, key, len);
	for (long i = 0; i < len; i++) {
		long v = NUM2LONG(rb_ary_entry(ary, i));
		if (v < 0 || v >= limit) {
			rb_raise(rb_eArgError, "Reverb config :%s index %ld out of range", key, v);
		}
	}
	long *out = rev_calloc(len, sizeof(long));
	for (long i = 0; i < len; i++) {
		out[i] = NUM2LONG(rb_ary_entry(ary, i));
	}
	return out;
}

// Allocates a zeroed ring of at least +need+ samples (a power of two).
static void line_init(struct rev_line *l, double need)
{
	if (!(need >= 0) || need > (double)(1L << 28)) {
		rb_raise(rb_eArgError, "Invalid reverb line length %f", need);
	}
	uint64_t cap = 16;
	while ((double)cap < need + 4) {
		cap <<= 1;
	}
	l->buf = rev_calloc(cap, sizeof(float));
	l->mask = cap - 1;
}

// splitmix64 (as Tone.noise_random).
static inline uint64_t rev_rand64(uint64_t *state)
{
	uint64_t z = (*state += 0x9e3779b97f4a7c15ULL);
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
	z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
	return z ^ (z >> 31);
}

// A random value in -1...1.
static inline double rev_rand(uint64_t *state)
{
	return (double)(rev_rand64(state) >> 11) * (1.0 / 9007199254740992.0) * 2.0 - 1.0;
}

// The LFO shape at +phase+ (0...1): sine (a 7th-order polynomial of the
// folded triangle, within 2e-4), triangle, or between random targets.
static inline double lfo_shape(int shape, const struct rev_lfo *l)
{
	double p = l->phase;
	switch (shape) {
		case SHAPE_SINE:
		case SHAPE_TRIANGLE: {
			double t;
			if (p < 0.25) {
				t = 4.0 * p;
			} else if (p < 0.75) {
				t = 2.0 - 4.0 * p;
			} else {
				t = 4.0 * p - 4.0;
			}
			if (shape == SHAPE_TRIANGLE) {
				return t;
			}
			double t2 = t * t;
			return t * (1.5707963267948966 - t2 * (0.6459640975062462 - t2 * (0.07969262624616703 - t2 * 0.004681754135318687)));
		}

		case SHAPE_RANDOM:
			return l->prev + (l->next - l->prev) * p;

		default: {
			double s = p * p * (3.0 - 2.0 * p);
			return l->prev + (l->next - l->prev) * s;
		}
	}
}

// sin(pi * +p+) for 0 <= p < 1 (the sine LFO's polynomial on a
// triangle 0..1..0), for power-complementary shimmer grain windows.
static inline double half_sine(double p)
{
	double t = 1.0 - fabs(2.0 * p - 1.0);
	double t2 = t * t;
	return t * (1.5707963267948966 - t2 * (0.6459640975062462 - t2 * (0.07969262624616703 - t2 * 0.004681754135318687)));
}

// Moves +l+ LFO_STEP samples ahead at +inc+ cycles per sample and sets its
// slope toward the new value (drawing random targets at each wrap).
static inline void lfo_step(struct rev_lfo *l, int shape, double inc)
{
	double target;
	l->phase = mb_finite(l->phase + inc * l->scale * LFO_STEP); // (an infinite rate would step the random shapes forever)
	if (!(l->phase < 1.0) || l->phase < 0) {
		if (shape >= SHAPE_RANDOM) {
			while (l->phase >= 1.0) {
				l->phase -= 1.0;
				l->prev = l->next;
				l->next = rev_rand(&l->rng);
			}
			if (l->phase < 0) {
				l->phase = 0;
			}
		} else {
			l->phase = mb_wrap(l->phase, 1.0);
		}
	}
	target = lfo_shape(shape, l);
	l->slope = (target - l->value) * (1.0 / LFO_STEP);
}

// Reads +l+ at +d+ samples before +pos+ (whole samples directly, else a
// 4-point Catmull-Rom spline reading one sample newer than floor(d)).
static inline double line_read(const struct rev_line *l, uint64_t pos, double d)
{
	double fl = mb_floor(d);
	uint64_t di = (uint64_t)fl;
	double t = d - fl;
	const float *b = l->buf;
	uint64_t m = l->mask;
	if (t == 0) {
		return b[(pos - di) & m];
	}
	double ym1 = b[(pos - di + 1) & m];
	double y0 = b[(pos - di) & m];
	double y1 = b[(pos - di - 1) & m];
	double y2 = b[(pos - di - 2) & m];
	double c1 = 0.5 * (y1 - ym1);
	double c2 = ym1 - 2.5 * y0 + 2.0 * y1 - 0.5 * y2;
	double c3 = 0.5 * (y2 - ym1) + 1.5 * (y0 - y1);
	return ((c3 * t + c2) * t + c1) * t + y0;
}

// Clamps a read delay to [+lo+ (1 more if fractional), capacity - 4].
static inline double clamp_delay(double d, double lo, const struct rev_line *l)
{
	double hi = (double)l->mask - 3.0;
	if (!(d >= lo)) {
		d = lo;
	}
	if (d > hi) {
		d = hi;
	}
	if (d < lo + 1.0 && d != mb_floor(d)) {
		d = lo + 1.0;
	}
	return d;
}

// Reads +l+ at delay +d+ clamped as clamp_delay(d, +lo+, l) does, with
// one floor (the same samples as line_read(l, pos, clamp_delay(d, lo,
// l))).
static inline double line_read_clamped(const struct rev_line *l, uint64_t pos, double d, double lo)
{
	double hi = (double)l->mask - 3.0;
	if (!(d >= lo)) {
		d = lo;
	}
	if (d > hi) {
		d = hi;
	}
	double fl = mb_floor(d);
	double t = d - fl;
	if (t != 0 && d < lo + 1.0) {
		d = lo + 1.0;
		fl = d;
		t = 0;
	}
	uint64_t di = (uint64_t)fl;
	const float *b = l->buf;
	uint64_t m = l->mask;
	if (t == 0) {
		return b[(pos - di) & m];
	}
	double ym1 = b[(pos - di + 1) & m];
	double y0 = b[(pos - di) & m];
	double y1 = b[(pos - di - 1) & m];
	double y2 = b[(pos - di - 2) & m];
	double c1 = 0.5 * (y1 - ym1);
	double c2 = ym1 - 2.5 * y0 + 2.0 * y1 - 0.5 * y2;
	double c3 = 0.5 * (y2 - ym1) + 1.5 * (y0 - y1);
	return ((c3 * t + c2) * t + c1) * t + y0;
}

// The saturation shape for one sample at unit small-signal gain.
static inline double drive_shape(int mode, double u)
{
	switch (mode) {
		case DRIVE_HARD:
			return u > 1.0 ? 1.0 : (u < -1.0 ? -1.0 : u);

		case DRIVE_FOLD: {
			double t = (u + 1.0) * 0.25;
			t -= mb_floor(t);
			double y = 1.0 - 4.0 * fabs(t - 0.5);
			return y;
		}

		default:
			if (u >= 3.0) {
				return 1.0;
			}
			if (u <= -3.0) {
				return -1.0;
			}
			return u * (27.0 + u * u) / (27.0 + 9.0 * u * u);
	}
}

// The frozen shifted loop's limiter: unchanged up to half of +ceiling+,
// above that the soft drive shape bends it toward +ceiling+ (0 off).
static inline double hold_limit(double v, double ceiling)
{
	double knee = 0.5 * ceiling;
	double a = fabs(v);
	if (!(ceiling > 0) || a <= knee) {
		return v;
	}
	double y = knee + knee * drive_shape(DRIVE_SOFT, (a - knee) / knee);
	return v < 0 ? -y : y;
}

// Notes the largest and the mean squared line gain (for the shimmer's drain and
// guard).
static void measure_gains(struct rev_net *r)
{
	r->gain_max = 0;
	r->gain_sq = 0;
	for (long j = 0; j < r->n; j++) {
		r->gain_max = fmax(r->gain_max, fabs(r->gain[j]));
		r->gain_sq += r->gain[j] * r->gain[j] / r->n;
	}
	r->shim_at[0] = NAN;
}

// Has every line decay +power+ times as fast as built (its RT60 over +power+):
// g ** power in every pass, and the per-line damping that keeps the reverb
// time at Nyquist the same fraction of the low one (Reverb#damping_coefficients).
// Gains are at most 1 in size, so no power from 0 up makes a loop grow; at 1
// they are the built ones exactly.
static void set_decay(struct rev_net *r, double power)
{
	r->decay = power;
	double p = isnan(power) ? 1.0 : (power > 0 ? power : 0.0);
	for (long j = 0; j < r->n; j++) {
		double g = r->gain0[j];
		r->gain[j] = p == 1.0 ? g : copysign(pow(fabs(g), p), g);
		if (r->damp_a) {
			double c = r->damp_a0[j];
			if (p != 1.0 && r->damp_jot) {
				c = 1.0 - fmin((1.0 - c) * p, 0.999);
			} else if (p != 1.0) {
				double q = pow(c / (2.0 - c), p);
				c = fmax(2.0 * q / (1.0 + q), 0.001);
			}
			r->damp_a[j] = c;
		}
	}
	measure_gains(r);
}

/*
 * call-seq:
 *   MB::Sound::FastReverb::Network.new(config) -> network
 *
 * See MB::Sound::GraphNode::Reverb::Network#kernel_config for the keys.
 */
static VALUE rev_initialize(VALUE self, VALUE config)
{
	struct rev_net *r;
	TypedData_Get_Struct(self, struct rev_net, &rev_type, r);
	if (r->n != 0) {
		rb_raise(rb_eRuntimeError, "Reverb network already initialized (or failed to)");
	}
	Check_Type(config, T_HASH);

	long n = NUM2LONG(cfg(config, "lines"));
	long stages = NUM2LONG(cfg(config, "stages"));
	if (n < 1 || n > 1024 || (n & (n - 1)) != 0) {
		rb_raise(rb_eArgError, "Reverb lines must be a power of two from 1 to 1024");
	}
	if (stages < 0 || stages > 64) {
		rb_raise(rb_eArgError, "Reverb stages must be 0 to 64");
	}

	r->sample_rate = NUM2DBL(cfg(config, "sample_rate"));
	if (!(r->sample_rate > 0)) {
		rb_raise(rb_eArgError, "Sample rate must be positive");
	}
	r->feedback = RTEST(cfg(config, "feedback"));
	r->rng = NUM2ULL(cfg(config, "seed"));
	r->diff_scale = NUM2DBL(cfg(config, "diff_scale"));
	r->diff_mod = RTEST(cfg(config, "diff_mod"));
	r->fdn_mod = RTEST(cfg(config, "fdn_mod"));
	r->diff_shape = NUM2INT(cfg(config, "diff_shape"));
	r->fdn_shape = NUM2INT(cfg(config, "fdn_shape"));
	r->drive_mode = NUM2INT(cfg(config, "drive_mode"));
	r->shimmer_window = NUM2DBL(cfg(config, "shimmer_window"));
	if (r->diff_shape < 0 || r->diff_shape > 3 || r->fdn_shape < 0 || r->fdn_shape > 3) {
		rb_raise(rb_eArgError, "Invalid LFO shape");
	}
	if (r->drive_mode < 0 || r->drive_mode > 2) {
		rb_raise(rb_eArgError, "Invalid drive mode");
	}
	if (!(r->shimmer_window >= 4)) {
		rb_raise(rb_eArgError, "Shimmer window must be at least 4 samples");
	}

	// Everything allocated below belongs to the struct at once, so rev_free
	// frees it whatever raises; rev_get refuses the network until ready.
	long sn = stages * n;
	r->stages = stages;
	r->n = n;

	r->in_gain = cfg_doubles(config, "in_gain", n);
	r->diff_delay = cfg_doubles(config, "diff_delay", sn);
	r->diff_pol = cfg_doubles(config, "diff_polarity", sn);
	r->diff_order = cfg_indices(config, "diff_order", sn, n);
	VALUE diff_cap = cfg_array(config, "diff_capacity", sn);
	r->diff = rev_calloc(sn, sizeof(struct rev_line));
	for (long i = 0; i < sn; i++) {
		line_init(&r->diff[i], cfg_at(diff_cap, i));
	}

	r->tap = cfg_doubles(config, "tap", n);
	r->loop = cfg_doubles(config, "loop", n);
	r->gain = cfg_doubles(config, "gain", n);
	r->gain0 = cfg_doubles(config, "gain", n);
	r->decay = 1.0;
	r->normal = cfg_doubles(config, "normal", n);
	r->order = cfg_indices(config, "order", n, n);
	VALUE fdn_cap = cfg_array(config, "fdn_capacity", n);
	r->fdn = rev_calloc(n, sizeof(struct rev_line));
	for (long i = 0; i < n; i++) {
		line_init(&r->fdn[i], r->feedback ? cfg_at(fdn_cap, i) : 0);
	}

	VALUE damp = rb_hash_aref(config, ID2SYM(rb_intern("damp_coeffs")));
	if (!NIL_P(damp)) {
		r->damp_a = cfg_doubles(config, "damp_coeffs", n);
		r->damp_a0 = cfg_doubles(config, "damp_coeffs", n);
		r->damp_jot = RTEST(cfg(config, "damp_jot"));
	}

	VALUE diff_scales = cfg_array(config, "diff_rate_scale", sn);
	VALUE diff_phases = cfg_array(config, "diff_phase", sn);
	VALUE fdn_scales = cfg_array(config, "fdn_rate_scale", n);
	VALUE fdn_phases = cfg_array(config, "fdn_phase", n);
	r->shim_phase = cfg_doubles(config, "shimmer_phase", n);
	r->dlfo = rev_calloc(sn, sizeof(struct rev_lfo));
	r->flfo = rev_calloc(n, sizeof(struct rev_lfo));
	for (long i = 0; i < sn; i++) {
		r->dlfo[i].scale = cfg_at(diff_scales, i);
		r->dlfo[i].phase = cfg_at(diff_phases, i);
	}
	for (long i = 0; i < n; i++) {
		r->flfo[i].scale = cfg_at(fdn_scales, i);
		r->flfo[i].phase = cfg_at(fdn_phases, i);
	}

	// Random targets for every LFO (diffusion first, then feedback), and
	// each LFO's value at sample 0
	for (long i = 0; i < sn; i++) {
		r->dlfo[i].rng = rev_rand64(&r->rng);
		r->dlfo[i].prev = rev_rand(&r->dlfo[i].rng);
		r->dlfo[i].next = rev_rand(&r->dlfo[i].rng);
		r->dlfo[i].value = lfo_shape(r->diff_shape, &r->dlfo[i]);
	}
	for (long i = 0; i < n; i++) {
		r->flfo[i].rng = rev_rand64(&r->rng);
		r->flfo[i].prev = rev_rand(&r->flfo[i].rng);
		r->flfo[i].next = rev_rand(&r->flfo[i].rng);
		r->flfo[i].value = lfo_shape(r->fdn_shape, &r->flfo[i]);
	}

	r->lp = rev_calloc(n, sizeof(double));
	r->hp = rev_calloc(n, sizeof(double));
	r->x = rev_calloc(n, sizeof(double));
	r->u = rev_calloc(n, sizeof(double));
	r->raw = rev_calloc(n, sizeof(double));
	r->raw_d = rev_calloc(n, sizeof(double));

	// Frequency shifters
	VALUE shc = cfg(config, "shift_coeffs");
	Check_Type(shc, T_ARRAY);
	long shn = RARRAY_LEN(shc);
	if (shn < 2 || shn > 2 * MB_FREQ_SHIFT_MAX_SECTIONS || (shn & 1)) {
		rb_raise(rb_eArgError, "Reverb config :shift_coeffs needs 2 to %d values (two chains of equal length)", 2 * MB_FREQ_SHIFT_MAX_SECTIONS);
	}
	r->sh_sections = shn / 2;
	r->sh_coeffs = cfg_doubles(config, "shift_coeffs", shn);
	r->sh_amounts = NUM2LONG(cfg(config, "shift_amounts"));
	r->dsh_amounts = NUM2LONG(cfg(config, "diff_shift_amounts"));
	if (r->sh_amounts < 1 || r->sh_amounts > n || r->dsh_amounts < 1 || r->dsh_amounts > (sn ? sn : 1)) {
		rb_raise(rb_eArgError, "Reverb shift amounts must be 1 to the number of lines they shift");
	}
	r->sh_from = cfg_indices(config, "shift_from", n, r->sh_amounts);
	r->dsh_from = cfg_indices(config, "diff_shift_from", sn, r->dsh_amounts);
	r->par = rev_calloc((size_t)(P_COUNT + r->sh_amounts + r->dsh_amounts), sizeof(struct mb_signal));
	r->sh_scale = cfg_doubles(config, "shift_scale", n);
	r->dsh_scale = cfg_doubles(config, "diff_shift_scale", sn);
	long sts = 4 * r->sh_sections + 2;
	r->sh_state = rev_calloc((size_t)n * sts, sizeof(double));
	r->dsh_state = rev_calloc((size_t)(sn ? sn : 1) * sts, sizeof(double));
	r->drain = rev_calloc(n, sizeof(double));
	r->shim_drain = rev_calloc(n, sizeof(double));
	r->shim_drain_c = 1.0 - exp(-2.0 * M_PI * SHIM_DRAIN_HZ / r->sample_rate);
	r->shim_at[0] = NAN;
	r->shim_guard_c = 1.0 - exp(-1.0 / (SHIM_GUARD_TIME * r->sample_rate));
	r->loop_mean = 0;
	for (long j = 0; j < n; j++) {
		r->loop_mean += r->loop[j] / n;
	}
	measure_gains(r);
	r->loop_mean = fmax(r->loop_mean, 1.0);
	r->low_hz = NUM2DBL(cfg(config, "low_hz"));
	double drain_hz = NUM2DBL(cfg(config, "shift_drain"));
	r->drain_c = drain_hz > 0 ? 1.0 - exp(-2.0 * M_PI * drain_hz / r->sample_rate) : 0.0;
	VALUE top = cfg(config, "shift_top");
	Check_Type(top, T_ARRAY);
	if (RARRAY_LEN(top) != 0 && RARRAY_LEN(top) != 5) {
		rb_raise(rb_eArgError, "Reverb config :shift_top needs 5 biquad coefficients (b0, b1, b2, a1, a2) or none");
	}
	r->top = RARRAY_LEN(top) == 5;
	if (r->top) {
		VALUE tc = cfg_array(config, "shift_top", 5);
		for (long k = 0; k < 5; k++) {
			r->top_c[k] = cfg_at(tc, k);
		}
	}
	r->top_st = rev_calloc((size_t)n * 4, sizeof(double));
	VALUE low = cfg(config, "shift_low");
	Check_Type(low, T_ARRAY);
	if (RARRAY_LEN(low) != 0 && RARRAY_LEN(low) != 5) {
		rb_raise(rb_eArgError, "Reverb config :shift_low needs 5 biquad coefficients (b0, b1, b2, a1, a2) or none");
	}
	r->low = RARRAY_LEN(low) == 5;
	if (r->low) {
		VALUE lc = cfg_array(config, "shift_low", 5);
		for (long k = 0; k < 5; k++) {
			r->low_c[k] = cfg_at(lc, k);
		}
	}
	r->low_st = rev_calloc((size_t)n * 4, sizeof(double));
	r->low_always = RTEST(cfg(config, "low_always"));
	r->hold_boost = NUM2DBL(cfg(config, "shift_hold_boost"));
	r->hold_limit = NUM2DBL(cfg(config, "shift_hold_limit"));
	r->hold_rate = NUM2DBL(cfg(config, "shift_hold_rate"));
	r->hold_wait = NUM2LONG(cfg(config, "shift_hold_wait"));
	if (!(r->hold_boost >= 1) || !(r->hold_limit >= 0) || !(r->hold_rate >= 0) || r->hold_wait < 1) {
		rb_raise(rb_eArgError, "Reverb shift hold boost must be at least 1, its limit and rate at least 0, and its wait at least 1 sample");
	}
	r->guard = rev_calloc((size_t)n * 2, sizeof(double));
	double guard_s = NUM2DBL(cfg(config, "shift_guard"));
	if (!(guard_s > 0)) {
		rb_raise(rb_eArgError, "Reverb shift guard time must be positive");
	}
	r->guard_c = 1.0 - exp(-1.0 / (guard_s * r->sample_rate));
	r->sh_fade = NUM2LONG(cfg(config, "shift_fade"));
	r->sh_hold = NUM2LONG(cfg(config, "shift_hold"));
	if (r->sh_fade < 1 || r->sh_hold < 0) {
		rb_raise(rb_eArgError, "Reverb shift fade must be at least 1 sample and the hold at least 0");
	}

	r->damp_hz = NAN;
	r->hp_hz = NAN;
	r->crush_bits = NAN;
	r->duck_db = NAN;
	r->dynamics = RTEST(cfg(config, "dynamics"));
	r->dyn_gain = 1.0;
	r->ready = 1;

	return self;
}

// Returns the float data of output +idx+ of +outputs+ (checked).
static float *out_ptr(VALUE outputs, long idx, size_t count)
{
	VALUE o = rb_ary_entry(outputs, idx);
	if (CLASS_OF(o) != numo_cSFloat || RNARRAY_NDIM(o) != 1 || !RTEST(nary_check_contiguous(o)) ||
			(size_t)RNARRAY_SHAPE(o)[0] < count) {
		rb_raise(rb_eArgError, "Output %ld must be a contiguous 1D Numo::SFloat of at least %zu samples", idx, count);
	}
	if (OBJ_FROZEN(o)) {
		rb_raise(rb_eFrozenError, "Output %ld is frozen", idx);
	}
	return (float *)(nary_get_pointer_for_write(o) + nary_get_offset(o));
}

// Ducking and the gate: a peak follower on the inputs (instant attack,
// DYN_ENV_TIME release) opens a gain that multiplies every output.
// Ducking lowers the wet sound by P_DUCK dB while the input is above
// P_THRESHOLD (falling over DUCK_FALL, recovering over DUCK_RISE); the
// gate closes the wet sound P_GATE seconds after the input falls below
// P_THRESHOLD (closing over GATE_FALL, opening over GATE_RISE): the
// classic gated reverb.
#define DYN_ENV_TIME 0.05
#define DUCK_FALL 0.01
#define DUCK_RISE 0.3
#define GATE_FALL 0.02
#define GATE_RISE 0.001
static void rev_dynamics(struct rev_net *r, const struct mb_signal *in, const struct mb_signal *par, float **out, long count)
{
	long n = r->n;
	double fs = r->sample_rate;
	double env_c = exp(-1.0 / (DYN_ENV_TIME * fs));
	double duck_fall = exp(-1.0 / (DUCK_FALL * fs));
	double duck_rise = exp(-1.0 / (DUCK_RISE * fs));
	double gate_fall = exp(-1.0 / (GATE_FALL * fs));
	double gate_rise = exp(-1.0 / (GATE_RISE * fs));

	for (long i = 0; i < count; i++) {
		double m = 0;
		for (long j = 0; j < n; j++) {
			double a = fabs(mb_signal_at(&in[j], i));
			if (a > m) {
				m = a;
			}
		}
		r->env = m > r->env ? m : r->env * env_c;
		if (r->env < REV_FLUSH) {
			r->env = 0;
		}

		double thr = mb_signal_at(&par[P_THRESHOLD], i);
		double duck = mb_signal_at(&par[P_DUCK], i);
		double gate = mb_signal_at(&par[P_GATE], i);
		int above = r->env > thr;
		double target = 1.0;
		double c;

		if (duck != r->duck_db) {
			r->duck_db = duck;
			r->duck_g = duck > 0 ? pow(10.0, -duck / 20.0) : 1.0;
		}
		if (above && duck > 0) {
			target = r->duck_g;
		}

		if (gate > 0) {
			if (above) {
				r->hold = gate * fs;
			} else if (r->hold > 0) {
				r->hold -= 1.0;
			}
			if (!(r->hold > 0)) {
				target = 0;
			}
			c = target < r->dyn_gain ? gate_fall : gate_rise;
		} else {
			c = target < r->dyn_gain ? duck_fall : duck_rise;
		}

		r->dyn_gain = target + (r->dyn_gain - target) * c;
		if (fabs(r->dyn_gain - target) < REV_FLUSH) {
			r->dyn_gain = target;
		}
		for (long j = 0; j < n; j++) {
			out[j][i] = (float)(out[j][i] * r->dyn_gain);
		}
	}
}

// The power in the feedback lines before sample +pos+: each line's mean square
// over its loop, summed.
static double lines_power(const struct rev_net *r, uint64_t pos)
{
	double sum = 0;
	for (long j = 0; j < r->n; j++) {
		const struct rev_line *l = &r->fdn[j];
		long len = (long)r->loop[j];
		double p = 0;
		for (long k = 1; k <= len; k++) {
			double v = l->buf[(pos - (uint64_t)k) & l->mask];
			p += v * v;
		}
		if (len > 0) {
			sum += p / (double)len;
		}
	}
	return sum;
}

// One bad number in the input or a parameter doesn't stay in the loop's
// filters, guards, and LFOs (see mb_finite; the lines are written without
// it).
static void rev_finite(struct rev_net *r)
{
	size_t n = (size_t)r->n;
	size_t sn = (size_t)r->stages * n;
	size_t sts = 4 * (size_t)r->sh_sections + 2;
	mb_finite_state(r->lp, n);
	mb_finite_state(r->hp, n);
	mb_finite_state(r->drain, n);
	mb_finite_state(r->shim_drain, n);
	mb_finite_state(r->shim_phase, n);
	mb_finite_state(r->guard, 2 * n);
	mb_finite_state(r->top_st, 4 * n);
	mb_finite_state(r->low_st, 4 * n);
	mb_finite_state(r->sh_state, n * sts);
	mb_finite_state(r->dsh_state, sn * sts);
	r->env = mb_finite(r->env);
	r->hold = mb_finite(r->hold);
	r->dyn_gain = isfinite(r->dyn_gain) ? r->dyn_gain : 1.0;
	r->shim_read = mb_finite(r->shim_read);
	r->shim_back = mb_finite(r->shim_back);
	r->shim_left = mb_finite(r->shim_left);
	r->hold_level = mb_finite(r->hold_level);
	r->hold_ref = mb_finite(r->hold_ref);
	for (size_t k = 0; k < sn; k++) {
		r->dlfo[k].value = mb_finite(r->dlfo[k].value);
		r->dlfo[k].slope = mb_finite(r->dlfo[k].slope);
	}
	for (size_t k = 0; k < n; k++) {
		r->flfo[k].value = mb_finite(r->flfo[k].value);
		r->flfo[k].slope = mb_finite(r->flfo[k].slope);
	}
}

/*
 * call-seq:
 *   network.process(inputs, outputs, params, count) -> outputs
 *
 * +inputs+ is an Array of one signal per line (a Numeric, nil, or an NArray
 * of at least +count+ samples, read as float32), +outputs+ an Array of one
 * contiguous Numo::SFloat per line (written), +params+ an Array of
 * P_COUNT signals (see enum rev_param), then the config's shift_amounts
 * feedback shift amounts and diff_shift_amounts diffusion ones (Hz).
 */
static VALUE rev_process(VALUE self, VALUE inputs, VALUE outputs, VALUE params, VALUE vcount)
{
	struct rev_net *r = rev_get(self);
	long n = r->n;
	long count = NUM2LONG(vcount);
	if (count < 0) {
		rb_raise(rb_eArgError, "Count must be non-negative");
	}
	Check_Type(inputs, T_ARRAY);
	Check_Type(outputs, T_ARRAY);
	Check_Type(params, T_ARRAY);
	if (RARRAY_LEN(inputs) != n || RARRAY_LEN(outputs) != n) {
		rb_raise(rb_eArgError, "Need %ld inputs and outputs", n);
	}
	long pcount = P_COUNT + r->sh_amounts + r->dsh_amounts;
	if (RARRAY_LEN(params) != pcount) {
		rb_raise(rb_eArgError, "Need %ld parameters", pcount);
	}

	// Signals (cast copies, if any, are kept alive in these Arrays, made
	// only when something was cast: the usual SFloats and Floats are read
	// where they are, so every call made two Arrays for nothing; dropouts-2)
	VALUE in_vals = Qnil;
	VALUE par_vals = Qnil;
	struct mb_signal *in = ALLOCA_N(struct mb_signal, n);
	struct mb_signal *par = r->par;
	const struct mb_signal *shift_par = par + P_COUNT;
	const struct mb_signal *dshift_par = shift_par + r->sh_amounts;
	float **out = ALLOCA_N(float *, n);
	for (long j = 0; j < n; j++) {
		VALUE v0 = rb_ary_entry(inputs, j);
		VALUE v = v0;
		mb_signal_input(&v, count, "Input", &in[j]);
		if (v != v0) {
			if (NIL_P(in_vals)) {
				in_vals = rb_ary_new();
			}
			rb_ary_push(in_vals, v);
		}
		out[j] = out_ptr(outputs, j, count);
	}
	for (long k = 0; k < pcount; k++) {
		VALUE v0 = rb_ary_entry(params, k);
		VALUE v = v0;
		mb_signal_input(&v, count, "Parameter", &par[k]);
		if (v != v0) {
			if (NIL_P(par_vals)) {
				par_vals = rb_ary_new();
			}
			rb_ary_push(par_vals, v);
		}
	}

	rev_finite(r);
	double fs = r->sample_rate;
	double *x = r->x;
	double *u = r->u;
	long stages = r->stages;
	uint64_t pos0 = r->pos;

	if (count > r->blk_cap) {
		free(r->blk);
		free(r->tmp);
		r->blk = NULL;
		r->tmp = NULL;
		r->blk_cap = 0;
		free(r->dmode);
		free(r->dpos);
		r->dmode = NULL;
		r->dpos = NULL;
		r->blk = rev_calloc((size_t)n * count, sizeof(double));
		r->tmp = rev_calloc((size_t)n * count, sizeof(double));
		r->dmode = rev_calloc(count, sizeof(signed char));
		r->dpos = rev_calloc(count, sizeof(double));
		r->blk_cap = count;
	}
	double *blk = r->blk;
	double *tmp = r->tmp;

	// The diffusion shifters' fade for each sample of the block (they run
	// line by line below, so the fade is stepped once here)
	long sts = 4 * r->sh_sections + 2;
	int dshift = 0;
	if (stages > 0 && !fade_idle(&r->dfade, dshift_par, r->dsh_amounts)) {
		for (long i = 0; i < count; i++) {
			int m = fade_step(&r->dfade, fade_amount(dshift_par, r->dsh_amounts, i), r->sh_fade, r->sh_hold);
			r->dmode[i] = (signed char)m;
			r->dpos[i] = (double)r->dfade.k / (double)r->sh_fade;
			dshift |= m;
		}
	}

	// The input on each line
	for (long j = 0; j < n; j++) {
		double *bj = blk + j * count;
		for (long i = 0; i < count; i++) {
			double freeze = mb_signal_at(&par[P_FREEZE], i);
			freeze = !(freeze > 0) ? 0 : (freeze > 1 ? 1 : freeze);
			bj[i] = mb_signal_at(&in[j], i) * r->in_gain[j] * (1.0 - freeze);
		}
	}

	// Diffusion stages, a block at a time (they have no feedback, so this
	// gives the same samples as running them one sample at a time)
	for (long s = 0; s < stages; s++) {
		struct rev_line *lines = r->diff + s * n;
		const double *delay = r->diff_delay + s * n;
		const double *pol = r->diff_pol + s * n;
		const long *order = r->diff_order + s * n;
		struct rev_lfo *lfo = r->dlfo + s * n;

		for (long j = 0; j < n; j++) {
			struct rev_line *l = &lines[j];
			const double *bj = blk + j * count;
			double *tj = tmp + j * count;
			double pj = pol[j];
			if (!r->diff_mod) {
				uint64_t di = (uint64_t)clamp_delay(delay[j], 0, l);
				for (long i = 0; i < count; i++) {
					uint64_t p = pos0 + i;
					l->buf[p & l->mask] = (float)bj[i];
					tj[i] = l->buf[(p - di) & l->mask] * pj;
				}
			} else {
				struct rev_lfo *lf = &lfo[j];
				for (long i = 0; i < count; i++) {
					uint64_t p = pos0 + i;
					if ((p % LFO_STEP) == 0) {
						lfo_step(lf, r->diff_shape, mb_signal_at(&par[P_DIFF_RATE], i) / fs);
					}
					l->buf[p & l->mask] = (float)bj[i];
					double d = delay[j] + mb_signal_at(&par[P_DIFF_DEPTH], i) * (1.0 + lf->value);
					tj[i] = line_read_clamped(l, p, d, 0) * pj;
					lf->value += lf->slope;
				}
			}

			// The line's frequency shifter (after the polarity)
			if (dshift) {
				double *st = r->dsh_state + (s * n + j) * sts;
				double scale = r->dsh_scale[s * n + j];
				const struct mb_signal *amount = &dshift_par[r->dsh_from[s * n + j]];
				struct mb_freq_shift fsh;
				mb_freq_shift_open(&fsh, r->sh_coeffs, st, r->sh_sections, 1.0, fs);
				for (long i = 0; i < count; i++) {
					int m = r->dmode[i];
					if (m == 0) {
						continue;
					}
					if (m == 2) {
						memset(st, 0, 4 * r->sh_sections * sizeof(double));
					}
					double hz = mb_signal_at(amount, i);
					double v = tj[i];
					double sv = mb_freq_shift_step(&fsh, v, hz * scale, 1.0);
					tj[i] = fade_mix(v, sv, r->dpos[i]);
				}
				mb_freq_shift_close(&fsh);
			}
		}

		// Fast Walsh-Hadamard transform across the lines, every sample
		for (long h = 1; h < n; h <<= 1) {
			for (long a = 0; a < n; a += h << 1) {
				for (long b = a; b < a + h; b++) {
					double *pb = tmp + b * count;
					double *qb = tmp + (b + h) * count;
					for (long i = 0; i < count; i++) {
						double p = pb[i];
						double q = qb[i];
						pb[i] = p + q;
						qb[i] = p - q;
					}
				}
			}
		}

		// Shuffle and scale into the block
		for (long k = 0; k < n; k++) {
			const double *src = tmp + order[k] * count;
			double *dst = blk + k * count;
			for (long i = 0; i < count; i++) {
				dst[i] = src[i] * r->diff_scale;
			}
		}
	}

	if (!r->feedback) {
		for (long j = 0; j < n; j++) {
			const double *bj = blk + j * count;
			for (long i = 0; i < count; i++) {
				out[j][i] = (float)bj[i];
			}
		}
		if (r->dynamics) {
			rev_dynamics(r, in, par, out, count);
		}
		r->pos = pos0 + count;
		RB_GC_GUARD(in_vals);
		RB_GC_GUARD(par_vals);
		return outputs;
	}

	// Whole-sample loop and tap reads when nothing moves them
	int direct = !r->fdn_mod && par[P_SIZE].ptr == NULL && par[P_SIZE].scalar == 1.0;
	long *loop_int = ALLOCA_N(long, n);
	long *tap_int = ALLOCA_N(long, n);
	if (direct) {
		for (long j = 0; j < n; j++) {
			double dl = clamp_delay(r->loop[j], 1, &r->fdn[j]);
			double dt = clamp_delay(r->tap[j], 0, &r->fdn[j]);
			if (dl != mb_floor(dl) || dt != mb_floor(dt)) {
				direct = 0;
			}
			loop_int[j] = (long)dl;
			tap_int[j] = (long)dt;
		}
	}

	// The feedback lines' frequency shifters, opened for the block (none of
	// this runs while the shift is a number 0 and they are off)
	int shift_idle = fade_idle(&r->fade, shift_par, r->sh_amounts);
	struct mb_freq_shift *fsh = ALLOCA_N(struct mb_freq_shift, n);
	for (long j = 0; !shift_idle && j < n; j++) {
		mb_freq_shift_open(&fsh[j], r->sh_coeffs, r->sh_state + j * sts, r->sh_sections, 1.0, fs);
	}

	// The feedback network, one sample at a time
	for (long i = 0; i < count; i++) {
		uint64_t pos = pos0 + i;

		double shift_a = 0;
		int shift = 0;
		if (!shift_idle) {
			shift = fade_step(&r->fade, fade_amount(shift_par, r->sh_amounts, i), r->sh_fade, r->sh_hold);
			shift_a = (double)r->fade.k / (double)r->sh_fade;
		}
		if (shift == 2) {
			// (the shifters start from cleared allpasses, so the samples
			// don't depend on when they last ran)
			for (long j = 0; j < n; j++) {
				memset(r->sh_state + j * sts, 0, 4 * r->sh_sections * sizeof(double));
				r->drain[j] = 0;
				memset(r->top_st + j * 4, 0, 4 * sizeof(double));
				if (!r->low_always) {
					memset(r->low_st + j * 4, 0, 4 * sizeof(double));
				}
				memset(r->guard + j * 2, 0, 2 * sizeof(double));
			}
		}

		double fdn_depth = mb_signal_at(&par[P_FDN_DEPTH], i);
		double freeze = mb_signal_at(&par[P_FREEZE], i);
		freeze = !(freeze > 0) ? 0 : (freeze > 1 ? 1 : freeze);

		// The frozen shifted or shimmering loop's hold: once so for
		// hold_wait samples, the loop's level is the reference, and every
		// line is made up by (ref / level) ** hold_rate (a proportional
		// control, at most hold_boost either way)
		int holding = (shift || mb_signal_at(&par[P_SHIMMER], i) > 0) && freeze >= 1.0;
		int measure = shift || freeze > 0;
		double hold_m = 1.0, level = 0;
		if (holding) {
			if (r->hold_count < r->hold_wait) {
				r->hold_count++;
				if (r->hold_count == r->hold_wait) {
					r->hold_ref = r->hold_level;
				}
			} else if (r->hold_ref > 0 && r->hold_level > 0) {
				hold_m = pow(r->hold_ref / r->hold_level, r->hold_rate);
				if (hold_m > r->hold_boost) {
					hold_m = r->hold_boost;
				} else if (hold_m * r->hold_boost < 1.0) {
					hold_m = 1.0 / r->hold_boost;
				}
			}
		} else {
			r->hold_count = 0;
		}

		if (r->fdn_mod && (pos % LFO_STEP) == 0) {
			double inc = mb_signal_at(&par[P_FDN_RATE], i) / fs;
			for (long k = 0; k < n; k++) {
				lfo_step(&r->flfo[k], r->fdn_shape, inc);
			}
		}

		double decay = mb_signal_at(&par[P_DECAY], i);
		if (decay != r->decay) {
			set_decay(r, decay);
		}

		double size = mb_signal_at(&par[P_SIZE], i);
		double damp_hz = mb_signal_at(&par[P_DAMPING], i);
		double hp_hz = mb_signal_at(&par[P_HIGHPASS], i);
		double drive = mb_signal_at(&par[P_DRIVE], i);
		double shimmer = mb_signal_at(&par[P_SHIMMER], i);
		double bits = mb_signal_at(&par[P_CRUSH], i);

		if (!(size > 0)) {
			size = 0;
		}
		if (damp_hz != r->damp_hz) {
			r->damp_hz = damp_hz;
			r->damp_c = damp_hz > 0 ? 1.0 - exp(-2.0 * M_PI * damp_hz / fs) : 1.0;
		}
		if (hp_hz != r->hp_hz) {
			r->hp_hz = hp_hz;
			r->hp_c = hp_hz > 0 ? 1.0 - exp(-2.0 * M_PI * hp_hz / fs) : 0.0;
		}
		if (bits != r->crush_bits) {
			r->crush_bits = bits;
			r->crush_q = bits > 0 ? pow(2.0, bits < 1 ? 1 + CRUSH_OFF_BITS * (1 - bits) : bits) : 0.0;
		}
		double shim_inc = 0, shim_dry = 1, shim_wet = 0;
		if (shimmer > 0) {
			if (shimmer > 1) {
				shimmer = 1;
			}
			shim_inc = (mb_signal_at(&par[P_SHIMMER_RATIO], i) - 1.0) / r->shimmer_window;
			// Equal power: the shifted grains are uncorrelated with the
			// unshifted sound
			shim_dry = sqrt(1.0 - shimmer);
			shim_wet = sqrt(shimmer);
			if (shimmer != r->shim_at[0] || freeze != r->shim_at[1] || hp_hz != r->shim_at[2]) {
				r->shim_at[0] = shimmer;
				r->shim_at[1] = freeze;
				r->shim_at[2] = hp_hz;
				r->shim_drain_a = shimmer_drain(shimmer, freeze, hp_hz, r->gain_max, r->low_hz, r->low && r->low_always);
				if (r->shim_drain_a == 0) {
					memset(r->shim_drain, 0, n * sizeof(double));
				}
			}
		} else {
			shimmer = 0;
		}

		// The shimmer's guard (see SHIM_GUARD_TIME)
		double shim_m = 1.0, pow_read = 0, pow_back = 0;
		if (shimmer > 0 && !r->shim_on) {
			r->shim_on = 1;
			r->shim_left = lines_power(r, pos);
			r->shim_read = r->shim_left;
		}
		if (r->shim_on) {
			double in_pow = 0;
			for (long j = 0; j < n; j++) {
				in_pow += blk[j * count + i] * blk[j * count + i];
			}
			double g2 = r->gain_sq + (1.0 - r->gain_sq) * freeze;
			r->shim_left += (in_pow - (1.0 - g2) * r->shim_left) / r->loop_mean;
			double over = r->fdn_mod && fdn_depth > 0 ? SHIM_OVER_MODULATED : SHIM_OVER;
			if (shimmer > 0 && r->shim_back > r->shim_read && r->shim_read > over * (r->shim_left + SHIM_QUIET)) {
				double x = r->shim_read / (over * (r->shim_left + SHIM_QUIET)) - 1.0;
				shim_m = 1.0 - (1.0 - r->shim_read / r->shim_back) * (x > 1.0 ? 1.0 : x);
			}
		}

		// Loop reads and in-loop processing
		for (long j = 0; j < n; j++) {
			struct rev_line *l = &r->fdn[j];
			double v, d = 0;
			if (direct) {
				v = l->buf[(pos - loop_int[j]) & l->mask];
			} else {
				double mod = r->fdn_mod ? fdn_depth * r->flfo[j].value : 0.0;
				d = clamp_delay(r->loop[j] * size + mod, 1, l);
				v = line_read(l, pos, d);
			}
			r->raw[j] = v;
			r->raw_d[j] = d;

			if (shimmer > 0) {
				if (direct) {
					d = (double)loop_int[j];
				}
				double ph = r->shim_phase[j] - shim_inc;
				ph -= mb_floor(ph);
				r->shim_phase[j] = ph;
				double ph2 = ph + 0.5;
				if (ph2 >= 1.0) {
					ph2 -= 1.0;
				}
				double w = r->shimmer_window;
				double s1 = line_read_clamped(l, pos, d + w * ph, 1);
				double s2 = line_read_clamped(l, pos, d + w * ph2, 1);
				// Power-complementary grain windows sin(pi ph), sin(pi ph2)
				double shifted = s1 * half_sine(ph) + s2 * half_sine(ph2);
				v = v * shim_dry + shifted * shim_wet;
				if (r->shim_drain_a > 0 && !(shift && r->drain_c > 0)) {
					v -= onepole_lp(&r->shim_drain[j], r->shim_drain_c, v) * r->shim_drain_a;
				}
			}
			if (r->shim_on) {
				double back = v * (r->gain[j] + (1.0 - r->gain[j]) * freeze);
				pow_read += r->raw[j] * r->raw[j];
				pow_back += back * back;
				v *= shim_m;
			}

			double *pw = r->guard + 2 * j;
			// The bass cut: while shifting (shift_low_cut:) only the part
			// above it is shifted, and the rest fades out with the shift
			// (hi + lo is v exactly, so the fade starts from v); always on
			// (low_cut:) the rest is cut in every pass, kept in freeze
			// like the other in-loop filters, and shifted with the rest
			int cut = r->low && (shift || r->low_always);
			double hi = v, lo = 0;
			if (cut) {
				double *t = r->low_st + j * 4;
				const double *k = r->low_c;
				hi = biquad_filter(k[0], k[1], k[2], k[3], k[4], v, t[0], t[1], t[2], t[3]);
				t[1] = t[0];
				t[0] = v;
				t[3] = t[2];
				t[2] = hi;
				lo = v - hi;
			}
			if (shift) {
				if (r->low_always) {
					hi += lo * freeze;
				}
				double sv = mb_freq_shift_step(&fsh[j], hi, mb_signal_at(&shift_par[r->sh_from[j]], i) * r->sh_scale[j], 1.0);
				double w = fade_mix(hi, sv, shift_a);
				if (r->low && !r->low_always) {
					w = lo * (1.0 - shift_a) + w;
				}
				onepole_lp(&pw[0], r->guard_c, v * v);
				double po = onepole_lp(&pw[1], r->guard_c, w * w);
				v = po > pw[0] ? w * sqrt(pw[0] / po) : w;
			} else if (cut) {
				v = hi + lo * freeze;
			}

			double c = r->damp_a ? r->damp_a[j] : r->damp_c;
			if (c < 1.0) {
				double lp = onepole_lp(&r->lp[j], c, v);
				v = lp + (v - lp) * freeze;
			}

			if (r->hp_c > 0) {
				double hp = onepole_lp(&r->hp[j], r->hp_c, v);
				v = v - hp * (1.0 - freeze);
			}

			// The shift's DC drain: energy shifted down collects between
			// 0 Hz and the shift (it folds back up off 0 Hz every pass)
			if (shift && r->drain_c > 0) {
				double dc = onepole_lp(&r->drain[j], r->drain_c, v);
				v = v - dc * shift_a;
			}
			if (shift && r->top) {
				double *t = r->top_st + j * 4;
				const double *k = r->top_c;
				double y = biquad_filter(k[0], k[1], k[2], k[3], k[4], v, t[0], t[1], t[2], t[3]);
				t[1] = t[0];
				t[0] = v;
				t[3] = t[2];
				t[2] = y;
				v = fade_mix(v, y, shift_a);
			}
			if (holding) {
				// Frozen, the loop holds (see the top comment)
				v = hold_limit(v * hold_m, r->hold_limit);
			}
			if (measure) {
				level += v * v;
			}

			if (drive > 0) {
				v = drive_shape(r->drive_mode, v * drive) / drive;
			}

			// Quantized toward zero, so a decaying loop can't get stuck
			// on a level (rounding to nearest could hold x when
			// x * gain rounds back to x: a limit cycle)
			if (r->crush_q > 0) {
				double t = v * r->crush_q;
				t = t < 0 ? -mb_floor(-t) : mb_floor(t);
				v = t / r->crush_q;
			}

			double g = r->gain[j];
			g += (1.0 - g) * freeze;
			u[j] = blk[j * count + i] + v * g;
		}

		if (r->shim_on) {
			onepole_lp(&r->shim_read, r->shim_guard_c, pow_read);
			onepole_lp(&r->shim_back, r->shim_guard_c, pow_back);
		}
		if (measure) {
			onepole_lp(&r->hold_level, r->guard_c, level);
		} else {
			// (a level left from an earlier freeze would be the next one's
			// reference, and pull a tail long gone back up)
			r->hold_level = 0;
		}

		// Householder reflection, shuffle, write
		double dot = 0;
		for (long j = 0; j < n; j++) {
			dot += r->normal[j] * u[j];
		}
		double twice = 2.0 * dot;
		for (long j = 0; j < n; j++) {
			x[j] = u[j] - r->normal[j] * twice;
		}
		for (long j = 0; j < n; j++) {
			struct rev_line *l = &r->fdn[j];
			double w = x[r->order[j]];
			// (subnormal tails are slow everywhere they're read)
			l->buf[pos & l->mask] = fabs(w) < REV_FLUSH ? 0.0f : mb_finitef((float)w);
		}

		// Output taps
		for (long j = 0; j < n; j++) {
			struct rev_line *l = &r->fdn[j];
			if (direct) {
				out[j][i] = l->buf[(pos - tap_int[j]) & l->mask];
			} else {
				double mod = r->fdn_mod ? fdn_depth * r->flfo[j].value : 0.0;
				double d = r->tap[j] * size + mod;
				if (r->tap[j] == r->loop[j] && d == r->raw_d[j]) {
					// The loop read the same sample (delays >= 1 read before
					// and after this sample's write alike)
					out[j][i] = (float)r->raw[j];
				} else {
					out[j][i] = (float)line_read_clamped(l, pos, d, 0);
				}
			}
		}

		if (r->fdn_mod) {
			for (long k = 0; k < n; k++) {
				r->flfo[k].value += r->flfo[k].slope;
			}
		}
	}
	for (long j = 0; !shift_idle && j < n; j++) {
		mb_freq_shift_close(&fsh[j]);
	}

	if (r->dynamics) {
		rev_dynamics(r, in, par, out, count);
	}
	r->pos = pos0 + count;

	RB_GC_GUARD(in_vals);
	RB_GC_GUARD(par_vals);
	return outputs;
}

/*
 * call-seq:
 *   network.position -> Integer
 *
 * Samples processed since the network was created.
 */
static VALUE rev_position(VALUE self)
{
	return ULL2NUM(rev_get(self)->pos);
}

/*
 * call-seq:
 *   network.lfo_values -> [diffusion values, feedback values]
 *
 * The LFOs' current values (for specs and plots).
 */
static VALUE rev_lfo_values(VALUE self)
{
	struct rev_net *r = rev_get(self);
	VALUE d = rb_ary_new_capa(r->stages * r->n);
	VALUE f = rb_ary_new_capa(r->n);
	for (long i = 0; i < r->stages * r->n; i++) {
		rb_ary_push(d, DBL2NUM(r->dlfo[i].value));
	}
	for (long i = 0; i < r->n; i++) {
		rb_ary_push(f, DBL2NUM(r->flfo[i].value));
	}
	return rb_ary_new_from_args(2, d, f);
}

void Init_fast_reverb(void)
{
	VALUE mMB = rb_define_module("MB");
	VALUE mSound = rb_define_module_under(mMB, "Sound");
	VALUE mFastReverb = rb_define_module_under(mSound, "FastReverb");
	VALUE cNetwork = rb_define_class_under(mFastReverb, "Network", rb_cObject);

	rb_define_alloc_func(cNetwork, rev_alloc);
	rb_define_method(cNetwork, "initialize", rev_initialize, 1);
	rb_define_method(cNetwork, "process", rev_process, 4);
	rb_define_method(cNetwork, "position", rev_position, 0);
	rb_define_method(cNetwork, "lfo_values", rev_lfo_values, 0);

	rb_define_const(mFastReverb, "LFO_STEP", INT2NUM(LFO_STEP));
	rb_define_const(mFastReverb, "PARAM_COUNT", INT2NUM(P_COUNT));
}
