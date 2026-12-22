/*
 * MB::Sound::FastPlan: the executor of the plan layer (lib/mb/sound/plan.rb),
 * a small register machine for audio.  A plan is a region of a GraphNode
 * graph (Multipliers, Mixers, Constants, oscillators, ...) described by its
 * nodes as a list of ops (MB::Sound::Plan::Op) and lowered to Int32 words
 * (MB::Sound::Plan::Program#lower).  One call runs every op over one block,
 * so a region costs one Ruby->C call instead of one #sample call per node
 * (and per Tee branch).
 *
 * Registers hold a block of float32 samples (or complex float32 pairs).
 * Each register is a scratch slot, a boundary input buffer (read in place),
 * a Constant's param (a value filled into its slot, or its buffer), or the
 * output buffer.  Ops work on whole blocks (block-at-a-time; a per-sample
 * loop mode for feedback regions is a planned extension, see plan.rb).
 *
 * Every op does exactly the float operations of the node it replaces, in
 * the same order (Numo's and FastArithmetic's arithmetic, with real
 * operands promoted to (x, +0.0) for complex results; FastSound.oscillate's
 * and FastSynth.oscillate_bl's loops through the shared headers), so plans
 * give the same samples as the unfused graph.  Each product and sum is its
 * own statement, so no compiler contracts them into FMAs.  The Ruby mirror
 * is Plan::Program#run_ruby (each op's #run_ruby).
 *
 * Oscillator state stays in the Tone's State object (its Arrays are read
 * and written as the kernels do), and phase jumps (reset inputs) call the
 * Tone's own Ruby (Tone#plan_reset), so planned and unplanned blocks can
 * alternate and resets cost what they cost unplanned.
 *
 * FastPlan.run(words, scalars, objects, inputs, params, scratch, out, count)
 *   words:   Int32 NArray: [nregs, nslots, then 4 words per register
 *            (kind, index, complex, slot), then the ops]
 *   scalars: DFloat NArray of compile-time numbers (Consts as re, im pairs;
 *            tone settings)
 *   objects: Array of Ruby objects for ops (per tone: [tone, state, freq,
 *            width])
 *   inputs:  Array of the boundary inputs' NArrays (nil: an optional input
 *            that ended)
 *   params:  Array of Constant values (Numeric) or buffers (NArray)
 *   scratch: SFloat NArray of nslots * stride floats (stride >= 2 * count)
 *   out:     SFloat or SComplex NArray of at least +count+ samples
 */
#include <stdint.h>
#include <string.h>
#include <math.h>
#include <complex.h>

#include <ruby.h>
#include "numo/narray.h"

#include "mb_ext_helpers.h"
#include "mb_osc_shapes.h"
#include "mb_phase.h"
#include "mb_bl_osc.h"
#include "mb_clip_shape.h"
#include "mb_vec_sine.h"
#include "mb_vec_sine_osc.h"
#include "mb_envelope.h"
#include "mb_smooth.h"
#include "mb_vec_exp2.h"
#include "mb_jump_step.h"
#include "mb_calculus.h"

#include "mb_filter_bank.h"
#include "plan_filters.h"

// The most lanes FastPlan.run_lanes takes at once.
#define MB_PLAN_MAX_LANES 64

// Register kinds (Plan::Program::REG_KINDS).  REG_HELD is a param whose
// number, while it holds (a Numeric in params), operands that take a
// number read as that double (a knob or Constant: GraphNode::Held), so a
// holding knob plays bit for bit as the number written in its place; its
// register is filled as REG_PARAM's is, for every other reader.
// REG_INPUT_HELD is a boundary input from a knob or Constant: its buffer as
// REG_INPUT's, and its number (a Float while it holds, else nil) at
// params[the slot word] (Plan::Op::Input#held_index), read as REG_HELD's.
enum { REG_SLOT = 0, REG_INPUT = 1, REG_PARAM = 2, REG_OUT = 3, REG_HELD = 4, REG_INPUT_HELD = 5 };

// Opcodes (Plan::Program::OPCODES)
enum {
	OP_FILL = 1,  // dst, sc                     dst = (re, im) of scalars[sc]
	OP_MUL,       // dst, a, b                   dst = a * b
	OP_MULS,      // dst, a, sc                  dst = c * a
	OP_ADD,       // dst, a, b                   dst = a + b
	OP_ADDS,      // dst, a, sc                  dst = c + a
	OP_DIV,       // dst, a, b                   dst = a / b (real)
	OP_DIVS,      // dst, a, sc                  dst = a / c (real)
	OP_POW,       // dst, a, b                   dst = pow(a, b) (real)
	OP_PART,      // dst, a, which               dst = real (0) or imag (1) part of a
	OP_TONE,      // see run_tone
	OP_COPY,      // dst, a, 0                   dst = a
	OP_SHAPE,     // dst, a, object, sc          dst = shaper(a) (FastClip.shape); object: state Array; sc: mode, p1, p2, antialias
	OP_NOTE_FREQ, // dst, a, object, fast        dst = frequency of note numbers a (FastSound.number_to_freq) in the tuning object's current note/frequency; fast 1: mb_vec_note_freq (MB::Sound.precision :fast)
	OP_EVENTS,    // dst, object, 0              dst = the event list object rendered (see run_events)
	OP_KEEP,      // dst, a, object              object [target, name]: target's ivar name (or Hash key) = last sample of a; dst unused
	OP_ENVELOPE,  // see run_envelope
	OP_SMOOTH,    // dst, a, object, reset       dst = a smoothed (see run_smooth); object [smoother, jumps]; reset a register or -1
	OP_MAX,       // dst, a, b                   dst = Numo::SFloat.maximum(a, b) (real)
	OP_POWF,      // dst, a, b                   dst = a ** b by mb_vec_pow (MB::Sound.precision :fast, a Constant or Knob base)
	OP_SVF,       // dst, a, fc, q, g, object, sc  dst = Filter::SVF on a (plan_filters.c); fc/q/g registers or -1 (scalars sc[0..2]); sc[3]: remember the gain; object: the Filter::SVF
	OP_FOUR_POLE, // dst, a, fc, res, object, sc, drv   dst = GraphNode::FourPole on a (plan_filters.c); fc/res registers or -1 (scalars sc[15], sc[16]); sc[0..14] settings; object: the Filter::FourPole; drv a live drive register or -1 (sc[2])
	OP_BIQUAD,    // dst, a, cut, q, object, type  dst = Filter::Cookbook (structure: :biquad) on a (plan_biquad.c); cut/q registers; object: the Filter::Cookbook
	OP_CLIP,      // dst, a, sc                  dst = Numo clip of a to (float)sc[0]..(float)sc[1] (NaN stays NaN)
	OP_EXP,       // dst, a, 0                   dst = (float)exp((double)a) (Numo::NMath.exp on an SFloat)
	OP_TIME_SCALE,// dst, a, sc                  dst = SQ80::TimeScale#time of a: sc [kind (0 velocity, 1 key), seconds, amount]
	OP_SAMPLE_HOLD,// dst, trig, src, object     dst = GraphNode::SampleHold (see run_sample_hold); src -1: random draws
	OP_UNARY,     // dst, a, fn                  dst = fn(a) (see run_unary; Plan::Op::Unary)
	OP_TAP,       // dst, a, object              object [buffer]: buffer[0...n] = a (Plan::Op::Tap); dst unused
	OP_DYNAMICS,  // dst, nch, object, sc, nside, nch input regs, nch - 1 more dst regs, side regs, MB_PLAN_DYN_SIGNALS signal regs  dst... = GraphNode::Dynamics (see run_dynamics)
	OP_MIX,       // dst, nterms, sc, term regs...  dst = 0 + sum of (float)sc[k] * term k (see run_mix; Plan::Op::Mix)
	OP_DECIMATE,  // dst, a, rate, mix, object, sc  dst = GraphNode::Decimator on a (see run_decimate; Plan::Op::Decimate)
	OP_PAN_GAIN,  // dst, a, law, side, sc       dst = one side's pan law gain for positions a (see run_pan_gain; Plan::Op::PanGain)
	OP_RESONATOR, // dst, a, freq, decay, object, sc, modal  dst = GraphNode::Resonator on a (see run_resonator; Plan::Op::Resonator)
	OP_UNISON,    // dst, d, f, sc               dst = a Unison::Detune copy's frequency (see run_unison; Plan::Op::UnisonCopy)
	OP_DERIVATIVE,// dst, a, object              dst = GraphNode::Derivative of a (see run_derivative; Plan::Op::Derivative)
	OP_INTEGRAL,  // dst, a, reset, object       dst = GraphNode::Integral of a, reset a register or -1 (see run_integral; Plan::Op::Integral)
	OP_FILTER_BANK,// dst, nch, object, a, nsig, sc, nch - 1 more dst regs, nsig signal regs  dst... = GraphNode::FilterBank (see run_filter_bank; Plan::Op::FilterBank)
	OP_LENGTH_SAMPLES,// dst, a, sc               dst = c * a as OP_MULS (seconds to samples), and a held a's number times c, held (Plan::Op::LengthSamples)
};

// Functions of OP_UNARY (Plan::Op::Unary::FUNCTIONS)
enum unary_fn { UN_FLOOR = 0, UN_CEIL, UN_ROUND, UN_LN, UN_LOG2, UN_LOG10, UN_ABS, UN_SIGN_ARG, UN_CABS, UN_CARG, UN_COUNT };

// Event list modes and entry kinds (Plan::EventList)
enum { EVENTS_HELD = 0, EVENTS_IMPULSES = 1 };
enum event_kind { EV_FILL = 0, EV_IMPULSE = 1, EV_GLIDE = 2, EV_BUFFER = 3, EV_RAMP = 4 };
#define EV_ENTRY_SIZE 8

// Kernels of OP_TONE (Plan::Op::Tone::KERNELS)
enum { TONE_NAIVE = 0, TONE_SYNTH = 1, TONE_WAVETABLE = 2 };

typedef struct { float r, i; } mb_cf;

static ID id_phase, id_blep, id_noise, id_jump_buffer, id_jump_left, id_last_freq, id_last_width, id_last_scan;
static ID id_plan_start, id_plan_reset, id_note, id_frequency, id_state, id_ring1, id_ring2, id_table, id_plan_wavetable;
static ID id_held, id_prev, id_plan_draw, id_settings;

// The register file of one call.
struct regs {
	float **p;        // data (float pairs for complex registers)
	const char *c;    // 1 for complex registers
	char *h;          // 1 for registers holding a number (REG_HELD params
	                  // given one, and OP_LENGTH_SAMPLES of them)
	double *hv;       // that number, the double (where h is 1)
};

// The number register +r+ holds (see struct regs), into *+v+: true for a
// held register, whose readers that take a number read it instead.
static inline _Bool reg_held(const struct regs *R, int r, double *v)
{
	if (r < 0 || !R->h[r]) return 0;
	*v = R->hv[r];
	return 1;
}

// Length.snap: a length in samples within a billionth of a whole number is
// that number (Length::Source#constant_samples, Float#round's rounding).
static inline double length_snap(double x)
{
	double r = round(x);
	return fabs(x - r) < 1e-9 ? r : x;
}

// A complex product written out, each product in its own statement (no
// FMA), with x first as in FastArithmetic's CMUL.
static inline mb_cf cmul(float xr, float xi, float yr, float yi)
{
	float a = xr * yr;
	float b = xi * yi;
	float c = xr * yi;
	float d = xi * yr;
	mb_cf z;
	z.r = a - b;
	z.i = c + d;
	return z;
}

// The arithmetic ops below have one loop per operand type combination, so
// the inner loops have no branches (a real operand of a complex result is
// (x, +0.0), as Numo promotes it).

static void op_mul(const struct regs *R, int d, int a, int b, size_t n)
{
	float *D = R->p[d];
	const float *A = R->p[a], *B = R->p[b];
	if (!R->c[d]) {
		for (size_t i = 0; i < n; i++) D[i] = A[i] * B[i];
		return;
	}

	mb_cf *DC = (mb_cf *)D;
	const float zero = 0.0f;
	if (R->c[a] && R->c[b]) {
		for (size_t i = 0; i < n; i++) DC[i] = cmul(A[2 * i], A[2 * i + 1], B[2 * i], B[2 * i + 1]);
	} else if (R->c[a]) {
		for (size_t i = 0; i < n; i++) DC[i] = cmul(A[2 * i], A[2 * i + 1], B[i], zero);
	} else {
		for (size_t i = 0; i < n; i++) DC[i] = cmul(A[i], zero, B[2 * i], B[2 * i + 1]);
	}
}

static void op_muls(const struct regs *R, int d, int a, double cr, double ci, size_t n)
{
	float *D = R->p[d];
	const float *A = R->p[a];
	if (!R->c[d]) {
		float c = (float)cr;
		for (size_t i = 0; i < n; i++) D[i] = c * A[i];
		return;
	}

	float xr = (float)cr, xi = (float)ci;
	const float zero = 0.0f;
	mb_cf *DC = (mb_cf *)D;
	if (R->c[a]) {
		for (size_t i = 0; i < n; i++) DC[i] = cmul(xr, xi, A[2 * i], A[2 * i + 1]);
	} else {
		for (size_t i = 0; i < n; i++) DC[i] = cmul(xr, xi, A[i], zero);
	}
}

static void op_add(const struct regs *R, int d, int a, int b, size_t n)
{
	float *D = R->p[d];
	const float *A = R->p[a], *B = R->p[b];
	if (!R->c[d]) {
		for (size_t i = 0; i < n; i++) D[i] = A[i] + B[i];
		return;
	}

	const float zero = 0.0f;
	if (R->c[a] && R->c[b]) {
		for (size_t i = 0; i < 2 * n; i++) D[i] = A[i] + B[i];
	} else if (R->c[a]) {
		for (size_t i = 0; i < n; i++) {
			float re = A[2 * i] + B[i];
			float im = A[2 * i + 1] + zero;
			D[2 * i] = re;
			D[2 * i + 1] = im;
		}
	} else {
		for (size_t i = 0; i < n; i++) {
			float re = A[i] + B[2 * i];
			float im = zero + B[2 * i + 1];
			D[2 * i] = re;
			D[2 * i + 1] = im;
		}
	}
}

static void op_adds(const struct regs *R, int d, int a, double cr, double ci, size_t n)
{
	float *D = R->p[d];
	const float *A = R->p[a];
	if (!R->c[d]) {
		float c = (float)cr;
		for (size_t i = 0; i < n; i++) D[i] = c + A[i];
		return;
	}

	float xr = (float)cr, xi = (float)ci;
	const float zero = 0.0f;
	if (R->c[a]) {
		for (size_t i = 0; i < n; i++) {
			float re = xr + A[2 * i];
			float im = xi + A[2 * i + 1];
			D[2 * i] = re;
			D[2 * i + 1] = im;
		}
	} else {
		for (size_t i = 0; i < n; i++) {
			float re = xr + A[i];
			float im = xi + zero;
			D[2 * i] = re;
			D[2 * i + 1] = im;
		}
	}
}

static void fill(float *D, _Bool is_complex, double cr, double ci, size_t n)
{
	if (is_complex) {
		mb_cf c = { (float)cr, (float)ci };
		mb_cf *DC = (mb_cf *)D;
		for (size_t i = 0; i < n; i++) DC[i] = c;
	} else {
		float c = (float)cr;
		for (size_t i = 0; i < n; i++) D[i] = c;
	}
}

// A signal input of a tone: a register (real parts of a complex one) from
// sample +start+, or a scalar.
static inline void tone_signal(struct mb_signal *s, const struct regs *R, int r, double scalar, size_t start)
{
	if (r >= 0 && R->p[r]) {
		s->step = R->c[r] ? 2 : 1;
		s->ptr = R->p[r] + start * s->step;
		s->scalar = s->ptr[0];
	} else {
		s->ptr = NULL;
		s->step = 1;
		s->scalar = scalar;
	}
}

// A tone input that takes a number (frequency, phase modulation, scan): a
// holding knob's or Constant's register gives its number, as the number
// written in its place would (Tone#sample_frame's held inputs).
static inline void tone_param(struct mb_signal *s, const struct regs *R, int r, double scalar, size_t start)
{
	double v;
	if (reg_held(R, r, &v)) {
		s->ptr = NULL;
		s->step = 1;
		s->scalar = v;
	} else {
		tone_signal(s, R, r, scalar, start);
	}
}

// The value of a tone input at sample i as a Ruby Float (Tone#input_at).
static inline VALUE tone_input_at(const struct regs *R, int r, double scalar, size_t i)
{
	if (r >= 0 && R->p[r]) {
		return DBL2NUM(R->c[r] ? R->p[r][2 * i] : R->p[r][i]);
	}
	return DBL2NUM(scalar);
}

// tone_input_at for an input that takes a number (see tone_param).
static inline VALUE tone_param_at(const struct regs *R, int r, double scalar, size_t i)
{
	double v;
	if (reg_held(R, r, &v)) return DBL2NUM(v);
	return tone_input_at(R, r, scalar, i);
}

// FastSound.oscillate's loop (fast_sound.c ruby_oscillate) on one segment.
static void naive_segment(enum wave_types wt, void *out, _Bool complex_out, size_t length,
		const struct mb_signal *f, const struct mb_signal *p, double adv, double rndadv, double g, double off,
		VALUE phase_state, VALUE noise)
{
	double phi = NUM2DBL(rb_ary_entry(phase_state, 0));

	uint64_t rng = 0;
	if (!NIL_P(noise)) {
		rng = NUM2ULL(rb_ary_entry(noise, 0));
	} else if (rndadv != 0) {
		rb_raise(rb_eArgError, "Noise (a random advance) needs a generator state");
	}

	double freq = f->scalar;
	const float *freqptr = f->ptr;
	size_t freqstep = f->step;
	double pm = p->scalar;
	const float *pmptr = p->ptr;
	size_t pmstep = p->step;

	_Bool constant = !freqptr && rndadv == 0;
	_Bool running = !constant && rndadv == 0; // a frequency signal (see mb_phase.h)
	if (running) {
		phi = mb_wrap_phase(phi);
	}

	// A constant frequency counts from its grid (see mb_phase.h)
	struct mb_grid_phase grid = { NAN, NAN, NAN };
	if (constant) {
		mb_grid_phase_read(phase_state, &grid);
		mb_grid_phase_start(&grid, phi, phasor_increment(freq, adv, 0, &rng));
	}
	for (size_t i = 0; i < length; i++) {
		if (freqptr) {
			freq = freqptr[i * freqstep];
		}
		if (pmptr) {
			pm = pmptr[i * pmstep];
		}

		double inc = phasor_increment(freq, adv, rndadv, &rng);

		double complex v = shape_sample(wt, running ? phi : mb_wrap(constant ? grid.base + grid.inc * grid.k : phi, 1.0), inc, pm) * g + off;
		if (complex_out) {
			((complex float *)out)[i] = v;
		} else {
			((float *)out)[i] = creal(v);
		}

		if (rndadv != 0) {
			phi = mb_wrap(phi + inc, 1.0); // noise: block-size independent (as fast_sound.c)
		} else if (running) {
			phi = mb_wrap_phase(phi + inc);
		} else {
			mb_grid_phase_next(&grid);
		}
	}

	if (constant) {
		rb_ary_store(phase_state, 0, rb_float_new(mb_grid_phase_now(&grid)));
		mb_grid_phase_write(phase_state, &grid);
	} else {
		rb_ary_store(phase_state, 0, rb_float_new(mb_wrap(phi, 1.0)));
	}
	if (!NIL_P(noise)) {
		rb_ary_store(noise, 0, ULL2NUM(rng));
	}
}

// MB::Sound.precision :fast's real sine: mb_vec_sine_oscillate (the same
// function as FastSound.oscillate's fast sines, so planned and unplanned
// samples are identical).
static void vec_sine_segment(float *out, size_t length, const struct mb_signal *f, const struct mb_signal *p,
		double adv, double g, double off, VALUE phase_state)
{
	mb_vec_sine_oscillate(out, length, f->scalar, f->ptr, f->step, p->scalar, p->ptr, p->step, adv, g, off, phase_state);
}

// FastSynth.oscillate_bl through mb_bl_oscillate on one segment, with the
// state Arrays read and written as ruby_oscillate_bl does.
static void synth_segment(enum bl_wave wt, float *out, size_t length,
		const struct mb_signal *f, const struct mb_signal *p, const struct mb_signal *w, const struct mb_signal *o,
		double adv, double g, double off, double lo, double hi, _Bool dc, VALUE phase_state, VALUE bl_state)
{
	Check_Type(bl_state, T_ARRAY);
	if (RARRAY_LEN(bl_state) != 4 && RARRAY_LEN(bl_state) != 6) {
		rb_raise(rb_eArgError, "Band-limiting state must have four or six elements");
	}

	struct mb_bl_state st;
	st.phi = NUM2DBL(rb_ary_entry(phase_state, 0));
	st.prev_e = NUM2DBL(rb_ary_entry(bl_state, 0));
	st.prev_inc = NUM2DBL(rb_ary_entry(bl_state, 1));
	st.prev_pm = NUM2DBL(rb_ary_entry(bl_state, 2));
	st.primed = NUM2INT(rb_ary_entry(bl_state, 3));
	mb_bl_read_prev_warp(bl_state, &st);
	mb_grid_phase_read(phase_state, &st.grid);

	mb_bl_oscillate(wt, out, length, f, p, w, o, adv, g, off, lo, hi, dc, &st);

	rb_ary_store(phase_state, 0, rb_float_new(st.phi));
	if (!isnan(st.grid.inc)) {
		mb_grid_phase_write(phase_state, &st.grid);
	}
	if (length > 0) {
		rb_ary_store(bl_state, 0, rb_float_new(st.prev_e));
		rb_ary_store(bl_state, 1, rb_float_new(st.prev_inc));
		rb_ary_store(bl_state, 2, rb_float_new(st.prev_pm));
		rb_ary_store(bl_state, 3, INT2NUM(1));
		rb_ary_store(bl_state, 4, rb_float_new(st.prev_w));
		rb_ary_store(bl_state, 5, rb_float_new(st.prev_o));
	}
}

// Adds a queued band-limited phase jump step (State's step buffer, a
// DFloat with @jump_left samples pending; see mb_jump_step.h) to +seg+, as
// Tone#add_jump_residual does, and drops what it added from the buffer.
static void add_residual(VALUE tone, VALUE state, float *seg, size_t length, double g)
{
	VALUE left_v = rb_ivar_get(state, id_jump_left);
	long left = NIL_P(left_v) ? 0 : NUM2LONG(left_v);
	if (left <= 0) {
		return;
	}

	VALUE res = rb_ivar_get(state, id_jump_buffer);
	if (CLASS_OF(res) != numo_cDFloat || RNARRAY_NDIM(res) != 1 || !RTEST(nary_check_contiguous(res)) ||
			(size_t)left > RNARRAY_SHAPE(res)[0]) {
		rb_raise(rb_eTypeError, "A planned tone's jump residual must be a contiguous DFloat");
	}

	double *r = (double *)(nary_get_pointer_for_write(res) + nary_get_offset(res));
	size_t m = mb_jump_add_float(seg, length, r, (size_t)left, g);
	size_t rest = mb_jump_shift(r, (size_t)left, m);
	rb_ivar_set(state, id_jump_left, SIZET2NUM(rest));
	RB_GC_GUARD(res);
}

/*
 * OP_TONE: dst, object, kernel, wave, freq_r, pm_r, width_r, reset_r,
 * target_r, gain_r, scan_r, sc (registers -1 for scalars or none).  Scalars
 * from sc: freq, pm, width, gain, advance, random advance, gain (#at),
 * offset, fade lo, fade hi, remove DC, has width, gain mode (0 none, 1
 * scalar, 2 register), fast shapes (MB::Sound.precision :fast:
 * vec_sine_segment), scan, the warp's pivot (a constant; cycles).  The object is [tone, state, frequency value,
 * width value].  The wavetable kernel asks the tone for its table at the
 * start of the block and after each reset (Tone#plan_wavetable: key zones
 * are picked there).  See Tone#sample_c and #sample_segments for the steps.
 */
static void run_tone(const int32_t *op, const struct regs *R, const double *sc, VALUE objects, size_t n)
{
	int dst = op[1];
	VALUE obj = rb_ary_entry(objects, op[2]);
	int kernel = op[3], wave = op[4];
	int fr = op[5], pr = op[6], wr = op[7], rr = op[8], tr = op[9], gr = op[10], scr = op[11];
	const double *s = sc + op[12];

	VALUE tone = rb_ary_entry(obj, 0);
	VALUE state = rb_ary_entry(obj, 1);

	double freq_s = s[0], pm_s = s[1], width_s = s[2], gain_s = s[3];
	double adv = s[4], rndadv = s[5], g = s[6], off = s[7], lo = s[8], hi = s[9];
	_Bool dc = s[10] != 0, has_width = s[11] != 0;
	int gain_mode = (int)s[12];
	_Bool fast = s[13] != 0;
	double scan_s = s[14];
	double pivot_s = s[15];
	if (fast && (wave != OSC_SINE || kernel != TONE_NAIVE || rndadv != 0)) rb_raise(rb_eArgError, "Fast plan tones are naive sines without noise only");

	_Bool complex_out = R->c[dst];
	float *out = R->p[dst];

	VALUE phase_state = rb_ivar_get(state, id_phase);
	VALUE bl_state = kernel == TONE_SYNTH ? rb_ivar_get(state, id_blep) : Qnil;
	VALUE noise = kernel == TONE_NAIVE || kernel == TONE_WAVETABLE ? rb_ivar_get(state, id_noise) : Qnil;
	VALUE table_state = kernel == TONE_WAVETABLE ? rb_ivar_get(state, id_table) : Qnil;
	VALUE tinfo = kernel == TONE_WAVETABLE && n > 0 ? rb_funcall(tone, id_plan_wavetable, 1, tone_param_at(R, fr, freq_s, 0)) : Qnil;
	Check_Type(phase_state, T_ARRAY);

	const float *reset = rr >= 0 ? R->p[rr] : NULL;
	size_t reset_step = rr >= 0 && R->c[rr] ? 2 : 1;

	size_t start = 0;
	size_t scan = 0;
	for (;;) {
		// The next reset point at or after +scan+ (Tone#reset_points:
		// nonzero samples, either part of a complex one)
		size_t stop = n;
		if (reset) {
			for (; scan < n; scan++) {
				float re = reset[scan * reset_step];
				float im = reset_step == 2 ? reset[scan * 2 + 1] : 0.0f;
				if (re != 0 || im != 0) {
					stop = scan;
					break;
				}
			}
		}

		if (stop > start) {
			size_t len = stop - start;
			struct mb_signal f, p, w;
			tone_param(&f, R, fr, freq_s, start);
			tone_param(&p, R, pr, pm_s, start);

			if (kernel == TONE_SYNTH) {
				struct mb_signal o = { .scalar = pivot_s, .ptr = NULL, .step = 0 };
				tone_signal(&w, R, wr, has_width ? width_s : 0.5, start);
				float *seg = out + start;
				synth_segment((enum bl_wave)wave, seg, len, &f, &p, &w, &o, adv, g, off, lo, hi, dc, phase_state, bl_state);
				add_residual(tone, state, seg, len, g);
			} else if (kernel == TONE_WAVETABLE) {
				struct mb_signal sw;
				tone_signal(&w, R, wr, has_width ? width_s : 0.5, start);
				tone_param(&sw, R, scr, scan_s, start);
				float *seg = out + start;
				mb_plan_wavetable_segment(tinfo, seg, len, &f, &p, &w, has_width || wr >= 0, &sw, adv, rndadv, g, off, dc,
						phase_state, table_state, noise);
				add_residual(tone, state, seg, len, g);
			} else {
				void *seg = complex_out ? (void *)(out + 2 * start) : (void *)(out + start);
				if (fast && !complex_out) {
					vec_sine_segment((float *)seg, len, &f, &p, adv, g, off, phase_state);
				} else {
					naive_segment((enum wave_types)wave, seg, complex_out, len, &f, &p, adv, rndadv, g, off, phase_state, noise);
				}
			}
		}

		if (stop >= n) {
			break;
		}

		// The jump before sample +stop+, in the tone's Ruby (target, random
		// phase, band-limited step)
		VALUE target = tr >= 0 && R->p[tr] ? tone_input_at(R, tr, 0, stop) : Qnil;
		rb_funcall(tone, id_plan_reset, 5,
				tone_param_at(R, fr, freq_s, stop),
				tone_param_at(R, pr, pm_s, stop),
				has_width || wr >= 0 ? tone_input_at(R, wr, width_s, stop) : Qnil,
				target,
				kernel == TONE_WAVETABLE ? tone_param_at(R, scr, scan_s, stop) : Qnil);
		if (kernel == TONE_WAVETABLE) {
			// A reset may pick another key zone
			tinfo = rb_funcall(tone, id_plan_wavetable, 1, Qnil);
		}

		start = stop;
		scan = stop + 1;
	}

	// The #gain input (FastArithmetic.scale's arithmetic)
	if (gain_mode != 0) {
		const float *gp = gain_mode == 2 ? R->p[gr] : NULL;
		float gc = (float)gain_s;
		if (complex_out) {
			const float zero = 0.0f;
			for (size_t k = 0; k < n; k++) {
				float x = gp ? gp[k] : gc;
				float a = out[2 * k];
				float b = out[2 * k + 1];
				float p1 = a * x;
				float p2 = b * zero;
				float p3 = a * zero;
				float p4 = b * x;
				out[2 * k] = p1 - p2;
				out[2 * k + 1] = p3 + p4;
			}
		} else if (gp) {
			for (size_t k = 0; k < n; k++) out[k] = out[k] * gp[k];
		} else {
			for (size_t k = 0; k < n; k++) out[k] = out[k] * gc;
		}
	}

	// state.last_freq and last_width (Tone#sample_c)
	VALUE freq_v = rb_ary_entry(obj, 2);
	double held_f;
	rb_ivar_set(state, id_last_freq, reg_held(R, fr, &held_f) ? DBL2NUM(held_f) : fr >= 0 ? DBL2NUM(R->p[fr][(n - 1) * (R->c[fr] ? 2 : 1)]) : freq_v);
	VALUE width_v = rb_ary_entry(obj, 3);
	rb_ivar_set(state, id_last_width, wr >= 0 ? DBL2NUM(R->p[wr][(n - 1) * (R->c[wr] ? 2 : 1)]) : width_v);
	// and last_scan (a wavetable's scan position; the sound-design
	// screen's live displays read it, ui-wave-perf-1)
	if (kernel == TONE_WAVETABLE && n > 0) {
		double held_s;
		rb_ivar_set(state, id_last_scan, DBL2NUM(reg_held(R, scr, &held_s) ? held_s : scr >= 0 ? (double)R->p[scr][(n - 1) * (R->c[scr] ? 2 : 1)] : scan_s));
	}

	RB_GC_GUARD(obj);
	RB_GC_GUARD(phase_state);
	RB_GC_GUARD(bl_state);
	RB_GC_GUARD(noise);
	RB_GC_GUARD(table_state);
	RB_GC_GUARD(tinfo);
}

// OP_SHAPE: the shaper of FastClip.shape (mb_clip_shape.h) with the
// node's state Array [last input, allpass last input, allpass last output,
// primed].
static void run_shape(const int32_t *op, const struct regs *R, const double *sc, VALUE objects, size_t n)
{
	VALUE state = rb_ary_entry(objects, op[3]);
	const double *s = sc + op[4];
	int mode = (int)s[0];
	if (mode < CLIP_SOFT || mode > CLIP_QUANTIZE) rb_raise(rb_eArgError, "Bad plan shaper mode %d", mode);

	struct clip_params cp;
	const char *err = mb_clip_setup(&cp, (enum clip_mode)mode, s[1], s[2]);
	if (err) rb_raise(rb_eArgError, "%s", err);
	_Bool aa = s[3] != 0;

	Check_Type(state, T_ARRAY);
	if (RARRAY_LEN(state) != 4) rb_raise(rb_eArgError, "Shaper state must have four elements");
	double x1 = NUM2DBL(rb_ary_entry(state, 0));
	double ap_x1 = NUM2DBL(rb_ary_entry(state, 1));
	double ap_y1 = NUM2DBL(rb_ary_entry(state, 2));
	_Bool primed = NUM2INT(rb_ary_entry(state, 3)) != 0;

	mb_clip_run(&cp, R->p[op[2]], R->p[op[1]], n, aa, &x1, &ap_x1, &ap_y1, &primed);

	if (aa && n > 0) {
		rb_ary_store(state, 0, rb_float_new(x1));
		rb_ary_store(state, 1, rb_float_new(ap_x1));
		rb_ary_store(state, 2, rb_float_new(ap_y1));
		rb_ary_store(state, 3, INT2NUM(1));
	}
	RB_GC_GUARD(state);
}

// The ramp of Notes::Glide#fill (Plan::EventList.glide_ruby): every
// operation in double precision as Numo does it, each in its own statement.
static void glide_ramp(float *D, size_t n, double start, double target, double position, double length, double k)
{
	MB_ENV_NO_CONTRACT
	double diff = target - start;
	for (size_t i = 0; i < n; i++) {
		double t = position + 1.0 + (double)i;
		t = t / length;
		t = t < 0.0 ? 0.0 : (t > 1.0 ? 1.0 : t);
		double shaped = t * -2.0;
		shaped = shaped + 3.0;
		double sq = t * t;
		shaped = shaped * sq;
		if (k != 0) {
			double bump = t * -1.0;
			bump = bump + 1.0;
			bump = bump * bump;
			sq = sq * t;
			bump = bump * sq;
			bump = bump * k;
			shaped = shaped + bump;
		}
		shaped = shaped * diff;
		shaped = shaped + start;
		D[i] = (float)shaped;
	}
}

static inline long ev_long(VALUE v)
{
	return FIXNUM_P(v) ? FIX2LONG(v) : NUM2LONG(v);
}

/*
 * OP_EVENTS: renders a Plan::EventList (a flat Array: the mode, then
 * entries of EV_ENTRY_SIZE values: kind, from, to, five arguments) into
 * +n+ samples of D.  Held lists' entries cover the block; impulse lists are
 * zeros plus single samples.  Entries past +n+ (a short block) are cut.
 */
static void run_events(float *D, VALUE list, size_t n)
{
	Check_Type(list, T_ARRAY);
	long len = RARRAY_LEN(list);
	if (len < 1 || (len - 1) % EV_ENTRY_SIZE != 0) rb_raise(rb_eArgError, "Bad plan event list length %ld", len);
	const VALUE *e = RARRAY_CONST_PTR(list);

	long mode = ev_long(e[0]);
	if (mode == EVENTS_IMPULSES) {
		memset(D, 0, n * sizeof(float));
	} else if (mode != EVENTS_HELD) {
		rb_raise(rb_eArgError, "Bad plan event list mode %ld", mode);
	}

	for (long j = 1; j < len; j += EV_ENTRY_SIZE) {
		long kind = ev_long(e[j]);
		long from = ev_long(e[j + 1]);
		long to = ev_long(e[j + 2]);
		if (from < 0 || to < from) rb_raise(rb_eArgError, "Bad plan event entry %ld...%ld", from, to);
		if ((size_t)from >= n) continue;
		if ((size_t)to > n) to = (long)n;

		switch (kind) {
			case EV_FILL: {
				float v = (float)NUM2DBL(e[j + 3]);
				for (long i = from; i < to; i++) D[i] = v;
				break;
			}
			case EV_IMPULSE:
				D[from] = (float)NUM2DBL(e[j + 3]);
				break;
			case EV_GLIDE:
				glide_ramp(D + from, (size_t)(to - from), NUM2DBL(e[j + 3]), NUM2DBL(e[j + 4]), NUM2DBL(e[j + 5]), NUM2DBL(e[j + 6]), NUM2DBL(e[j + 7]));
				break;
			case EV_BUFFER: {
				VALUE b = e[j + 3];
				if (CLASS_OF(b) != numo_cSFloat || RNARRAY_NDIM(b) != 1 || RNARRAY_SHAPE(b)[0] < (size_t)(to - from) || !RTEST(nary_check_contiguous(b))) {
					rb_raise(rb_eArgError, "A plan event buffer must be a contiguous SFloat of at least %ld samples", to - from);
				}
				const float *src = (const float *)(nary_get_pointer_for_read(b) + nary_get_offset(b));
				memcpy(D + from, src, (size_t)(to - from) * sizeof(float));
				break;
			}
			case EV_RAMP: {
				// Notes::FadeIn#fill: SFloat#seq(position + 1) (Numo's f_seq:
				// float + float * double, rounded to float), / length in
				// float, clipped to 0..1
				float beg = (float)(NUM2DBL(e[j + 3]) + 1.0);
				float len = (float)NUM2DBL(e[j + 4]);
				float step = 1.0f;
				for (long i = from; i < to; i++) {
					float x = (float)(beg + step * (double)(i - from));
					x = x / len;
					if (x < 0.0f) x = 0.0f;
					if (x > 1.0f) x = 1.0f;
					D[i] = x;
				}
				break;
			}
			default:
				rb_raise(rb_eArgError, "Bad plan event entry kind %ld", kind);
		}
	}
	RB_GC_GUARD(list);
}

// A contiguous DFloat's data with at least +min+ values (its length in
// *len).
static double *smooth_array(VALUE v, size_t min, size_t *len, const char *what)
{
	if (CLASS_OF(v) != numo_cDFloat || RNARRAY_NDIM(v) != 1 || RNARRAY_SHAPE(v)[0] < min || !RTEST(nary_check_contiguous(v))) {
		rb_raise(rb_eArgError, "A planned smoother's %s must be a contiguous DFloat of at least %zu values", what, min);
	}
	*len = RNARRAY_SHAPE(v)[0];
	return (double *)(nary_get_pointer_for_write(v) + nary_get_offset(v));
}

/*
 * OP_SMOOTH: Notes::Smoother#process on +n+ samples of A into D, with the
 * smoother's own state and rings (its @state, @ring1, @ring2, read each
 * block since a rate change replaces them) and the block's jump offsets
 * (an Array of Integers: the output jumps to the input there), or, with a
 * reset register R (GraphNode#smooth's reset:), a jump at every nonzero
 * sample of R.  The state's length picks the kernel (7 the B-spline FIR, 8
 * adaptive, 9 curve, 6 damped; see mb_smooth.h).  A smoother that hasn't started
 * (GraphNode#smooth's, before its first block) starts held at A[0], as
 * Notes::Smoother#process does.
 */
static void run_smooth(float *D, const float *A, const float *R, VALUE obj, size_t n)
{
	VALUE smoother = rb_ary_entry(obj, 0);
	VALUE jumps = rb_ary_entry(obj, 1);
	Check_Type(jumps, T_ARRAY);
	VALUE state = rb_ivar_get(smoother, id_state);
	if (NIL_P(state)) {
		if (n == 0) return;
		rb_funcall(smoother, id_plan_start, 1, DBL2NUM(A[0]));
		state = rb_ivar_get(smoother, id_state);
	}
	VALUE ring1 = rb_ivar_get(smoother, id_ring1);
	VALUE ring2 = rb_ivar_get(smoother, id_ring2);
	size_t sl, n1 = 0, n2 = 0;
	double *st = smooth_array(state, 6, &sl, "state");
	double *r1 = NULL, *r2 = NULL;
	if (sl == 7 || sl == 9) {
		r1 = smooth_array(ring1, 1, &n1, "ring 1");
		r2 = smooth_array(ring2, 1, &n2, "ring 2");
	} else if (sl != 8 && sl != 6) {
		rb_raise(rb_eArgError, "A planned smoother's state must have 6, 7, 8, or 9 values (got %zu)", sl);
	}

	if (R) {
		if (mb_smoother_reset_run(sl, A, D, R, (long)n, st, r1, n1, r2, n2) != 0) rb_raise(rb_eArgError, "Bad plan smoother state");
	} else {
		long start = 0;
		long nj = RARRAY_LEN(jumps);
		for (long k = 0; k < nj; k++) {
			long j = NUM2LONG(rb_ary_entry(jumps, k));
			if (j < start || j >= (long)n) continue;
			if (j > start && mb_smoother_segment(sl, A, D, start, j, st, r1, n1, r2, n2) != 0) rb_raise(rb_eArgError, "Bad plan smoother state");
			mb_smoother_jump(sl, st, A[j], n1, n2);
			start = j;
		}
		if (start < (long)n && mb_smoother_segment(sl, A, D, start, (long)n, st, r1, n1, r2, n2) != 0) rb_raise(rb_eArgError, "Bad plan smoother state");
	}

	RB_GC_GUARD(state);
	RB_GC_GUARD(ring1);
	RB_GC_GUARD(ring2);
	RB_GC_GUARD(obj);
}

// An envelope signal from a register (real) or a scalar.
static inline void env_reg_signal(struct env_signal *s, const struct regs *R, int r, double scalar)
{
	s->scalar = scalar;
	s->d = NULL;
	s->f = r >= 0 ? R->p[r] : NULL;
}

// An envelope parameter (a level or curve; +time+: a time or the hold, in
// samples, snapped as Length::Source#constant_samples snaps a number) from
// a register or a scalar: a holding knob's register gives its number, as
// the number written in its place would (Envelope#read_held).
static inline void env_reg_param(struct env_signal *s, const struct regs *R, int r, double scalar, _Bool time)
{
	env_reg_signal(s, R, r, scalar);
	double v;
	if (reg_held(R, r, &v)) {
		s->scalar = time ? length_snap(v) : v;
		s->f = NULL;
	}
}

/*
 * OP_ENVELOPE: dst, object, sc, nseg, then per segment: time, curve, and
 * level registers and the shape, then hold, gate, trigger, velocity,
 * choke, lift, and octaves registers (-1: the scalar).  Scalars from sc:
 * the config (flags, release node, velocity low, high, dB, choke samples,
 * curve scale, slope samples, overshoot, loop node or -1), then per
 * segment time, curve, level, then hold and the six inputs.  The object
 * is [envelope, state DFloat].  An idle envelope whose gate and trigger
 * stay quiet skips the kernel as Envelope#quiet_idle? does.
 */
static void run_envelope(const int32_t *op, const struct regs *R, const double *sc, VALUE objects, size_t n, long nregs)
{
	VALUE obj = rb_ary_entry(objects, op[2]);
	VALUE state = rb_ary_entry(obj, 1);
	if (CLASS_OF(state) != numo_cDFloat || RNARRAY_NDIM(state) != 1 || RNARRAY_SHAPE(state)[0] != ST_SIZE || !RTEST(nary_check_contiguous(state))) {
		rb_raise(rb_eArgError, "A planned envelope's state must be a contiguous DFloat of %d values", ST_SIZE);
	}
	double *st = (double *)(nary_get_pointer_for_write(state) + nary_get_offset(state));
	const double *s = sc + op[3];
	long nseg = op[4];

	struct mb_env_args a;
	a.nseg = nseg;
	a.flags = (int)s[0];
	a.release_node = (long)s[1];
	a.velocity_low = s[2];
	a.velocity_high = s[3];
	a.velocity_db = (int)s[4];
	a.choke_samples = env_length(s[5]);
	a.curve_scale = s[6];
	a.slope_samples = s[7];
	a.overshoot = s[8];
	a.loop_node = (long)s[9];
	if (a.release_node < 1 || a.release_node >= nseg) rb_raise(rb_eArgError, "Release node must be from 1 to %ld", nseg - 1);
	if (a.loop_node < -1 || a.loop_node > a.release_node) rb_raise(rb_eArgError, "Bad plan envelope loop node %ld", a.loop_node);
	if (a.velocity_db && !(a.velocity_low > 0 && a.velocity_high > 0)) rb_raise(rb_eArgError, "Velocity gains must be positive for dB scaling");

	const int32_t *w = op + 5;
	const double *segc = s + 10;
	for (long k = 0; k < nseg; k++) {
		for (int j = 0; j < 3; j++) {
			if (w[4 * k + j] >= nregs || (w[4 * k + j] >= 0 && (R->c[w[4 * k + j]] || !R->p[w[4 * k + j]]))) rb_raise(rb_eArgError, "Bad plan envelope register");
		}
		env_reg_param(&a.times[k], R, w[4 * k], segc[3 * k], 1);
		env_reg_param(&a.curves[k], R, w[4 * k + 1], segc[3 * k + 1], 0);
		env_reg_param(&a.levels[k], R, w[4 * k + 2], segc[3 * k + 2], 0);
		a.shapes[k] = w[4 * k + 3];
		if (a.shapes[k] != ENV_SHAPE_EXP && a.shapes[k] != ENV_SHAPE_S) rb_raise(rb_eArgError, "Unknown segment shape %d", a.shapes[k]);
	}

	const int32_t *in = w + 4 * nseg;
	const double *inc = segc + 3 * nseg;
	for (int j = 0; j < 7; j++) {
		if (in[j] >= nregs || (in[j] >= 0 && (R->c[in[j]] || !R->p[in[j]]))) rb_raise(rb_eArgError, "Bad plan envelope input register");
	}
	env_reg_param(&a.hold, R, in[0], inc[0], 1);
	env_reg_signal(&a.gate, R, in[1], inc[1]);
	env_reg_signal(&a.trigger, R, in[2], inc[2]);
	env_reg_signal(&a.velocity, R, in[3], inc[3]);
	env_reg_signal(&a.choke, R, in[4], inc[4]);
	env_reg_signal(&a.lift, R, in[5], inc[5]);
	env_reg_signal(&a.octaves, R, in[6], inc[6]);

	float *o = R->p[op[1]];

	// Envelope#quiet_idle?: idle, the gate low, no octaves, and the gate and
	// trigger quiet for the whole block
	if ((int)st[ST_STAGE] == ENV_IDLE && st[ST_GATE] == 0 && !(a.flags & ENV_OCTAVES)) {
		int quiet = 1;
		for (size_t i = 0; quiet && i < n; i++) {
			if (env_at(&a.gate, i) != 0 || env_at(&a.trigger, i) > 0) quiet = 0;
		}
		if (quiet) {
			// ENV_HOLD_LAST holds the last level (the kernel's idle samples)
			double y = (a.flags & ENV_HOLD_LAST) ? st[ST_LEVEL] : 0;
			if (y == 0) {
				memset(o, 0, n * sizeof(float));
			} else {
				for (size_t i = 0; i < n; i++) o[i] = y;
			}
			st[ST_LEVEL] = y;
			st[ST_PREV_LEVEL] = y;
			st[ST_TRIGGER] = 0;
			st[ST_NOTE_POSITION] += (double)n;
			RB_GC_GUARD(obj);
			return;
		}
	}

	if (mb_env_process(&a, o, n, st) != 0) {
		rb_raise(rb_eArgError, "Segment index %ld out of range in envelope state", (long)st[ST_SEGMENT]);
	}
	RB_GC_GUARD(obj);
	RB_GC_GUARD(state);
}

// Checks a buffer for register r: contiguous, the register's class, and at
// least n samples.  Returns its data.
static float *buffer_for(VALUE v, _Bool is_complex, size_t n, const char *what, long idx)
{
	VALUE cls = is_complex ? numo_cSComplex : numo_cSFloat;
	if (CLASS_OF(v) != cls || RNARRAY_NDIM(v) != 1 || RNARRAY_SHAPE(v)[0] < n || !RTEST(nary_check_contiguous(v))) {
		rb_raise(rb_eArgError, "Plan %s %ld must be a contiguous %s of at least %zu samples", what, idx, is_complex ? "SComplex" : "SFloat", n);
	}
	return (float *)(nary_get_pointer_for_read(v) + nary_get_offset(v));
}

// A program's words: the register table and the ops after it.
struct plan_words {
	const int32_t *w;
	size_t nwords;
	long nregs, nslots;
	size_t first_op;
};

static void parse_words(VALUE words, struct plan_words *pw)
{
	if (CLASS_OF(words) != numo_cInt32 || !RTEST(nary_check_contiguous(words))) rb_raise(rb_eArgError, "Plan words must be a contiguous Int32 NArray");
	pw->w = (const int32_t *)(nary_get_pointer_for_read(words) + nary_get_offset(words));
	pw->nwords = RNARRAY_SIZE(words);
	if (pw->nwords < 2) rb_raise(rb_eArgError, "Plan words are too short");
	pw->nregs = pw->w[0];
	pw->nslots = pw->w[1];
	if (pw->nregs < 1 || pw->nslots < 0 || (size_t)(2 + 4 * pw->nregs) > pw->nwords) rb_raise(rb_eArgError, "Bad plan register table");
	pw->first_op = 2 + 4 * (size_t)pw->nregs;
}

static const double *scalars_of(VALUE scalars, size_t *nscalars)
{
	if (CLASS_OF(scalars) != numo_cDFloat || !RTEST(nary_check_contiguous(scalars))) rb_raise(rb_eArgError, "Plan scalars must be a contiguous DFloat NArray");
	*nscalars = RNARRAY_SIZE(scalars);
	return (const double *)(nary_get_pointer_for_read(scalars) + nary_get_offset(scalars));
}

// Binds one lane's registers: scratch slots in +mem+ (+stride+ floats
// each), boundary inputs, params (numbers filled into their slots), and the
// output buffer.
static void bind_registers(const struct plan_words *pw, VALUE inputs, VALUE params, float *mem, size_t stride, VALUE out, size_t n,
		float **ptrs, char *cplx, char *held, double *hv)
{
	for (long r = 0; r < pw->nregs; r++) {
		const int32_t *e = pw->w + 2 + 4 * r;
		int kind = e[0], idx = e[1], slot = e[3];
		cplx[r] = e[2] != 0;
		held[r] = 0;
		hv[r] = 0.0;
		if (kind != REG_INPUT_HELD && slot >= pw->nslots) rb_raise(rb_eArgError, "Bad plan slot %d", slot);

		switch (kind) {
			case REG_SLOT:
				if (slot < 0) rb_raise(rb_eArgError, "Plan register %ld has no slot", r);
				ptrs[r] = mem + slot * stride;
				break;

			case REG_INPUT: {
				VALUE v = rb_ary_entry(inputs, idx);
				ptrs[r] = NIL_P(v) ? NULL : buffer_for(v, cplx[r], n, "input", idx);
				break;
			}

			case REG_INPUT_HELD: {
				VALUE v = rb_ary_entry(inputs, idx);
				ptrs[r] = NIL_P(v) ? NULL : buffer_for(v, cplx[r], n, "input", idx);
				if (slot < 0 || slot >= RARRAY_LEN(params)) rb_raise(rb_eArgError, "Bad plan held input number %d", slot);
				VALUE h = rb_ary_entry(params, slot);
				if (ptrs[r] && !cplx[r] && RB_FLOAT_TYPE_P(h)) {
					held[r] = 1;
					hv[r] = RFLOAT_VALUE(h);
				}
				break;
			}

			case REG_PARAM: case REG_HELD: {
				VALUE v = rb_ary_entry(params, idx);
				if (RB_FLOAT_TYPE_P(v) || RB_INTEGER_TYPE_P(v) || RB_TYPE_P(v, T_RATIONAL)) {
					if (slot < 0) rb_raise(rb_eArgError, "Plan param register %ld has no slot", r);
					ptrs[r] = mem + slot * stride;
					double x = NUM2DBL(v);
					fill(ptrs[r], cplx[r], x, 0.0, n);
					if (kind == REG_HELD && !cplx[r]) {
						held[r] = 1;
						hv[r] = x;
					}
				} else if (RB_TYPE_P(v, T_COMPLEX)) {
					if (!cplx[r]) rb_raise(rb_eArgError, "Plan param %d is complex but its register is real", idx);
					if (slot < 0) rb_raise(rb_eArgError, "Plan param register %ld has no slot", r);
					ptrs[r] = mem + slot * stride;
					fill(ptrs[r], 1, NUM2DBL(rb_complex_real(v)), NUM2DBL(rb_complex_imag(v)), n);
				} else {
					ptrs[r] = buffer_for(v, cplx[r], n, "param", idx);
				}
				break;
			}

			case REG_OUT:
				ptrs[r] = buffer_for(out, cplx[r], n, "output", 0);
				break;

			default:
				rb_raise(rb_eArgError, "Bad plan register kind %d", kind);
		}
	}
}

// The number of words of the op at +pc+ (raises for unknown or truncated
// ops).
static size_t op_length(const struct plan_words *pw, size_t pc)
{
	const int32_t *op = pw->w + pc;
	size_t len;
	switch (op[0]) {
		case OP_FILL:
			len = 3;
			break;
		case OP_MUL: case OP_MULS: case OP_ADD: case OP_ADDS: case OP_DIV: case OP_DIVS: case OP_POW: case OP_POWF: case OP_PART: case OP_COPY:
		case OP_LENGTH_SAMPLES:
			len = 4;
			break;
		case OP_TONE:
			len = 13;
			break;
		case OP_SHAPE: case OP_NOTE_FREQ:
			len = 5;
			break;
		case OP_EVENTS: case OP_KEEP: case OP_MAX: case OP_TAP:
			len = 4;
			break;
		case OP_SMOOTH:
			len = 5;
			break;
		case OP_SVF:
			len = 8;
			break;
		case OP_BIQUAD:
			len = 7;
			break;
		case OP_FOUR_POLE:
			len = 8;
			break;
		case OP_CLIP: case OP_EXP: case OP_TIME_SCALE: case OP_UNARY:
			len = 4;
			break;
		case OP_SAMPLE_HOLD: case OP_INTEGRAL:
			len = 5;
			break;
		case OP_DERIVATIVE:
			len = 4;
			break;
		case OP_DECIMATE:
			len = 7;
			break;
		case OP_PAN_GAIN:
			len = 6;
			break;
		case OP_UNISON:
			len = 5;
			break;
		case OP_RESONATOR:
			len = 8;
			break;
		case OP_MIX:
			if (pc + 4 > pw->nwords || op[2] < 1 || op[2] > 4096) rb_raise(rb_eArgError, "Bad plan mix op at word %zu", pc);
			len = 4 + (size_t)op[2];
			break;
		case OP_DYNAMICS:
			if (pc + 6 > pw->nwords || op[2] < 1 || op[2] > 64 || op[5] < 1 || op[5] > 64) rb_raise(rb_eArgError, "Bad plan dynamics op at word %zu", pc);
			len = 6 + 2 * (size_t)op[2] - 1 + (size_t)op[5] + MB_PLAN_DYN_SIGNALS;
			break;
		case OP_FILTER_BANK:
			if (pc + 7 > pw->nwords || op[2] < 1 || op[2] > MB_FB_MAX_CHANNELS || op[5] < 0 || op[5] > MB_FB_MAX_SIGNALS) rb_raise(rb_eArgError, "Bad plan filter bank op at word %zu", pc);
			len = 7 + (size_t)op[2] - 1 + (size_t)op[5];
			break;
		case OP_ENVELOPE:
			if (pc + 5 > pw->nwords || op[4] < 2 || op[4] > ENV_MAX_SEGMENTS) rb_raise(rb_eArgError, "Bad plan envelope at word %zu", pc);
			len = 5 + 4 * (size_t)op[4] + 7;
			break;
		default:
			rb_raise(rb_eArgError, "Bad plan opcode %d at word %zu", op[0], pc);
	}
	if (pc + len > pw->nwords) rb_raise(rb_eArgError, "Truncated plan op at word %zu", pc);
	return len;
}

// The checks every op gets: every register operand must be bound (an
// ended optional input is NULL, which only tone resets and targets may
// read), and scalars in range.
static void check_op(const int32_t *op, size_t pc, const struct regs *R, long nregs, size_t nscalars)
{
	float *const *ptrs = R->p;
	int d = op[1];
	if (d < 0 || d >= nregs || !ptrs[d]) rb_raise(rb_eArgError, "Bad plan destination at word %zu", pc);
	if (op[0] != OP_FILL && op[0] != OP_TONE && op[0] != OP_EVENTS && op[0] != OP_ENVELOPE && op[0] != OP_DYNAMICS && op[0] != OP_MIX && op[0] != OP_FILTER_BANK) {
		if (op[2] < 0 || op[2] >= nregs || !ptrs[op[2]]) rb_raise(rb_eArgError, "Bad plan operand at word %zu", pc);
	}
	if ((op[0] == OP_MUL || op[0] == OP_ADD || op[0] == OP_DIV || op[0] == OP_POW || op[0] == OP_POWF || op[0] == OP_MAX) && (op[3] < 0 || op[3] >= nregs || !ptrs[op[3]])) {
		rb_raise(rb_eArgError, "Bad plan operand at word %zu", pc);
	}
	if ((op[0] == OP_FILL && (op[2] < 0 || (size_t)op[2] + 2 > nscalars)) ||
			((op[0] == OP_MULS || op[0] == OP_ADDS || op[0] == OP_DIVS || op[0] == OP_LENGTH_SAMPLES) && (op[3] < 0 || (size_t)op[3] + 2 > nscalars))) {
		rb_raise(rb_eArgError, "Bad plan scalar at word %zu", pc);
	}
}

// The SVF op's operands for one lane, checked (see OP_SVF).
static void svf_operands(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, VALUE objects,
		struct mb_plan_param prm[3], VALUE *obj, _Bool *remember)
{
	float *const *ptrs = R->p;
	const char *cplx = R->c;
	if (cplx[op[1]] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan SVF filters are real");
	if (op[6] < 0 || op[6] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan SVF object at word %zu", pc);
	if (op[7] < 0 || (size_t)op[7] + 4 > nscalars) rb_raise(rb_eArgError, "Bad plan SVF scalars at word %zu", pc);
	for (int k = 0; k < 3; k++) {
		int r = op[3 + k];
		if (r >= nregs || (r >= 0 && (cplx[r] || !ptrs[r]))) rb_raise(rb_eArgError, "Bad plan SVF parameter register at word %zu", pc);
		prm[k].p = r >= 0 ? ptrs[r] : NULL;
		prm[k].scalar = sc[op[7] + k];
		// (a holding knob or Constant: its number, as a number written there)
		if (reg_held(R, r, &prm[k].scalar)) prm[k].p = NULL;
	}
	*obj = rb_ary_entry(objects, op[6]);
	*remember = sc[op[7] + 3] != 0;
}

// The four-pole op's operands for one lane, checked (see OP_FOUR_POLE):
// the cutoff, resonance, and drive (its p NULL unless a live drive).
static void four_pole_operands(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, VALUE objects,
		struct mb_plan_param prm[3], VALUE *obj)
{
	float *const *ptrs = R->p;
	const char *cplx = R->c;
	if (cplx[op[1]] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan four-pole filters are real");
	if (op[5] < 0 || op[5] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan four-pole object at word %zu", pc);
	if (op[6] < 0 || (size_t)op[6] + 17 > nscalars) rb_raise(rb_eArgError, "Bad plan four-pole scalars at word %zu", pc);
	for (int k = 0; k < 2; k++) {
		int r = op[3 + k];
		if (r >= nregs || (r >= 0 && (cplx[r] || !ptrs[r]))) rb_raise(rb_eArgError, "Bad plan four-pole parameter register at word %zu", pc);
		prm[k].p = r >= 0 ? ptrs[r] : NULL;
		prm[k].scalar = sc[op[6] + 15 + k];
		// (a holding knob: its number, as a number written there)
		if (reg_held(R, r, &prm[k].scalar)) prm[k].p = NULL;
	}
	int r = op[7];
	if (r >= nregs || (r >= 0 && (cplx[r] || !ptrs[r]))) rb_raise(rb_eArgError, "Bad plan four-pole drive register at word %zu", pc);
	prm[2].p = r >= 0 ? ptrs[r] : NULL;
	prm[2].scalar = sc[op[6] + 2];
	if (reg_held(R, r, &prm[2].scalar)) prm[2].p = NULL;
	*obj = rb_ary_entry(objects, op[5]);
}

// The four-pole settings +cfg+ (sc[op[6]...], FOUR_POLE_SETTINGS values)
// for a drive +drive+ from four_pole_operands: a holding drive register's
// number is the drive, as a number drive is (the filter's own, cfg[2]), so
// the kernel runs its fixed-drive path; otherwise +cfg+ as it is.
#define FOUR_POLE_SETTINGS 17
static const double *four_pole_settings(const int32_t *op, const double *cfg, const struct mb_plan_param *drive, double *copy)
{
	if (op[7] < 0 || drive->p) return cfg;
	memcpy(copy, cfg, FOUR_POLE_SETTINGS * sizeof(double));
	copy[2] = drive->scalar;
	return copy;
}

// The biquad op's operands for one lane, checked (see OP_BIQUAD).
static void biquad_operands(const int32_t *op, size_t pc, const struct regs *R, long nregs, VALUE objects, VALUE *obj)
{
	float *const *ptrs = R->p;
	const char *cplx = R->c;
	if (cplx[op[1]] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan biquad filters are real");
	if (op[5] < 0 || op[5] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan biquad object at word %zu", pc);
	for (int k = 3; k <= 4; k++) {
		if (op[k] < 0 || op[k] >= nregs || cplx[op[k]] || !ptrs[op[k]]) rb_raise(rb_eArgError, "Bad plan biquad parameter register at word %zu", pc);
	}
	*obj = rb_ary_entry(objects, op[5]);
}

// The note frequency op's tuning object for one lane, checked.
static VALUE note_freq_operands(const int32_t *op, size_t pc, const struct regs *R, VALUE objects)
{
	if (R->c[op[1]] || R->c[op[2]]) rb_raise(rb_eArgError, "Plan note frequencies are real only");
	if (op[3] < 0 || op[3] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan tuning object at word %zu", pc);
	return rb_ary_entry(objects, op[3]);
}

// OP_NOTE_FREQ with the tuning's note number +tnum+ and frequency +tfrq+.
static void run_note_freq(const int32_t *op, const struct regs *R, double tnum, double tfrq, size_t n)
{
	float *D = R->p[op[1]];
	const float *A = R->p[op[2]];
	if (op[4]) {
		mb_vec_note_freq(D, A, n, tnum, tfrq);
	} else {
		for (size_t i = 0; i < n; i++) D[i] = mb_num2freq(A[i], tnum, tfrq);
	}
}

/*
 * OP_SAMPLE_HOLD: GraphNode::SampleHold#process on the trigger register
 * (op[2]) and source register (op[3], or -1 for random values drawn with
 * SampleHold#plan_draw), with the node's @held (nil before the first
 * block: the source's first sample or a draw) and @prev (the trigger's last
 * sample): at each rising edge (> 0 after <= 0) the held value becomes the
 * source's sample there (or a draw).
 */
static void run_sample_hold(const int32_t *op, size_t pc, const struct regs *R, long nregs, VALUE objects, size_t n)
{
	if (R->c[op[1]] || R->c[op[2]]) rb_raise(rb_eArgError, "Plan sample and hold is real");
	if (op[3] >= nregs || (op[3] >= 0 && (R->c[op[3]] || !R->p[op[3]]))) rb_raise(rb_eArgError, "Bad plan sample and hold source at word %zu", pc);
	if (op[4] < 0 || op[4] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan sample and hold object at word %zu", pc);
	if (n == 0) {
		return;
	}

	VALUE node = rb_ary_entry(objects, op[4]);
	const float *T = R->p[op[2]];
	const float *S = op[3] >= 0 ? R->p[op[3]] : NULL;
	float *D = R->p[op[1]];

	VALUE held_v = rb_ivar_get(node, id_held);
	double held;
	if (NIL_P(held_v)) {
		held = S ? (double)S[0] : NUM2DBL(rb_funcall(node, id_plan_draw, 0));
	} else {
		held = NUM2DBL(held_v);
	}
	_Bool prev_pos = NUM2DBL(rb_ivar_get(node, id_prev)) > 0;

	for (size_t i = 0; i < n; i++) {
		_Bool pos = T[i] > 0;
		if (pos && !prev_pos) {
			held = S ? (double)S[i] : NUM2DBL(rb_funcall(node, id_plan_draw, 0));
		}
		D[i] = (float)held;
		prev_pos = pos;
	}

	rb_ivar_set(node, id_prev, DBL2NUM(T[n - 1]));
	rb_ivar_set(node, id_held, DBL2NUM(held));
	RB_GC_GUARD(node);
}

// A contiguous 1D DFloat ivar +id+ of +node+ with exactly +len+ values, for
// writing if +write+ (a derivative's or integral's state and settings).
static double *calculus_ivar(VALUE node, ID id, long len, _Bool write, const char *what)
{
	VALUE v = rb_ivar_get(node, id);
	if (CLASS_OF(v) != numo_cDFloat || RNARRAY_NDIM(v) != 1 || !RTEST(nary_check_contiguous(v)) || (long)RNARRAY_SIZE(v) != len) {
		rb_raise(rb_eArgError, "A planned %s must be a contiguous DFloat of %ld values", what, len);
	}
	if (!write) return (double *)(nary_get_pointer_for_read(v) + nary_get_offset(v));
	if (OBJ_FROZEN(v)) rb_raise(rb_eFrozenError, "A planned %s is frozen", what);
	return (double *)(nary_get_pointer_for_write(v) + nary_get_offset(v));
}

/*
 * OP_DERIVATIVE: dst, a, object: GraphNode::Derivative (FastControl.derivative)
 * of the real register a, on the node's @state and @settings (see
 * mb_calculus.h).
 */
static void run_derivative(const int32_t *op, size_t pc, const struct regs *R, VALUE objects, size_t n)
{
	if (R->c[op[1]] || R->c[op[2]]) rb_raise(rb_eArgError, "Plan derivatives are real");
	if (op[3] < 0 || op[3] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan derivative object at word %zu", pc);
	VALUE node = rb_ary_entry(objects, op[3]);
	double *st = calculus_ivar(node, id_state, MB_DERIVATIVE_STATE_LENGTH, 1, "derivative's state");
	const double *set = calculus_ivar(node, id_settings, MB_DERIVATIVE_SETTINGS_LENGTH, 0, "derivative's settings");
	if (set[0] != 0 && set[0] != 1) rb_raise(rb_eArgError, "The derivative mode must be 0 (backward) or 1 (central)");
	mb_derivative(R->p[op[1]], R->p[op[2]], st, set[0] != 0, set[1], n);
	RB_GC_GUARD(node);
}

/*
 * OP_INTEGRAL: dst, a, reset, object: GraphNode::Integral
 * (FastControl.integral) of the real register a, restarting at rising edges
 * of the reset register (-1: none), on the node's @state and @settings (see
 * mb_calculus.h).
 */
static void run_integral(const int32_t *op, size_t pc, const struct regs *R, long nregs, VALUE objects, size_t n)
{
	if (R->c[op[1]] || R->c[op[2]]) rb_raise(rb_eArgError, "Plan integrals are real");
	if (op[3] >= nregs || (op[3] >= 0 && (R->c[op[3]] || !R->p[op[3]]))) rb_raise(rb_eArgError, "Bad plan integral reset at word %zu", pc);
	if (op[4] < 0 || op[4] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan integral object at word %zu", pc);
	VALUE node = rb_ary_entry(objects, op[4]);
	double *st = calculus_ivar(node, id_state, MB_INTEGRAL_STATE_LENGTH, 1, "integral's state");
	const double *set = calculus_ivar(node, id_settings, MB_INTEGRAL_SETTINGS_LENGTH, 0, "integral's settings");
	if (set[2] != 0 && set[2] != 1) rb_raise(rb_eArgError, "The integral clamp flag must be 0 or 1");
	mb_integral(R->p[op[1]], R->p[op[2]], op[3] >= 0 ? R->p[op[3]] : NULL, st, set[0], set[1], set[2] != 0, set[3], set[4], n);
	RB_GC_GUARD(node);
}

// OP_UNARY: a function of each sample as Numo (float32 buffers: C's double
// floor/ceil/round and fabs, complex hypot and atan2 in double, rounded to
// float) and FastSound (logf, log2f, log10f) compute it.
static void run_unary(const int32_t *op, size_t pc, const struct regs *R, size_t n)
{
	float *D = R->p[op[1]];
	const float *A = R->p[op[2]];
	int fn = op[3];
	if (fn < 0 || fn >= UN_COUNT) rb_raise(rb_eArgError, "Bad plan unary function %d at word %zu", fn, pc);
	if (R->c[op[1]] || R->c[op[2]] != (fn == UN_CABS || fn == UN_CARG)) rb_raise(rb_eArgError, "Bad plan unary operand types at word %zu", pc);

	switch (fn) {
		case UN_FLOOR: for (size_t i = 0; i < n; i++) D[i] = (float)floor((double)A[i]); break;
		case UN_CEIL: for (size_t i = 0; i < n; i++) D[i] = (float)ceil((double)A[i]); break;
		case UN_ROUND: for (size_t i = 0; i < n; i++) D[i] = (float)round((double)A[i]); break;
		case UN_LN: for (size_t i = 0; i < n; i++) D[i] = logf(A[i]); break;
		case UN_LOG2: for (size_t i = 0; i < n; i++) D[i] = log2f(A[i]); break;
		case UN_LOG10: for (size_t i = 0; i < n; i++) D[i] = log10f(A[i]); break;
		case UN_ABS: for (size_t i = 0; i < n; i++) D[i] = (float)fabs((double)A[i]); break;
		case UN_SIGN_ARG: {
			// Numo: the sign bits cast to float, times Math::PI cast to float
			float pi = (float)M_PI;
			for (size_t i = 0; i < n; i++) {
				float bit = signbit(A[i]) ? 1.0f : 0.0f;
				D[i] = bit * pi;
			}
			break;
		}
		case UN_CABS: for (size_t i = 0; i < n; i++) D[i] = (float)hypot((double)A[2 * i], (double)A[2 * i + 1]); break;
		case UN_CARG: for (size_t i = 0; i < n; i++) D[i] = (float)atan2((double)A[2 * i + 1], (double)A[2 * i]); break;
	}
}

// A real signal of an op: register +r+ (NULL: an optional input that
// ended, read as 0), or +scalar+ for r = -1.
static void op_signal(struct mb_signal *s, const struct regs *R, long nregs, int r, double scalar, size_t pc)
{
	s->step = 1;
	if (r >= 0) {
		if (r >= nregs || R->c[r]) rb_raise(rb_eArgError, "Bad plan signal register at word %zu", pc);
		s->ptr = R->p[r];
		s->scalar = 0.0;
	} else {
		s->ptr = NULL;
		s->scalar = scalar;
	}
}

// op_signal for an operand that takes a number: a holding knob's or
// Constant's register gives its number, as the number written in its
// place would (GraphNode::Held); +time+: a length in samples, snapped as
// Length::Source#constant_samples snaps a number.
static void op_param(struct mb_signal *s, const struct regs *R, long nregs, int r, double scalar, size_t pc, _Bool time)
{
	op_signal(s, R, nregs, r, scalar, pc);
	double v;
	if (reg_held(R, r, &v)) {
		s->ptr = NULL;
		s->scalar = time ? length_snap(v) : v;
	}
}

// OP_DYNAMICS: dst, nch, object, sc, nside, nch input registers, nch - 1
// more destination registers (channels 1 and up; channel 0 is dst), nside
// side registers, then MB_PLAN_DYN_SIGNALS signal registers (times, then
// the live controls; -1: the scalar sc[k]);
// object: the GraphNode::Dynamics (see mb_plan_dynamics).  Every channel
// runs in one kernel call (a linked multichannel compressor shares one
// detector).  The register allocator gives every destination its own slot,
// apart from the operands.
static void run_dynamics(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, VALUE objects, size_t n)
{
	long nch = op[2];
	long nside = op[5];
	if (op[3] < 0 || op[3] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan dynamics object at word %zu", pc);
	if (op[4] < 0 || (size_t)op[4] + MB_PLAN_DYN_SIGNALS > nscalars) rb_raise(rb_eArgError, "Bad plan dynamics scalars at word %zu", pc);
	const int32_t *ins = op + 6;
	const int32_t *dsts = ins + nch;
	const int32_t *sides = dsts + nch - 1;
	const int32_t *times = sides + nside;

	float *out[nch];
	struct mb_signal in[nch], side[nside], tim[MB_PLAN_DYN_SIGNALS];
	for (long c = 0; c < nch; c++) {
		int d = c == 0 ? op[1] : dsts[c - 1];
		if (d < 0 || d >= nregs || !R->p[d] || R->c[d]) rb_raise(rb_eArgError, "Bad plan dynamics destination at word %zu", pc);
		if (ins[c] < 0 || ins[c] >= nregs || !R->p[ins[c]]) rb_raise(rb_eArgError, "Bad plan dynamics input at word %zu", pc);
		out[c] = R->p[d];
		op_signal(&in[c], R, nregs, ins[c], 0.0, pc);
	}
	for (long k = 0; k < nside; k++) op_signal(&side[k], R, nregs, sides[k], 0.0, pc);
	for (long k = 0; k < MB_PLAN_DYN_SIGNALS; k++) op_param(&tim[k], R, nregs, times[k], sc[op[4] + k], pc, k < MB_PLAN_DYN_TIMES);
	mb_plan_dynamics(out, nch, in, side, nside, tim, rb_ary_entry(objects, op[3]), n);
}

// OP_FILTER_BANK: dst, nch, object, a, nsig, sc, nch - 1 more destination
// registers (channels 1 and up; channel 0 is dst), then nsig signal
// registers (-1: the scalar sc[k]; a held one: its number); object: the
// GraphNode::FilterBank (see mb_plan_filter_bank).  Every channel comes from one kernel call.  The
// register allocator gives every destination its own slot, apart from the
// operands.
static void run_filter_bank(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, VALUE objects, size_t n)
{
	long nch = op[2];
	long nsig = op[5];
	if (op[3] < 0 || op[3] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan filter bank object at word %zu", pc);
	if (op[6] < 0 || (size_t)op[6] + (size_t)nsig > nscalars) rb_raise(rb_eArgError, "Bad plan filter bank scalars at word %zu", pc);
	if (op[4] < 0 || op[4] >= nregs || !R->p[op[4]]) rb_raise(rb_eArgError, "Bad plan filter bank input at word %zu", pc);
	const int32_t *dsts = op + 7;
	const int32_t *sigs = dsts + nch - 1;

	float *out[MB_FB_MAX_CHANNELS];
	for (long c = 0; c < nch; c++) {
		int d = c == 0 ? op[1] : dsts[c - 1];
		if (d < 0 || d >= nregs || !R->p[d] || R->c[d]) rb_raise(rb_eArgError, "Bad plan filter bank destination at word %zu", pc);
		out[c] = R->p[d];
	}
	struct mb_signal x, sig[nsig > 0 ? nsig : 1];
	op_signal(&x, R, nregs, op[4], 0.0, pc);
	for (long k = 0; k < nsig; k++) {
		if (sigs[k] >= nregs || (sigs[k] >= 0 && !R->p[sigs[k]])) rb_raise(rb_eArgError, "A planned filter bank's input is missing at word %zu", pc);
		double held;
		if (reg_held(R, sigs[k], &held)) {
			// (a holding knob or Constant: its number, as written in its place)
			sig[k] = (struct mb_signal){ .scalar = held, .ptr = NULL, .step = 0 };
		} else {
			op_signal(&sig[k], R, nregs, sigs[k], sc[op[6] + k], pc);
		}
	}
	mb_plan_filter_bank(out, nch, &x, sig, nsig, rb_ary_entry(objects, op[3]), n);
}

// OP_MIX: dst, nterms, sc, then nterms real registers: one output row of
// MB::FastSound.matrix_mix (ChannelMixer with real number gains), with the
// same float steps: dst starts at 0, then each term in order adds
// (float)w * term, where w = sc[k] is skipped when 0 and adds or subtracts
// the term without multiplying when 1 or -1.  (The register allocator
// never gives dst a term's slot.)
static void run_mix(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, size_t n)
{
	long nterms = op[2];
	if (op[3] < 0 || (size_t)op[3] + (size_t)nterms > nscalars) rb_raise(rb_eArgError, "Bad plan mix scalars at word %zu", pc);
	if (R->c[op[1]]) rb_raise(rb_eArgError, "Plan mixes are real");
	for (long k = 0; k < nterms; k++) {
		int r = op[4 + k];
		if (r < 0 || r >= nregs || !R->p[r] || R->c[r] || r == op[1]) rb_raise(rb_eArgError, "Bad plan mix term at word %zu", pc);
	}

	float *D = R->p[op[1]];
	memset(D, 0, n * sizeof(float));
	for (long k = 0; k < nterms; k++) {
		double c = sc[op[3] + k];
		const float *x = R->p[op[4 + k]];
		if (c == 0) {
			continue;
		} else if (c == 1) {
			for (size_t i = 0; i < n; i++) D[i] += x[i];
		} else if (c == -1) {
			for (size_t i = 0; i < n; i++) D[i] -= x[i];
		} else {
			float cf = (float)c;
			for (size_t i = 0; i < n; i++) D[i] += cf * x[i];
		}
	}
}

// OP_DECIMATE: dst, a, rate, mix, object, sc: GraphNode::Decimator on the
// real register a at the hold rate register (-1: the scalar sc[0]), then
// blended with a by the mix register (-1: the scalar sc[1]) unless sc[2] is
// 0 (a numeric mix of 1); object: the GraphNode::Decimator (see
// mb_plan_decimate).
static void run_decimate(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, VALUE objects, size_t n)
{
	if (R->c[op[1]] || R->c[op[2]]) rb_raise(rb_eArgError, "Plan decimators are real");
	if (op[5] < 0 || op[5] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan decimator object at word %zu", pc);
	if (op[6] < 0 || (size_t)op[6] + 3 > nscalars) rb_raise(rb_eArgError, "Bad plan decimator scalars at word %zu", pc);
	if ((op[3] >= 0 && !R->p[op[3]]) || (op[4] >= 0 && !R->p[op[4]])) rb_raise(rb_eArgError, "A planned decimator's input is missing at word %zu", pc);
	const double *s = sc + op[6];
	struct mb_signal in, rate, mix;
	op_signal(&in, R, nregs, op[2], 0.0, pc);
	op_param(&rate, R, nregs, op[3], s[0], pc, 0);
	op_param(&mix, R, nregs, op[4], s[1], pc, 0);
	mb_plan_decimate(R->p[op[1]], &in, &rate, s[2] != 0 ? &mix : NULL, rb_ary_entry(objects, op[5]), n);
}

// OP_RESONATOR: dst, a, freq, decay, object, sc, modal: GraphNode::Resonator
// (or ModalResonator if modal is 1) on the real register a, at the frequency
// register (-1: the scalar sc[0], Hz) with the decay register (-1: the
// scalar sc[1], samples to -60 dB); object: the node (see
// mb_plan_resonator).
static void run_resonator(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, VALUE objects, size_t n)
{
	if (R->c[op[1]] || R->c[op[2]]) rb_raise(rb_eArgError, "Plan resonators are real");
	if (op[5] < 0 || op[5] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan resonator object at word %zu", pc);
	if (op[6] < 0 || (size_t)op[6] + 2 > nscalars) rb_raise(rb_eArgError, "Bad plan resonator scalars at word %zu", pc);
	if (op[7] != 0 && op[7] != 1) rb_raise(rb_eArgError, "Bad plan resonator kind at word %zu", pc);
	if ((op[3] >= 0 && !R->p[op[3]]) || (op[4] >= 0 && !R->p[op[4]])) rb_raise(rb_eArgError, "A planned resonator's input is missing at word %zu", pc);
	const double *s = sc + op[6];
	struct mb_signal in, freq, decay;
	op_signal(&in, R, nregs, op[2], 0.0, pc);
	op_param(&freq, R, nregs, op[3], s[0], pc, 0);
	op_param(&decay, R, nregs, op[4], s[1], pc, 1);
	mb_plan_resonator(R->p[op[1]], &in, &freq, &decay, op[7], rb_ary_entry(objects, op[5]), n);
}

// OP_UNISON: dst, d, f, sc: one copy's frequency of a Unison::Detune in
// :exact mode, as FastUnison.exact computes it (and FastUnison.scale for a
// constant detune: the ratio is the same exp of the same product):
// (float)(f * exp(fraction * ((double)d * ln(2) / 12))), with the detune d
// in semitones and the frequency f a register (read as float32) or, for f
// -1, the double sc[1]; sc[0] is the copy's fraction.  exp runs only when d
// changes (bit for bit the same: the same operands give the same result).
#define UNISON_LOG_SEMITONE (0.69314718055994530942 / 12.0)
static void run_unison(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, size_t n)
{
	int fr = op[3];
	if (R->c[op[1]] || R->c[op[2]] || fr >= nregs || (fr >= 0 && (R->c[fr] || !R->p[fr]))) rb_raise(rb_eArgError, "Bad plan unison operands at word %zu", pc);
	if (op[4] < 0 || (size_t)op[4] + 2 > nscalars) rb_raise(rb_eArgError, "Bad plan unison scalars at word %zu", pc);

	float *D = R->p[op[1]];
	const float *det = R->p[op[2]];
	const float *F = fr >= 0 ? R->p[fr] : NULL;
	const double frac = sc[op[4]];
	double f_scalar = sc[op[4] + 1];
	if (reg_held(R, fr, &f_scalar)) F = NULL; // (a holding knob or Constant: its number)

	float last = 0.0f;
	double ratio = 0.0;
	_Bool have = 0;
	for (size_t i = 0; i < n; i++) {
		float d = det[i];
		if (!have || d != last) {
			ratio = exp(frac * ((double)d * UNISON_LOG_SEMITONE));
			last = d;
			have = 1;
		}
		double f = F ? (double)F[i] : f_scalar;
		D[i] = (float)(f * ratio);
	}
}

// OP_PAN_GAIN: dst, a, law, side, sc: one side's gain (side 0 left, 1
// right) of a pan law for the real positions a, as FastArithmetic.pan and
// Numo compute ChannelMixer::PanLaws on float32 buffers: the position (times
// (float)sc[1] first when sc[0] is nonzero: a unison slot times its spread)
// clipped to -1..1 (NaN stays NaN), then law 0 (:equal_power) (float)cos or
// sin of (p + 1) * (float)(pi / 4); 1 (:linear) (1 - p) * 0.5 or (p + 1) *
// 0.5; 2 (:minus_4_5db) those to the power (float)0.75; 3 (:balance) the
// :equal_power cos or sin times (float)sqrt(2), clipped to 0..1.
//
// The stereo laws' sides are cells of the 2x2 matrix (row times 2 plus
// column, 0..3; PanLaws.linear_stereo and .stereo): 5, 6, 7 (:balance_0db,
// _3db, _6db) and 8 (:add_channels), straight lines, and 9 (:constant_power)
// and 10 (:balance), laws 0 and 3 on the diagonal.  4 is
// ChannelMixer::Width's gains for a width (side 0: (w + 1) * 0.5, side 1:
// (1 - w) * 0.5), which isn't clipped.
//
// A register that holds a number (GraphNode::Held) gives the gain a written
// number does: in double, by the same steps, cast once (pan_gain_number).  A law
// plus PAN_NEVER_HELD reads its samples all the same (a unison's spread,
// whose gains are then scaled in float32, planned and unplanned).
#define PAN_NEVER_HELD 16

static double pan_gain_number(int law, int side, double p)
{
	const double quarter_pi = M_PI / 4;
	if (law == 4) {
		double w = side == 0 ? p + 1.0 : 1.0 - p;
		return w * 0.5;
	}
	if (p < -1.0) p = -1.0;
	if (p > 1.0) p = 1.0;
	if (law == 9 || law == 10) {
		if (side == 1 || side == 2) return 0.0;
		side = side == 3;
		law = law == 9 ? 0 : 3;
	}
	if (law == 0 || law == 3) {
		double angle = (p + 1.0) * quarter_pi;
		double g = side == 0 ? cos(angle) : sin(angle);
		if (law == 3) {
			g = g * sqrt(2.0);
			if (g > 1.0) g = 1.0;
		}
		return g;
	}
	if (law == 1 || law == 2) {
		double s = side == 0 ? 1.0 - p : p + 1.0;
		double g = s * 0.5;
		return law == 2 ? pow(g, 0.75) : g;
	}

	double u = p < 0.0 ? 0.0 : p;
	double v = p > 0.0 ? 0.0 : -p;
	double keep = side < 2 ? 1.0 - u : 1.0 - v;
	if (law == 8) return side == 1 ? v : side == 2 ? u : keep;
	if (side == 1 || side == 2) return 0.0;
	double c = law == 5 ? 1.0 : law == 6 ? sqrt(0.5) : 0.5;
	if (c == 1.0) return keep;
	double near = (side == 0 ? v : u) * (1.0 - c);
	near = near + c;
	return near * keep;
}

static void run_pan_gain(const int32_t *op, size_t pc, const struct regs *R, const double *sc, size_t nscalars, size_t n)
{
	if (R->c[op[1]] || R->c[op[2]]) rb_raise(rb_eArgError, "Plan pan gains are real");
	int law = op[3], side = op[4];
	_Bool number = !(law & PAN_NEVER_HELD);
	law &= ~PAN_NEVER_HELD;
	if (law < 0 || law > 10 || side < 0 || side > (law < 5 ? 1 : 3)) rb_raise(rb_eArgError, "Bad plan pan law at word %zu", pc);
	if (op[5] < 0 || (size_t)op[5] + 2 > nscalars) rb_raise(rb_eArgError, "Bad plan pan scalars at word %zu", pc);

	float *D = R->p[op[1]];
	const float *A = R->p[op[2]];
	_Bool scaled = sc[op[5]] != 0;
	const float scale = (float)sc[op[5] + 1];
	const float quarter_pi = (float)(M_PI / 4);
	const float half = 0.5f;
	const float exponent = 0.75f;
	const float root2 = (float)sqrt(2.0);

	double held;
	if (number && reg_held(R, op[2], &held)) {
		if (scaled) held = sc[op[5] + 1] * held;
		const float gf = (float)pan_gain_number(law, side, held);
		for (size_t i = 0; i < n; i++) D[i] = gf;
		return;
	}

	if (law == 9 || law == 10) {
		if (side == 1 || side == 2) {
			memset(D, 0, n * sizeof(float));
			return;
		}
		side = side == 3;
		law = law == 9 ? 0 : 3;
	}

	if (law == 4) {
		for (size_t i = 0; i < n; i++) {
			float w = scaled ? scale * A[i] : A[i];
			w = side == 0 ? w + 1.0f : 1.0f - w;
			w = w * half;
			D[i] = w;
		}
		return;
	}

	if (law >= 5) {
		// PanLaws.linear_stereo's float32 steps, one statement each
		const double c = law == 6 ? sqrt(0.5) : 0.5;
		const float cf = (float)c;
		const float rest = (float)(1.0 - c);
		if (law != 8 && (side == 1 || side == 2)) {
			memset(D, 0, n * sizeof(float));
			return;
		}
		for (size_t i = 0; i < n; i++) {
			float p = A[i];
			if (scaled) p = scale * p;
			if (p < -1.0f) p = -1.0f;
			if (p > 1.0f) p = 1.0f;
			float u = p < 0.0f ? 0.0f : p;
			float v = p * -1.0f;
			if (v < 0.0f) v = 0.0f;
			float g;
			if (law == 8 && side == 1) {
				g = v;
			} else if (law == 8 && side == 2) {
				g = u;
			} else {
				g = (side < 2 ? u : v) * -1.0f;
				g = g + 1.0f;
				if (law == 6 || law == 7) {
					float near = (side == 0 ? v : u) * rest;
					near = near + cf;
					g = near * g;
				}
			}
			D[i] = g;
		}
		return;
	}

	for (size_t i = 0; i < n; i++) {
		float p = A[i];
		if (scaled) p = scale * p;
		if (p < -1.0f) p = -1.0f;
		if (p > 1.0f) p = 1.0f;

		float g;
		if (law == 0 || law == 3) {
			float angle = (p + 1.0f) * quarter_pi;
			g = side == 0 ? (float)cos((double)angle) : (float)sin((double)angle);
			if (law == 3) {
				g = g * root2;
				g = g < 0.0f ? 0.0f : (g > 1.0f ? 1.0f : g);
			}
		} else {
			g = side == 0 ? (1.0f - p) * half : (p + 1.0f) * half;
			if (law == 2) g = (float)pow((double)g, (double)exponent);
		}
		D[i] = g;
	}
}

// Runs the op at +pc+ (+op+) for one lane's registers +R+.
static void run_op(const int32_t *op, size_t pc, const struct regs *R, long nregs, const double *sc, size_t nscalars, VALUE objects, size_t n)
{
	float *const *ptrs = R->p;
	const char *cplx = R->c;
	int d = op[1];

	check_op(op, pc, R, nregs, nscalars);

	switch (op[0]) {
		case OP_FILL:
			fill(ptrs[d], cplx[d], sc[op[2]], sc[op[2] + 1], n);
			break;

		case OP_MUL:
			op_mul(R, d, op[2], op[3], n);
			break;

		case OP_MULS:
			op_muls(R, d, op[2], sc[op[3]], sc[op[3] + 1], n);
			break;

		case OP_LENGTH_SAMPLES:
			if (cplx[d] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan lengths are real");
			op_muls(R, d, op[2], sc[op[3]], 0.0, n);
			R->h[d] = R->h[op[2]];
			R->hv[d] = R->h[d] ? R->hv[op[2]] * sc[op[3]] : 0.0;
			break;

		case OP_ADD:
			op_add(R, d, op[2], op[3], n);
			break;

		case OP_ADDS:
			op_adds(R, d, op[2], sc[op[3]], sc[op[3] + 1], n);
			break;

		case OP_DIV: {
			if (cplx[d] || cplx[op[2]] || cplx[op[3]]) rb_raise(rb_eArgError, "Plan division is real only");
			float *D = ptrs[d];
			const float *A = ptrs[op[2]], *B = ptrs[op[3]];
			for (size_t i = 0; i < n; i++) D[i] = A[i] / B[i];
			break;
		}

		case OP_DIVS: {
			if (cplx[d] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan division is real only");
			float *D = ptrs[d];
			const float *A = ptrs[op[2]];
			float c = (float)sc[op[3]];
			for (size_t i = 0; i < n; i++) D[i] = A[i] / c;
			break;
		}

		case OP_POW: {
			if (cplx[d] || cplx[op[2]] || cplx[op[3]]) rb_raise(rb_eArgError, "Plan power is real only");
			float *D = ptrs[d];
			const float *A = ptrs[op[2]], *B = ptrs[op[3]];
			for (size_t i = 0; i < n; i++) D[i] = pow(A[i], B[i]);
			break;
		}

		case OP_POWF: {
			if (cplx[d] || cplx[op[2]] || cplx[op[3]]) rb_raise(rb_eArgError, "Plan power is real only");
			mb_vec_pow(ptrs[d], ptrs[op[2]], ptrs[op[3]], n);
			break;
		}

		case OP_SVF: {
			struct mb_plan_param prm[3];
			VALUE obj;
			_Bool remember;
			svf_operands(op, pc, R, nregs, sc, nscalars, objects, prm, &obj, &remember);
			mb_plan_svf(ptrs[d], ptrs[op[2]], &prm[0], &prm[1], &prm[2], remember, obj, n);
			break;
		}

		case OP_FOUR_POLE: {
			struct mb_plan_param prm[3];
			VALUE obj;
			double cfg[FOUR_POLE_SETTINGS];
			four_pole_operands(op, pc, R, nregs, sc, nscalars, objects, prm, &obj);
			mb_plan_four_pole(ptrs[d], ptrs[op[2]], &prm[0], &prm[1], &prm[2], four_pole_settings(op, sc + op[6], &prm[2], cfg), obj, n);
			break;
		}

		case OP_CLIP: {
			if (cplx[d] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan clips are real");
			if (op[3] < 0 || (size_t)op[3] + 2 > nscalars) rb_raise(rb_eArgError, "Bad plan clip scalars at word %zu", pc);
			float lo = (float)sc[op[3]], hi = (float)sc[op[3] + 1];
			float *D = ptrs[d];
			const float *A = ptrs[op[2]];
			for (size_t i = 0; i < n; i++) {
				float x = A[i];
				D[i] = x < lo ? lo : (x > hi ? hi : x);
			}
			break;
		}

		case OP_EXP: {
			if (cplx[d] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan exp is real");
			float *D = ptrs[d];
			const float *A = ptrs[op[2]];
			for (size_t i = 0; i < n; i++) D[i] = (float)exp((double)A[i]);
			break;
		}

		case OP_TIME_SCALE: {
			if (cplx[d] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan time scales are real");
			if (op[3] < 0 || (size_t)op[3] + 3 > nscalars) rb_raise(rb_eArgError, "Bad plan time scale scalars at word %zu", pc);
			const double *k = sc + op[3];
			float *D = ptrs[d];
			const float *A = ptrs[op[2]];
			double seconds = k[1], amount = k[2];
			if (k[0] == 0) {
				for (size_t i = 0; i < n; i++) D[i] = (float)(seconds * (1.0 - amount * (double)A[i]));
			} else {
				for (size_t i = 0; i < n; i++) D[i] = (float)(seconds * pow(2.0, -amount * ((double)A[i] - 60.0) / 12.0));
			}
			break;
		}

		case OP_BIQUAD: {
			VALUE obj;
			biquad_operands(op, pc, R, nregs, objects, &obj);
			mb_plan_biquad(ptrs[d], ptrs[op[2]], ptrs[op[3]], ptrs[op[4]], op[6], obj, n);
			break;
		}

		case OP_PART: {
			if (cplx[d] || !cplx[op[2]]) rb_raise(rb_eArgError, "Plan part needs a complex operand and a real result");
			float *D = ptrs[d];
			const float *A = ptrs[op[2]] + (op[3] ? 1 : 0);
			for (size_t i = 0; i < n; i++) D[i] = A[2 * i];
			break;
		}

		case OP_SHAPE:
			if (cplx[d] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan shapers are real only");
			if (op[3] < 0 || op[3] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan shaper object at word %zu", pc);
			if (op[4] < 0 || (size_t)op[4] + 4 > nscalars) rb_raise(rb_eArgError, "Bad plan shaper scalars at word %zu", pc);
			run_shape(op, R, sc, objects, n);
			break;

		case OP_NOTE_FREQ: {
			VALUE tuning = note_freq_operands(op, pc, R, objects);
			run_note_freq(op, R, NUM2DBL(rb_funcall(tuning, id_note, 0)), NUM2DBL(rb_funcall(tuning, id_frequency, 0)), n);
			break;
		}

		case OP_COPY:
			if (cplx[d] != cplx[op[2]]) rb_raise(rb_eArgError, "Plan copy needs registers of one type");
			memcpy(ptrs[d], ptrs[op[2]], n * (cplx[d] ? 2 : 1) * sizeof(float));
			break;

		case OP_EVENTS:
			if (cplx[d]) rb_raise(rb_eArgError, "Plan events are real");
			if (op[2] < 0 || op[2] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan event list at word %zu", pc);
			run_events(ptrs[d], rb_ary_entry(objects, op[2]), n);
			break;

		case OP_KEEP: {
			if (cplx[op[2]]) rb_raise(rb_eArgError, "Plan keep is real only");
			if (op[3] < 0 || op[3] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan keep object at word %zu", pc);
			if (n == 0) break;
			VALUE ko = rb_ary_entry(objects, op[3]);
			VALUE target = rb_ary_entry(ko, 0);
			VALUE name = rb_ary_entry(ko, 1);
			VALUE last = DBL2NUM(ptrs[op[2]][n - 1]);
			if (RB_TYPE_P(target, T_HASH)) {
				rb_hash_aset(target, name, last);
			} else {
				rb_ivar_set(target, SYM2ID(name), last);
			}
			break;
		}

		case OP_SMOOTH:
			if (cplx[d] || cplx[op[2]]) rb_raise(rb_eArgError, "Plan smoothing is real only");
			if (op[3] < 0 || op[3] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan smoother object at word %zu", pc);
			if (op[4] >= nregs || (op[4] >= 0 && (cplx[op[4]] || !ptrs[op[4]]))) rb_raise(rb_eArgError, "Bad plan smoother reset register at word %zu", pc);
			run_smooth(ptrs[d], ptrs[op[2]], op[4] >= 0 ? ptrs[op[4]] : NULL, rb_ary_entry(objects, op[3]), n);
			break;

		case OP_MAX: {
			if (cplx[d] || cplx[op[2]] || cplx[op[3]]) rb_raise(rb_eArgError, "Plan maximum is real only");
			float *D = ptrs[d];
			const float *A = ptrs[op[2]], *B = ptrs[op[3]];
			for (size_t i = 0; i < n; i++) {
				float a = A[i], b = B[i];
				D[i] = (a >= b || b != b) ? a : b;
			}
			break;
		}

		case OP_SAMPLE_HOLD:
			run_sample_hold(op, pc, R, nregs, objects, n);
			break;

		case OP_DERIVATIVE:
			run_derivative(op, pc, R, objects, n);
			break;

		case OP_INTEGRAL:
			run_integral(op, pc, R, nregs, objects, n);
			break;

		case OP_UNARY:
			run_unary(op, pc, R, n);
			break;

		case OP_DYNAMICS:
			if (op[2] < 0 || op[2] >= nregs || !ptrs[op[2]]) rb_raise(rb_eArgError, "Bad plan operand at word %zu", pc);
			run_dynamics(op, pc, R, nregs, sc, nscalars, objects, n);
			break;

		case OP_MIX:
			run_mix(op, pc, R, nregs, sc, nscalars, n);
			break;

		case OP_FILTER_BANK:
			run_filter_bank(op, pc, R, nregs, sc, nscalars, objects, n);
			break;

		case OP_DECIMATE:
			run_decimate(op, pc, R, nregs, sc, nscalars, objects, n);
			break;

		case OP_PAN_GAIN:
			run_pan_gain(op, pc, R, sc, nscalars, n);
			break;

		case OP_UNISON:
			run_unison(op, pc, R, nregs, sc, nscalars, n);
			break;

		case OP_RESONATOR:
			run_resonator(op, pc, R, nregs, sc, nscalars, objects, n);
			break;

		case OP_TAP: {
			if (op[3] < 0 || op[3] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan tap object at word %zu", pc);
			VALUE holder = rb_ary_entry(objects, op[3]);
			Check_Type(holder, T_ARRAY);
			VALUE buf = rb_ary_entry(holder, 0);
			VALUE want = cplx[op[2]] ? numo_cSComplex : numo_cSFloat;
			if (CLASS_OF(buf) != want || !RTEST(nary_check_contiguous(buf)) || RNARRAY_SIZE(buf) < n) {
				rb_raise(rb_eArgError, "Plan tap buffer must be a contiguous %s of at least %zu samples", cplx[op[2]] ? "SComplex" : "SFloat", n);
			}
			float *T = (float *)(nary_get_pointer_for_write(buf) + nary_get_offset(buf));
			memcpy(T, ptrs[op[2]], n * (cplx[op[2]] ? 2 : 1) * sizeof(float));
			RB_GC_GUARD(buf);
			break;
		}

		case OP_ENVELOPE:
			if (cplx[d]) rb_raise(rb_eArgError, "Plan envelopes are real");
			if (op[2] < 0 || op[2] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan envelope object at word %zu", pc);
			if (op[3] < 0 || (size_t)op[3] + 10 + 3 * (size_t)op[4] + 7 > nscalars) rb_raise(rb_eArgError, "Bad plan envelope scalars at word %zu", pc);
			run_envelope(op, R, sc, objects, n, nregs);
			break;

		case OP_TONE: {
			if (op[2] < 0 || op[2] >= RARRAY_LEN(objects)) rb_raise(rb_eArgError, "Bad plan tone object at word %zu", pc);
			if (op[12] < 0 || (size_t)op[12] + 16 > nscalars) rb_raise(rb_eArgError, "Bad plan tone scalars at word %zu", pc);
			for (int k = 5; k <= 11; k++) {
				if (op[k] >= nregs) rb_raise(rb_eArgError, "Bad plan tone input at word %zu", pc);
			}
			if ((op[5] >= 0 && !ptrs[op[5]]) || (op[6] >= 0 && !ptrs[op[6]]) || (op[7] >= 0 && !ptrs[op[7]]) || (op[10] >= 0 && !ptrs[op[10]]) || (op[11] >= 0 && !ptrs[op[11]])) {
				rb_raise(rb_eArgError, "A planned tone's input is missing at word %zu", pc);
			}
			if ((op[3] == TONE_SYNTH || op[3] == TONE_WAVETABLE) && cplx[d]) rb_raise(rb_eArgError, "Band-limited and wavetable plan tones are real");
			if (op[3] != TONE_NAIVE && op[3] != TONE_SYNTH && op[3] != TONE_WAVETABLE) rb_raise(rb_eArgError, "Bad plan tone kernel %d", op[3]);
			if (op[10] >= 0 && cplx[op[10]]) rb_raise(rb_eArgError, "A planned tone's gain must be real");
			if (op[4] < 0 || op[4] > OSC_PARABOLA) rb_raise(rb_eArgError, "Bad plan wave %d", op[4]);
			run_tone(op, R, sc, objects, n);
			break;
		}
	}
}

/*
 * FastPlan.gather_params(states, params, todo) -> count
 *
 * A region's params for one block without a Ruby call for those that hold
 * (live-params-4: knobs everywhere): +states+ is an Array of each param's
 * state (a contiguous DFloat [held, value], Constant#plan_param_state and
 * Knob#plan_param_state, or nil); a held one's value goes into +params+ (a
 * Float, as #plan_param would give it), and the indices of the others go
 * into +todo+ (an Int32 NArray at least as long), in order.  Returns how
 * many went into +todo+ (the region calls their #plan_param).  The Ruby
 * mirror is Plan::Region#gather_params_ruby.
 */
static VALUE ruby_gather_params(VALUE self, VALUE states, VALUE params, VALUE todo)
{
	Check_Type(states, T_ARRAY);
	Check_Type(params, T_ARRAY);
	long np = RARRAY_LEN(states);
	if (RARRAY_LEN(params) < np) rb_raise(rb_eArgError, "Plan params (%ld) fewer than their states (%ld)", RARRAY_LEN(params), np);
	if (CLASS_OF(todo) != numo_cInt32 || RNARRAY_NDIM(todo) != 1 || RNARRAY_SHAPE(todo)[0] < (size_t)np || !RTEST(nary_check_contiguous(todo))) {
		rb_raise(rb_eArgError, "Plan param todo list must be a contiguous Int32 NArray of at least %ld", np);
	}
	int32_t *t = (int32_t *)(nary_get_pointer_for_write(todo) + nary_get_offset(todo));
	long n = 0;
	for (long k = 0; k < np; k++) {
		VALUE st = rb_ary_entry(states, k);
		if (!NIL_P(st) && CLASS_OF(st) == numo_cDFloat && RNARRAY_NDIM(st) == 1 && RNARRAY_SHAPE(st)[0] >= 2 && RTEST(nary_check_contiguous(st))) {
			const double *d = (const double *)(nary_get_pointer_for_read(st) + nary_get_offset(st));
			if (d[0] == 1.0) {
				rb_ary_store(params, k, DBL2NUM(d[1]));
				continue;
			}
		}
		t[n++] = (int32_t)k;
	}
	RB_GC_GUARD(states);
	RB_GC_GUARD(todo);
	return LONG2NUM(n);
}

static VALUE ruby_run(VALUE self, VALUE words, VALUE scalars, VALUE objects, VALUE inputs, VALUE params,
		VALUE scratch, VALUE out, VALUE count_v)
{
	size_t n = NUM2SIZET(count_v);

	struct plan_words pw;
	parse_words(words, &pw);
	size_t nscalars;
	const double *sc = scalars_of(scalars, &nscalars);
	if (CLASS_OF(scratch) != numo_cSFloat || !RTEST(nary_check_contiguous(scratch))) rb_raise(rb_eArgError, "Plan scratch must be a contiguous SFloat NArray");
	Check_Type(objects, T_ARRAY);
	Check_Type(inputs, T_ARRAY);
	Check_Type(params, T_ARRAY);

	size_t stride = 0;
	float *mem = NULL;
	if (pw.nslots > 0) {
		stride = RNARRAY_SIZE(scratch) / pw.nslots;
		if (stride < 2 * n) rb_raise(rb_eArgError, "Plan scratch is too small for %zu samples", n);
		mem = (float *)(nary_get_pointer_for_write(scratch) + nary_get_offset(scratch));
	}

	float *ptrs[pw.nregs];
	char cplx[pw.nregs], held[pw.nregs];
	double hv[pw.nregs];
	struct regs R = { ptrs, cplx, held, hv };
	bind_registers(&pw, inputs, params, mem, stride, out, n, ptrs, cplx, held, hv);

	for (size_t pc = pw.first_op; pc < pw.nwords; ) {
		size_t len = op_length(&pw, pc);
		run_op(pw.w + pc, pc, &R, pw.nregs, sc, nscalars, objects, n);
		pc += len;
	}

	RB_GC_GUARD(words);
	RB_GC_GUARD(scalars);
	RB_GC_GUARD(objects);
	RB_GC_GUARD(inputs);
	RB_GC_GUARD(params);
	RB_GC_GUARD(scratch);
	RB_GC_GUARD(out);

	return out;
}

/*
 * FastPlan.run_lanes(words, scalars, objects, inputs, params, scratch, outs, count)
 *
 * Runs one program for several lanes at once (Plan::LaneGroup: the regions
 * of a Synth's voices, or any regions with the same lowered words): the
 * words are shared, and scalars, objects, inputs, params, and outs are
 * Arrays with one entry per lane (each as for FastPlan.run).  scratch holds
 * nslots * stride floats per lane (stride >= 2 * count).  Ops with
 * cross-lane kernels (recursions: OP_SVF, ...) run every lane at once, one
 * sample of all lanes after another (lane-major), so the lanes' independent
 * recursions fill the pipeline; the other ops run lane after lane.  Every
 * lane gets exactly the samples and states FastPlan.run would give it.
 */
static VALUE ruby_run_lanes(VALUE self, VALUE words, VALUE scalars_list, VALUE objects_list, VALUE inputs_list, VALUE params_list,
		VALUE scratch, VALUE outs, VALUE count_v)
{
	size_t n = NUM2SIZET(count_v);

	struct plan_words pw;
	parse_words(words, &pw);
	Check_Type(scalars_list, T_ARRAY);
	Check_Type(objects_list, T_ARRAY);
	Check_Type(inputs_list, T_ARRAY);
	Check_Type(params_list, T_ARRAY);
	Check_Type(outs, T_ARRAY);
	long L = RARRAY_LEN(outs);
	if (L < 1 || L > MB_PLAN_MAX_LANES) rb_raise(rb_eArgError, "Plan lanes must number 1 to %d", MB_PLAN_MAX_LANES);
	if (RARRAY_LEN(scalars_list) != L || RARRAY_LEN(objects_list) != L || RARRAY_LEN(inputs_list) != L || RARRAY_LEN(params_list) != L) {
		rb_raise(rb_eArgError, "Plan lane lists must all have %ld entries", L);
	}
	if (CLASS_OF(scratch) != numo_cSFloat || !RTEST(nary_check_contiguous(scratch))) rb_raise(rb_eArgError, "Plan scratch must be a contiguous SFloat NArray");

	size_t stride = 0;
	float *mem = NULL;
	if (pw.nslots > 0) {
		stride = RNARRAY_SIZE(scratch) / ((size_t)pw.nslots * (size_t)L);
		if (stride < 2 * n) rb_raise(rb_eArgError, "Plan scratch is too small for %ld lanes of %zu samples", L, n);
		mem = (float *)(nary_get_pointer_for_write(scratch) + nary_get_offset(scratch));
	}

	long nregs = pw.nregs;
	float *ptrs[L * nregs];
	char cplx[L * nregs], held[L * nregs];
	double hv[L * nregs];
	struct regs R[L];
	const double *sc[L];
	size_t nscalars[L];
	VALUE objects[L];

	for (long l = 0; l < L; l++) {
		sc[l] = scalars_of(rb_ary_entry(scalars_list, l), &nscalars[l]);
		objects[l] = rb_ary_entry(objects_list, l);
		Check_Type(objects[l], T_ARRAY);
		VALUE inputs = rb_ary_entry(inputs_list, l);
		VALUE params = rb_ary_entry(params_list, l);
		Check_Type(inputs, T_ARRAY);
		Check_Type(params, T_ARRAY);
		R[l].p = ptrs + l * nregs;
		R[l].c = cplx + l * nregs;
		R[l].h = held + l * nregs;
		R[l].hv = hv + l * nregs;
		bind_registers(&pw, inputs, params, mem ? mem + (size_t)l * (size_t)pw.nslots * stride : NULL, stride, rb_ary_entry(outs, l), n,
				ptrs + l * nregs, cplx + l * nregs, held + l * nregs, hv + l * nregs);
	}

	for (size_t pc = pw.first_op; pc < pw.nwords; ) {
		size_t len = op_length(&pw, pc);
		const int32_t *op = pw.w + pc;

		if (L > 1 && op[0] == OP_SVF) {
			float *dl[L];
			const float *al[L];
			struct mb_plan_param prm[3 * L];
			VALUE objs[L];
			_Bool remember[L];
			for (long l = 0; l < L; l++) {
				check_op(op, pc, &R[l], nregs, nscalars[l]);
				svf_operands(op, pc, &R[l], nregs, sc[l], nscalars[l], objects[l], prm + 3 * l, &objs[l], &remember[l]);
				dl[l] = R[l].p[op[1]];
				al[l] = R[l].p[op[2]];
			}
			mb_plan_svf_lanes((int)L, dl, al, prm, remember, objs, n);
		} else if (L > 1 && op[0] == OP_FOUR_POLE) {
			float *dl[L];
			const float *al[L];
			struct mb_plan_param prm[2 * L], drv[L];
			const double *cfg[L];
			double cfgs[L][FOUR_POLE_SETTINGS];
			VALUE objs[L];
			_Bool live = 0;
			for (long l = 0; l < L; l++) {
				check_op(op, pc, &R[l], nregs, nscalars[l]);
				struct mb_plan_param p3[3];
				four_pole_operands(op, pc, &R[l], nregs, sc[l], nscalars[l], objects[l], p3, &objs[l]);
				prm[2 * l] = p3[0];
				prm[2 * l + 1] = p3[1];
				drv[l] = p3[2];
				live = live || p3[2].p;
				cfg[l] = four_pole_settings(op, sc[l] + op[6], &p3[2], cfgs[l]);
				dl[l] = R[l].p[op[1]];
				al[l] = R[l].p[op[2]];
			}
			if (live) {
				// A live drive (delays-2): each lane on its own (the
				// lane-major kernel holds one drive per lane)
				for (long l = 0; l < L; l++) {
					mb_plan_four_pole(dl[l], al[l], &prm[2 * l], &prm[2 * l + 1], &drv[l], cfg[l], objs[l], n);
				}
			} else {
				mb_plan_four_pole_lanes((int)L, dl, al, prm, cfg, objs, n);
			}
		} else if (L > 1 && op[0] == OP_BIQUAD) {
			float *dl[L];
			const float *al[L], *cl[L], *ql[L];
			VALUE objs[L];
			for (long l = 0; l < L; l++) {
				check_op(op, pc, &R[l], nregs, nscalars[l]);
				biquad_operands(op, pc, &R[l], nregs, objects[l], &objs[l]);
				dl[l] = R[l].p[op[1]];
				al[l] = R[l].p[op[2]];
				cl[l] = R[l].p[op[3]];
				ql[l] = R[l].p[op[4]];
			}
			mb_plan_biquad_lanes((int)L, dl, al, cl, ql, op[6], objs, n);
		} else if (L > 1 && op[0] == OP_NOTE_FREQ) {
			// Lanes reading the same tuning object (e.g. the session's
			// current tuning) ask it once
			VALUE last = Qundef;
			double tnum = 0, tfrq = 0;
			for (long l = 0; l < L; l++) {
				check_op(op, pc, &R[l], nregs, nscalars[l]);
				VALUE tuning = note_freq_operands(op, pc, &R[l], objects[l]);
				if (tuning != last) {
					tnum = NUM2DBL(rb_funcall(tuning, id_note, 0));
					tfrq = NUM2DBL(rb_funcall(tuning, id_frequency, 0));
					last = tuning;
				}
				run_note_freq(op, &R[l], tnum, tfrq, n);
			}
		} else {
			for (long l = 0; l < L; l++) {
				run_op(op, pc, &R[l], nregs, sc[l], nscalars[l], objects[l], n);
			}
		}

		pc += len;
	}

	RB_GC_GUARD(words);
	RB_GC_GUARD(scalars_list);
	RB_GC_GUARD(objects_list);
	RB_GC_GUARD(inputs_list);
	RB_GC_GUARD(params_list);
	RB_GC_GUARD(scratch);
	RB_GC_GUARD(outs);

	return outs;
}


// The executor's enum values, for specs that check the Ruby side's tables.
static VALUE ruby_enums(VALUE self)
{
	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("reg_slot")), INT2NUM(REG_SLOT));
	rb_hash_aset(h, ID2SYM(rb_intern("max_lanes")), INT2NUM(MB_PLAN_MAX_LANES));
	rb_hash_aset(h, ID2SYM(rb_intern("reg_input")), INT2NUM(REG_INPUT));
	rb_hash_aset(h, ID2SYM(rb_intern("reg_param")), INT2NUM(REG_PARAM));
	rb_hash_aset(h, ID2SYM(rb_intern("reg_out")), INT2NUM(REG_OUT));
	rb_hash_aset(h, ID2SYM(rb_intern("reg_held")), INT2NUM(REG_HELD));
	rb_hash_aset(h, ID2SYM(rb_intern("reg_held_input")), INT2NUM(REG_INPUT_HELD));
	rb_hash_aset(h, ID2SYM(rb_intern("fill")), INT2NUM(OP_FILL));
	rb_hash_aset(h, ID2SYM(rb_intern("mul")), INT2NUM(OP_MUL));
	rb_hash_aset(h, ID2SYM(rb_intern("muls")), INT2NUM(OP_MULS));
	rb_hash_aset(h, ID2SYM(rb_intern("add")), INT2NUM(OP_ADD));
	rb_hash_aset(h, ID2SYM(rb_intern("adds")), INT2NUM(OP_ADDS));
	rb_hash_aset(h, ID2SYM(rb_intern("div")), INT2NUM(OP_DIV));
	rb_hash_aset(h, ID2SYM(rb_intern("divs")), INT2NUM(OP_DIVS));
	rb_hash_aset(h, ID2SYM(rb_intern("pow")), INT2NUM(OP_POW));
	rb_hash_aset(h, ID2SYM(rb_intern("part")), INT2NUM(OP_PART));
	rb_hash_aset(h, ID2SYM(rb_intern("tone")), INT2NUM(OP_TONE));
	rb_hash_aset(h, ID2SYM(rb_intern("copy")), INT2NUM(OP_COPY));
	rb_hash_aset(h, ID2SYM(rb_intern("shape")), INT2NUM(OP_SHAPE));
	rb_hash_aset(h, ID2SYM(rb_intern("note_freq")), INT2NUM(OP_NOTE_FREQ));
	rb_hash_aset(h, ID2SYM(rb_intern("events")), INT2NUM(OP_EVENTS));
	rb_hash_aset(h, ID2SYM(rb_intern("keep")), INT2NUM(OP_KEEP));
	rb_hash_aset(h, ID2SYM(rb_intern("envelope")), INT2NUM(OP_ENVELOPE));
	rb_hash_aset(h, ID2SYM(rb_intern("smooth")), INT2NUM(OP_SMOOTH));
	rb_hash_aset(h, ID2SYM(rb_intern("max")), INT2NUM(OP_MAX));
	rb_hash_aset(h, ID2SYM(rb_intern("powf")), INT2NUM(OP_POWF));
	rb_hash_aset(h, ID2SYM(rb_intern("svf")), INT2NUM(OP_SVF));
	rb_hash_aset(h, ID2SYM(rb_intern("four_pole")), INT2NUM(OP_FOUR_POLE));
	rb_hash_aset(h, ID2SYM(rb_intern("biquad")), INT2NUM(OP_BIQUAD));
	rb_hash_aset(h, ID2SYM(rb_intern("clip")), INT2NUM(OP_CLIP));
	rb_hash_aset(h, ID2SYM(rb_intern("exp")), INT2NUM(OP_EXP));
	rb_hash_aset(h, ID2SYM(rb_intern("time_scale")), INT2NUM(OP_TIME_SCALE));
	rb_hash_aset(h, ID2SYM(rb_intern("sample_hold")), INT2NUM(OP_SAMPLE_HOLD));
	rb_hash_aset(h, ID2SYM(rb_intern("unary")), INT2NUM(OP_UNARY));
	rb_hash_aset(h, ID2SYM(rb_intern("tap")), INT2NUM(OP_TAP));
	rb_hash_aset(h, ID2SYM(rb_intern("dynamics")), INT2NUM(OP_DYNAMICS));
	rb_hash_aset(h, ID2SYM(rb_intern("mix")), INT2NUM(OP_MIX));
	rb_hash_aset(h, ID2SYM(rb_intern("decimate")), INT2NUM(OP_DECIMATE));
	rb_hash_aset(h, ID2SYM(rb_intern("derivative")), INT2NUM(OP_DERIVATIVE));
	rb_hash_aset(h, ID2SYM(rb_intern("integral")), INT2NUM(OP_INTEGRAL));
	rb_hash_aset(h, ID2SYM(rb_intern("pan_gain")), INT2NUM(OP_PAN_GAIN));
	rb_hash_aset(h, ID2SYM(rb_intern("resonator")), INT2NUM(OP_RESONATOR));
	rb_hash_aset(h, ID2SYM(rb_intern("filter_bank")), INT2NUM(OP_FILTER_BANK));
	rb_hash_aset(h, ID2SYM(rb_intern("length_samples")), INT2NUM(OP_LENGTH_SAMPLES));
	rb_hash_aset(h, ID2SYM(rb_intern("unison")), INT2NUM(OP_UNISON));
	rb_hash_aset(h, ID2SYM(rb_intern("ev_ramp")), INT2NUM(EV_RAMP));
	rb_hash_aset(h, ID2SYM(rb_intern("events_held")), INT2NUM(EVENTS_HELD));
	rb_hash_aset(h, ID2SYM(rb_intern("events_impulses")), INT2NUM(EVENTS_IMPULSES));
	rb_hash_aset(h, ID2SYM(rb_intern("ev_fill")), INT2NUM(EV_FILL));
	rb_hash_aset(h, ID2SYM(rb_intern("ev_impulse")), INT2NUM(EV_IMPULSE));
	rb_hash_aset(h, ID2SYM(rb_intern("ev_glide")), INT2NUM(EV_GLIDE));
	rb_hash_aset(h, ID2SYM(rb_intern("ev_buffer")), INT2NUM(EV_BUFFER));
	rb_hash_aset(h, ID2SYM(rb_intern("env_state_size")), INT2NUM(ST_SIZE));
	rb_hash_aset(h, ID2SYM(rb_intern("tone_naive")), INT2NUM(TONE_NAIVE));
	rb_hash_aset(h, ID2SYM(rb_intern("tone_synth")), INT2NUM(TONE_SYNTH));
	rb_hash_aset(h, ID2SYM(rb_intern("tone_wavetable")), INT2NUM(TONE_WAVETABLE));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_sine")), INT2NUM(OSC_SINE));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_complex_sine")), INT2NUM(OSC_COMPLEX_SINE));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_triangle")), INT2NUM(OSC_TRIANGLE));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_complex_triangle")), INT2NUM(OSC_COMPLEX_TRIANGLE));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_square")), INT2NUM(OSC_SQUARE));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_complex_square")), INT2NUM(OSC_COMPLEX_SQUARE));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_ramp")), INT2NUM(OSC_RAMP));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_complex_ramp")), INT2NUM(OSC_COMPLEX_RAMP));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_gauss")), INT2NUM(OSC_GAUSS));
	rb_hash_aset(h, ID2SYM(rb_intern("osc_parabola")), INT2NUM(OSC_PARABOLA));
	rb_hash_aset(h, ID2SYM(rb_intern("bl_ramp")), INT2NUM(BL_RAMP));
	rb_hash_aset(h, ID2SYM(rb_intern("bl_square")), INT2NUM(BL_SQUARE));
	rb_hash_aset(h, ID2SYM(rb_intern("bl_triangle")), INT2NUM(BL_TRIANGLE));
	rb_hash_aset(h, ID2SYM(rb_intern("bl_sine")), INT2NUM(BL_SINE));
	rb_hash_aset(h, ID2SYM(rb_intern("bl_parabola")), INT2NUM(BL_PARABOLA));
	return h;
}

void Init_fast_plan(void)
{
	VALUE mb = rb_define_module("MB");
	VALUE sound = rb_define_module_under(mb, "Sound");
	VALUE fast_plan = rb_define_module_under(sound, "FastPlan");

	id_phase = rb_intern("@phase");
	id_blep = rb_intern("@blep");
	id_noise = rb_intern("@noise");
	id_jump_buffer = rb_intern("@jump_buffer");
	id_jump_left = rb_intern("@jump_left");
	id_last_freq = rb_intern("@last_freq");
	id_last_width = rb_intern("@last_width");
	id_last_scan = rb_intern("@last_scan");
	id_plan_reset = rb_intern("plan_reset");
	id_note = rb_intern("note");
	id_frequency = rb_intern("frequency");
	id_state = rb_intern("@state");
	id_plan_start = rb_intern("plan_start");
	id_ring1 = rb_intern("@ring1");
	id_ring2 = rb_intern("@ring2");
	id_table = rb_intern("@table");
	id_plan_wavetable = rb_intern("plan_wavetable");
	id_held = rb_intern("@held");
	id_prev = rb_intern("@prev");
	id_plan_draw = rb_intern("plan_draw");
	id_settings = rb_intern("@settings");

	rb_define_module_function(fast_plan, "gather_params", ruby_gather_params, 3);
	rb_define_module_function(fast_plan, "run", ruby_run, 8);
	rb_define_module_function(fast_plan, "run_lanes", ruby_run_lanes, 8);
	rb_define_module_function(fast_plan, "enums", ruby_enums, 0);
}
