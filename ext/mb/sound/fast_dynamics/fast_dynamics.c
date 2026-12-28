/*
 * Dynamics kernels for MB::Sound::GraphNode::Dynamics (compressors,
 * expanders, gates, ducking, companders), Dynamics::Limiter (lookahead
 * brickwall), Dynamics::Crossover (Linkwitz-Riley band splitting),
 * Dynamics::TransientShaper (attack and sustain from envelope followers),
 * and Dynamics::EnvelopeFollower (a level from sound).
 * See design/notes/dynamics.md.
 *
 * Every kernel has an exact Ruby mirror (Dynamics.process_ruby,
 * Dynamics::Limiter.process_ruby, Dynamics::Crossover.process_ruby,
 * Dynamics::TransientShaper.process_ruby,
 * Dynamics::EnvelopeFollower.process_ruby) doing
 * the same double operations in the same order (built with
 * -ffp-contract=off), so specs compare them for equality.  Signal inputs
 * are read as float32 values (see mb_read_signal_input).
 */
#include <math.h>
#include <string.h>

#include <ruby.h>
#include "numo/narray.h"

#include "mb_ext_helpers.h"
#include "mb_dynamics.h"
#include "mb_freq_shift.h"

// Filter states smaller than this are flushed to zero.
#define DYN_FLUSH 1e-30

static double *dyn_dfloat_ptr(VALUE v, long min_length, const char *name)
{
	if (CLASS_OF(v) != numo_cDFloat || RNARRAY_NDIM(v) != 1 || !RTEST(nary_check_contiguous(v))) {
		rb_raise(rb_eArgError, "%s must be a contiguous 1D Numo::DFloat", name);
	}
	if ((long)RNARRAY_SHAPE(v)[0] < min_length) {
		rb_raise(rb_eArgError, "%s must have at least %ld elements", name, min_length);
	}
	if (OBJ_FROZEN(v)) {
		rb_raise(rb_eFrozenError, "%s is frozen", name);
	}
	return (double *)(nary_get_pointer_for_write(v) + nary_get_offset(v));
}

static const double *dyn_dfloat_read(VALUE v, long min_length, const char *name)
{
	if (CLASS_OF(v) != numo_cDFloat || RNARRAY_NDIM(v) != 1 || !RTEST(nary_check_contiguous(v))) {
		rb_raise(rb_eArgError, "%s must be a contiguous 1D Numo::DFloat", name);
	}
	if ((long)RNARRAY_SHAPE(v)[0] < min_length) {
		rb_raise(rb_eArgError, "%s must have at least %ld elements", name, min_length);
	}
	return (const double *)(nary_get_pointer_for_read(v) + nary_get_offset(v));
}

// Checks that +outs+ is a non-empty Array of contiguous, unfrozen SFloats
// of one length, and returns that length.
static long dyn_check_outputs(VALUE outs)
{
	Check_Type(outs, T_ARRAY);
	long nch = RARRAY_LEN(outs);
	if (nch < 1) {
		rb_raise(rb_eArgError, "At least one output is required");
	}
	long n = -1;
	for (long c = 0; c < nch; c++) {
		VALUE o = rb_ary_entry(outs, c);
		if (CLASS_OF(o) != numo_cSFloat || RNARRAY_NDIM(o) != 1 || !RTEST(nary_check_contiguous(o))) {
			rb_raise(rb_eArgError, "Output %ld must be a contiguous 1D Numo::SFloat", c);
		}
		if (OBJ_FROZEN(o)) {
			rb_raise(rb_eFrozenError, "Output %ld is frozen", c);
		}
		long len = (long)RNARRAY_SHAPE(o)[0];
		if (n < 0) {
			n = len;
		} else if (len != n) {
			rb_raise(rb_eArgError, "Outputs must have the same length");
		}
	}
	return n;
}

/*
 * call-seq:
 *   MB::Sound::FastDynamics.compand(outs, ins, sides, curve, params, times, state, delay) -> outs
 *
 * +outs+ is an Array of contiguous Numo::SFloats (one per channel, all the
 * sample count long).  +ins+ is an Array of the same number of signals
 * (Numeric, nil for silence, or NArrays of the sample count).  +sides+ is
 * an Array of detector signals: with linking (params[DP_LINK]) any number,
 * all feeding one detector; otherwise one per channel.  +curve+ is a
 * DFloat of segments [x0, y0, b, c, d] (sorted by x0; the transfer curve,
 * input level dB to output level dB).  +params+ is a DFloat of DP_COUNT
 * settings, +times+ an Array of DT_COUNT signals: the five times in samples,
 * then the live controls (the curve's shift in dB, the scale of its gain
 * change, and the parallel mix; numbers 0, 1, and the mix leave the curve
 * as it is; see mb_dynamics.h's dyn_time).  +state+ is a
 * DFloat of DYN_DET_STATE entries per detector, the delay position, the
 * last makeup, and the DP_TURNS it was at (DYN_STATE);
 * +delay+ a DFloat of channels * lookahead samples (or nil without
 * lookahead).
 */
static VALUE ruby_compand(VALUE self, VALUE outs, VALUE ins, VALUE sides, VALUE curve, VALUE params, VALUE times, VALUE state, VALUE delay)
{
	long n = dyn_check_outputs(outs);
	long nch = RARRAY_LEN(outs);

	Check_Type(ins, T_ARRAY);
	Check_Type(sides, T_ARRAY);
	Check_Type(times, T_ARRAY);
	if (RARRAY_LEN(ins) != nch) {
		rb_raise(rb_eArgError, "Expected %ld inputs (got %ld)", nch, RARRAY_LEN(ins));
	}
	if (RARRAY_LEN(times) != DT_COUNT) {
		rb_raise(rb_eArgError, "Expected %d times and controls", DT_COUNT);
	}

	const double *par = dyn_dfloat_read(params, DP_COUNT, "Params");
	int link = par[DP_LINK] != 0;
	long la = (long)par[DP_LOOKAHEAD];
	if (la < 0) {
		rb_raise(rb_eArgError, "Lookahead must not be negative");
	}

	long nside = RARRAY_LEN(sides);
	if (link ? nside < 1 : nside != nch) {
		rb_raise(rb_eArgError, "Expected %s sidechain signals (got %ld)", link ? "at least one" : "one per channel", nside);
	}
	long ndet = link ? 1 : nch;

	const double *seg = dyn_dfloat_read(curve, 5, "Curve");
	long nseg = (long)RNARRAY_SIZE(curve) / 5;

	double *st = dyn_dfloat_ptr(state, DYN_STATE(ndet), "State");
	double *dl = NULL;
	if (la > 0) {
		dl = dyn_dfloat_ptr(delay, nch * la, "Delay");
	}

	VALUE *in_v = ALLOCA_N(VALUE, nch);
	VALUE *side_v = ALLOCA_N(VALUE, nside);
	VALUE time_v[DT_COUNT];
	struct mb_signal *in = ALLOCA_N(struct mb_signal, nch);
	struct mb_signal *side = ALLOCA_N(struct mb_signal, nside);
	struct mb_signal tim[DT_COUNT];
	float **out = ALLOCA_N(float *, nch);

	for (long c = 0; c < nch; c++) {
		in_v[c] = rb_ary_entry(ins, c);
		mb_signal_input(&in_v[c], n, "Input", &in[c]);
		out[c] = mb_sfloat_ptr(rb_ary_entry(outs, c));
	}
	for (long c = 0; c < nside; c++) {
		side_v[c] = rb_ary_entry(sides, c);
		mb_signal_input(&side_v[c], n, "Sidechain", &side[c]);
	}
	for (long t = 0; t < DT_COUNT; t++) {
		time_v[t] = rb_ary_entry(times, t);
		mb_signal_input(&time_v[t], n, "Time", &tim[t]);
	}

	mb_dyn_compand(out, nch, in, side, nside, tim, par, seg, nseg, st, dl, n);

	for (long c = 0; c < nch; c++) {
		RB_GC_GUARD(in_v[c]);
	}
	for (long c = 0; c < nside; c++) {
		RB_GC_GUARD(side_v[c]);
	}
	for (long t = 0; t < DT_COUNT; t++) {
		RB_GC_GUARD(time_v[t]);
	}
	RB_GC_GUARD(outs);
	RB_GC_GUARD(ins);
	RB_GC_GUARD(sides);
	RB_GC_GUARD(times);
	RB_GC_GUARD(curve);
	RB_GC_GUARD(params);
	RB_GC_GUARD(state);
	RB_GC_GUARD(delay);

	return outs;
}

// Limiter settings (see ruby_limit).
enum lim_param {
	LP_CEILING, // linear
	LP_RELEASE, // one-pole coefficient
	LP_LOOKAHEAD, // whole samples
	LP_TRUE_PEAK, // 1: Annex 2 inter-sample peaks too
	LP_LINK,
	LP_TURNS, // counts Limiter#turn: the block after one ramps from the ceiling before it
	LP_COUNT
};

// The true-peak interpolator's taps per phase and phases, and the delay
// of its detector (the sample between the newest windows' intervals).
#define LIM_TAPS 12
#define LIM_PHASES 4
#define LIM_TP_DELAY 6

/*
 * call-seq:
 *   MB::Sound::FastDynamics.limit(outs, ins, params, state, rings, phases) -> outs
 *
 * Lookahead brickwall limiter.  +outs+/+ins+ as for compand.  +params+ is
 * a DFloat of LP_COUNT settings.  With W = lookahead + 1 and D detectors
 * (1 linked, else one per channel), +state+ is a DFloat of D smoothed
 * gains, then one previous true-peak value per channel, then the sample
 * counter, the ceiling the last sample had (NaN before the first), and the
 * LP_TURNS it was at; +rings+ a DFloat of D * W required gains, D * W smoothed gains,
 * channels * lookahead delayed samples, and channels * 12 input history
 * samples (true peak).  +phases+ is the [4, 12] DFloat interpolator (BS.1770
 * Annex 2; Loudness::TruePeak::MATRICES[:annex2]).
 *
 * Per sample n: the detector level e is |x| (with true peak, the sample
 * 6 back and the interpolated peaks on both sides of it); the required
 * gain min(1, ceiling / e); its minimum over the last W samples; that
 * through an instant-attack release one-pole (s); the mean of the last W
 * values of s; and the output the audio W - 1 samples back (plus 6 with
 * true peak) times that mean, clamped to the ceiling.  Every averaged s is
 * at most the required gain of the sample going out, so the output stays
 * at or under the ceiling.
 */
static VALUE ruby_limit(VALUE self, VALUE outs, VALUE ins, VALUE params, VALUE state, VALUE rings, VALUE phases)
{
	long n = dyn_check_outputs(outs);
	long nch = RARRAY_LEN(outs);
	Check_Type(ins, T_ARRAY);
	if (RARRAY_LEN(ins) != nch) {
		rb_raise(rb_eArgError, "Expected %ld inputs (got %ld)", nch, RARRAY_LEN(ins));
	}

	const double *par = dyn_dfloat_read(params, LP_COUNT, "Params");
	double ceiling = par[LP_CEILING];
	double rc = par[LP_RELEASE];
	long la = (long)par[LP_LOOKAHEAD];
	int tp = par[LP_TRUE_PEAK] != 0;
	int link = par[LP_LINK] != 0;
	if (la < 0) {
		rb_raise(rb_eArgError, "Lookahead must not be negative");
	}
	if (!(ceiling > 0)) {
		rb_raise(rb_eArgError, "Ceiling must be positive");
	}
	long w = la + 1;
	long ndet = link ? 1 : nch;

	double *st = dyn_dfloat_ptr(state, ndet + nch + 3, "State");
	double *ring = dyn_dfloat_ptr(rings, 2 * ndet * w + nch * la + nch * LIM_TAPS, "Rings");
	const double *h = dyn_dfloat_read(phases, LIM_PHASES * LIM_TAPS, "Phases");
	if (RNARRAY_SIZE(phases) != LIM_PHASES * LIM_TAPS) {
		rb_raise(rb_eArgError, "Phases must be 4 x 12");
	}

	double *greq = ring;
	double *sm = greq + ndet * w;
	double *dl = sm + ndet * w;
	double *hist = dl + nch * la;
	double *prev_tp = st + ndet;
	double counter = st[ndet + nch];
	double *played = st + ndet + nch + 1; // (the ceiling, the turns)
	double ramp = 0;
	if (n > 0 && played[1] != par[LP_TURNS]) {
		played[1] = par[LP_TURNS];
		ramp = played[0] == played[0] ? played[0] - ceiling : 0;
	}

	VALUE *in_v = ALLOCA_N(VALUE, nch);
	struct mb_signal *in = ALLOCA_N(struct mb_signal, nch);
	float **out = ALLOCA_N(float *, nch);
	double *lv = ALLOCA_N(double, nch);
	double *a = ALLOCA_N(double, nch);
	double *gain = ALLOCA_N(double, ndet);
	for (long c = 0; c < nch; c++) {
		in_v[c] = rb_ary_entry(ins, c);
		mb_signal_input(&in_v[c], n, "Input", &in[c]);
		out[c] = mb_sfloat_ptr(rb_ary_entry(outs, c));
	}

	for (long i = 0; i < n; i++) {
		if (ramp != 0) {
			ceiling = par[LP_CEILING] + ramp * ((double)(n - 1 - i) / (double)n);
		}
		long wpos = (long)fmod(counter, (double)w);
		long dpos = la > 0 ? (long)fmod(counter, (double)la) : 0;

		for (long c = 0; c < nch; c++) {
			double x = mb_signal_at(&in[c], i);
			if (tp) {
				double *hc = hist + c * LIM_TAPS;
				memmove(hc, hc + 1, sizeof(double) * (LIM_TAPS - 1));
				hc[LIM_TAPS - 1] = x;
				// hc[LIM_TAPS - 1 - k] is the sample k back
				double peak = 0.0;
				for (long p = 0; p < LIM_PHASES; p++) {
					const double *hp = h + p * LIM_TAPS;
					double y = 0.0;
					for (long k = 0; k < LIM_TAPS; k++) {
						y += hc[LIM_TAPS - 1 - k] * hp[k];
					}
					y = fabs(y);
					if (y > peak) {
						peak = y;
					}
				}
				a[c] = hc[LIM_TAPS - 1 - LIM_TP_DELAY];
				double e = fabs(a[c]);
				if (peak > e) {
					e = peak;
				}
				if (prev_tp[c] > e) {
					e = prev_tp[c];
				}
				prev_tp[c] = peak;
				lv[c] = e;
			} else {
				a[c] = x;
				lv[c] = fabs(x);
			}
		}

		for (long d = 0; d < ndet; d++) {
			double e = lv[d];
			if (link) {
				for (long c = 1; c < nch; c++) {
					if (lv[c] > e) {
						e = lv[c];
					}
				}
			}
			double g = e > ceiling ? ceiling / e : 1.0;

			double *gr = greq + d * w;
			gr[wpos] = g;
			double hmin = gr[0];
			for (long k = 1; k < w; k++) {
				if (gr[k] < hmin) {
					hmin = gr[k];
				}
			}

			double s = st[d];
			s = hmin < s ? hmin : hmin + (s - hmin) * rc;
			if (fabs(s - hmin) < DYN_SNAP) {
				s = hmin;
			}
			st[d] = s;

			double *sr = sm + d * w;
			sr[wpos] = s;
			double sum = 0.0;
			for (long k = 0; k < w; k++) {
				sum += sr[k];
			}
			gain[d] = sum / (double)w;
		}

		for (long c = 0; c < nch; c++) {
			double x = a[c];
			if (la > 0) {
				double *slot = dl + c * la + dpos;
				double y = *slot;
				*slot = x;
				x = y;
			}
			double y = x * gain[link ? 0 : c];
			if (y > ceiling) {
				y = ceiling;
			} else if (y < -ceiling) {
				y = -ceiling;
			}
			out[c][i] = (float)y;
		}

		counter += 1.0;
	}

	st[ndet + nch] = counter;
	if (n > 0) {
		played[0] = par[LP_CEILING];
	}

	for (long c = 0; c < nch; c++) {
		RB_GC_GUARD(in_v[c]);
	}
	RB_GC_GUARD(outs);
	RB_GC_GUARD(ins);
	RB_GC_GUARD(params);
	RB_GC_GUARD(state);
	RB_GC_GUARD(rings);
	RB_GC_GUARD(phases);

	return outs;
}

// Transient shaper settings (see ruby_transient and
// Dynamics::TransientShaper#kernel_params).
enum tsh_param {
	TSH_PEAK, // the peak envelope's release coefficient
	TSH_FAST, // the fast followers' attack coefficient
	TSH_ATTACK, // the slow-attack follower's attack coefficient
	TSH_RELEASE, // the fast followers' release coefficient
	TSH_SUSTAIN, // the slow-release follower's release coefficient
	TSH_LINK, // 1: one detector for every channel
	TSH_DB_SCALE, // ln(10) / 20, so the gain is exp(dB * TSH_DB_SCALE)
	TSH_COUNT
};

// Detector states per detector: peak, fast, slow attack, slow release.
#define TSH_STATE 4

// Envelopes below this count as silence (no attack or sustain).
#define TSH_FLOOR 1e-10

/*
 * call-seq:
 *   MB::Sound::FastDynamics.transient(outs, ins, params, amounts, state) -> outs
 *
 * A transient shaper (Dynamics::TransientShaper): each sample, a peak
 * envelope p of the detector (|x|, or the loudest channel's with
 * params[TSH_LINK]) feeds three one-pole followers: f (fast attack, fast
 * release), sa (slow attack, fast release), and sr (fast attack, slow
 * release).  The attack share a = 1 - sa / f (while f > sa) is near 1 at a
 * sharp onset and 0 on steady sound; the sustain share s = 1 - f / sr
 * (while sr > f) grows as the sound decays.  The gain is
 * exp((attack_db * a + sustain_db * s) * params[TSH_DB_SCALE]).
 *
 * +outs+ is an Array of contiguous Numo::SFloats (one per channel, the
 * sample count long); +ins+ an Array of the same number of signals.
 * +params+ is a DFloat of TSH_COUNT settings, +amounts+ an Array of two
 * signals (attack and sustain amounts in dB), +state+ a DFloat of
 * TSH_STATE values per detector.  The exact Ruby mirror is
 * Dynamics::TransientShaper.process_ruby.
 */
static VALUE ruby_transient(VALUE self, VALUE outs, VALUE ins, VALUE params, VALUE amounts, VALUE state)
{
	long n = dyn_check_outputs(outs);
	long nch = RARRAY_LEN(outs);
	Check_Type(ins, T_ARRAY);
	if (RARRAY_LEN(ins) != nch) {
		rb_raise(rb_eArgError, "Expected %ld inputs (got %ld)", nch, RARRAY_LEN(ins));
	}
	Check_Type(amounts, T_ARRAY);
	if (RARRAY_LEN(amounts) != 2) {
		rb_raise(rb_eArgError, "Expected two amounts (attack and sustain dB)");
	}

	const double *par = dyn_dfloat_read(params, TSH_COUNT, "Params");
	double c_peak = par[TSH_PEAK];
	double c_fast = par[TSH_FAST];
	double c_att = par[TSH_ATTACK];
	double c_rel = par[TSH_RELEASE];
	double c_sus = par[TSH_SUSTAIN];
	int link = par[TSH_LINK] != 0;
	double db_scale = par[TSH_DB_SCALE];
	long ndet = link ? 1 : nch;
	double *st = dyn_dfloat_ptr(state, ndet * TSH_STATE, "State");
	mb_finite_state(st, (size_t)(ndet * TSH_STATE));

	VALUE *in_v = ALLOCA_N(VALUE, nch);
	struct mb_signal *in = ALLOCA_N(struct mb_signal, nch);
	float **out = ALLOCA_N(float *, nch);
	double *x = ALLOCA_N(double, nch);
	double *gain = ALLOCA_N(double, ndet);
	for (long c = 0; c < nch; c++) {
		in_v[c] = rb_ary_entry(ins, c);
		mb_signal_input(&in_v[c], n, "Input", &in[c]);
		out[c] = mb_sfloat_ptr(rb_ary_entry(outs, c));
	}
	VALUE amount_v[2] = { rb_ary_entry(amounts, 0), rb_ary_entry(amounts, 1) };
	struct mb_signal amount[2];
	mb_signal_input(&amount_v[0], n, "Attack amount", &amount[0]);
	mb_signal_input(&amount_v[1], n, "Sustain amount", &amount[1]);

	for (long i = 0; i < n; i++) {
		for (long c = 0; c < nch; c++) {
			x[c] = mb_signal_at(&in[c], i);
		}
		double ad = mb_signal_at(&amount[0], i);
		double sd = mb_signal_at(&amount[1], i);

		for (long d = 0; d < ndet; d++) {
			double l = fabs(x[d]);
			if (link) {
				for (long c = 1; c < nch; c++) {
					double v = fabs(x[c]);
					if (v > l) {
						l = v;
					}
				}
			}

			double *ds = st + d * TSH_STATE;
			double p = ds[0];
			p = l > p ? l : l + (p - l) * c_peak;
			double f = ds[1];
			f = p + (f - p) * (p > f ? c_fast : c_rel);
			double sa = ds[2];
			sa = p + (sa - p) * (p > sa ? c_att : c_rel);
			double sr = ds[3];
			sr = p + (sr - p) * (p > sr ? c_fast : c_sus);
			if (p < DYN_FLUSH) {
				p = 0.0;
			}
			if (f < DYN_FLUSH) {
				f = 0.0;
			}
			if (sa < DYN_FLUSH) {
				sa = 0.0;
			}
			if (sr < DYN_FLUSH) {
				sr = 0.0;
			}
			ds[0] = p;
			ds[1] = f;
			ds[2] = sa;
			ds[3] = sr;

			double a = f > sa && f > TSH_FLOOR ? 1.0 - sa / f : 0.0;
			double s = sr > f && sr > TSH_FLOOR ? 1.0 - f / sr : 0.0;
			gain[d] = exp((ad * a + sd * s) * db_scale);
		}

		for (long c = 0; c < nch; c++) {
			out[c][i] = (float)(x[c] * gain[link ? 0 : c]);
		}
	}

	for (long c = 0; c < nch; c++) {
		RB_GC_GUARD(in_v[c]);
	}
	RB_GC_GUARD(amount_v[0]);
	RB_GC_GUARD(amount_v[1]);
	RB_GC_GUARD(outs);
	RB_GC_GUARD(ins);
	RB_GC_GUARD(params);
	RB_GC_GUARD(amounts);
	RB_GC_GUARD(state);

	return outs;
}

// Envelope follower settings (see ruby_follower and
// Dynamics::EnvelopeFollower#kernel_params).
enum ef_param {
	EF_DETECTOR, // enum ef_detector
	EF_LINK, // 1: one level for every channel (one output)
	EF_DB, // 1: the output in dB
	EF_COUNT
};

enum ef_detector {
	EF_PEAK,
	EF_RMS,
	EF_HILBERT,
};

// Envelope follower time signals (samples).
enum ef_time {
	ET_ATTACK,
	ET_RELEASE,
	ET_RMS,
	ET_COUNT
};

// States per detector: the held peak, the level, the mean square.
#define EF_STATE 3

/*
 * call-seq:
 *   MB::Sound::FastDynamics.follower(outs, ins, params, times, coeffs, state) -> outs
 *
 * An envelope follower (Dynamics::EnvelopeFollower,
 * Dynamics::SimpleEnvelopeFollower): each sample, the detector reads |x|, the
 * root of a one-pole mean square, or the magnitude of the analytic signal
 * (mb_hilbert_step); the largest of the channels' with params[EF_LINK].  A
 * held peak p rises to it at once and falls by the release's one-pole
 * factor; the level y rises to p over the attack and falls with it.  The
 * output is y, or 20 log10(y) with a floor of DYN_FLOOR_DB.
 *
 * +outs+ is an Array of contiguous Numo::SFloats (one linked, else one per
 * channel; each may be its channel's input, in place).  +ins+ is an Array of
 * signals, +params+ a DFloat of EF_COUNT settings, +times+ an Array of
 * ET_COUNT signals in samples (0: instant).  +coeffs+ is the network's
 * coefficients (Filter::HilbertIIR#allpass_coefficients).  +state+ is a
 * DFloat of EF_STATE values per detector, then the network's 2 *
 * coeffs.length per channel, then the samples since the last flush grid
 * point and the detector the state is from: another detector goes on from
 * the level, not from what its own state held when it last ran.  The exact
 * Ruby mirror is
 * Dynamics::EnvelopeFollower.process_ruby.
 */
static VALUE ruby_follower(VALUE self, VALUE outs, VALUE ins, VALUE params, VALUE times, VALUE coeffs, VALUE state)
{
	long n = dyn_check_outputs(outs);
	Check_Type(ins, T_ARRAY);
	long nch = RARRAY_LEN(ins);
	const double *par = dyn_dfloat_read(params, EF_COUNT, "Params");
	int detector = (int)par[EF_DETECTOR];
	int link = par[EF_LINK] != 0;
	int db = par[EF_DB] != 0;
	long ndet = link ? 1 : nch;
	if (nch < 1) {
		rb_raise(rb_eArgError, "At least one input is required");
	}
	if (RARRAY_LEN(outs) != ndet) {
		rb_raise(rb_eArgError, "Expected %ld outputs (got %ld)", ndet, RARRAY_LEN(outs));
	}
	Check_Type(times, T_ARRAY);
	if (RARRAY_LEN(times) != ET_COUNT) {
		rb_raise(rb_eArgError, "Expected %d times", ET_COUNT);
	}

	const double *co = dyn_dfloat_read(coeffs, 2, "Coefficients");
	long ncoef = (long)RNARRAY_SIZE(coeffs);
	if (ncoef % 2 != 0 || ncoef > 2 * MB_FREQ_SHIFT_MAX_SECTIONS) {
		rb_raise(rb_eArgError, "The coefficients must be two chains of 1 to %d values", MB_FREQ_SHIFT_MAX_SECTIONS);
	}
	long sections = ncoef / 2;
	long nstate = ndet * EF_STATE + nch * 4 * sections;
	double *st = dyn_dfloat_ptr(state, nstate + 2, "State");
	mb_finite_state(st, (size_t)(nstate + 2));
	double *net = st + ndet * EF_STATE;
	if (st[nstate + 1] != detector) {
		st[nstate + 1] = detector;
		for (long d = 0; d < ndet; d++) {
			double *ds = st + d * EF_STATE;
			ds[2] = ds[1] * ds[1];
		}
		for (long j = 0; j < nch * 4 * sections; j++) {
			net[j] = 0.0;
		}
	}
	long fk = st[nstate] >= 0 && st[nstate] < MB_FLUSH_GRID ? (long)st[nstate] : 0;

	VALUE *in_v = ALLOCA_N(VALUE, nch);
	struct mb_signal *in = ALLOCA_N(struct mb_signal, nch);
	float **out = ALLOCA_N(float *, ndet);
	double *lv = ALLOCA_N(double, nch);
	for (long c = 0; c < nch; c++) {
		in_v[c] = rb_ary_entry(ins, c);
		mb_signal_input(&in_v[c], n, "Input", &in[c]);
	}
	for (long d = 0; d < ndet; d++) {
		out[d] = mb_sfloat_ptr(rb_ary_entry(outs, d));
	}
	VALUE time_v[ET_COUNT];
	struct mb_signal tim[ET_COUNT];
	for (long t = 0; t < ET_COUNT; t++) {
		time_v[t] = rb_ary_entry(times, t);
		mb_signal_input(&time_v[t], n, "Time", &tim[t]);
	}

	// (NAN never compares equal, so the first sample computes them)
	double last_t[ET_COUNT] = { NAN, NAN, NAN };
	double coef[ET_COUNT] = { 0, 0, 0 };

	for (long i = 0; i < n; i++) {
		for (long t = 0; t < ET_COUNT; t++) {
			double v = mb_signal_at(&tim[t], i);
			if (v != last_t[t]) {
				last_t[t] = v;
				coef[t] = mb_dyn_coef(v);
			}
		}

		for (long c = 0; c < nch; c++) {
			double x = mb_signal_at(&in[c], i);
			if (detector == EF_HILBERT) {
				double re, im;
				mb_hilbert_step(co, co + sections, net + c * 4 * sections, sections, x, &re, &im);
				lv[c] = sqrt(re * re + im * im);
			} else {
				lv[c] = detector == EF_RMS ? x * x : fabs(x);
			}
		}

		for (long d = 0; d < ndet; d++) {
			double l = 0.0;
			long last = link ? nch : d + 1;
			for (long c = link ? 0 : d; c < last; c++) {
				// (a value that isn't finite reads as silence)
				if (lv[c] > l && isfinite(lv[c])) {
					l = lv[c];
				}
			}

			double *ds = st + d * EF_STATE;
			if (detector == EF_RMS) {
				double ms = ds[2] * coef[ET_RMS] + (1.0 - coef[ET_RMS]) * l;
				if (ms < DYN_FLUSH) {
					ms = 0.0;
				}
				ds[2] = ms;
				l = sqrt(ms);
			}

			double p = ds[0] * coef[ET_RELEASE];
			if (l > p) {
				p = l;
			}
			double y = ds[1];
			y = p > y ? p + (y - p) * coef[ET_ATTACK] : p;
			if (p < DYN_FLUSH) {
				p = 0.0;
			}
			if (y < DYN_FLUSH) {
				y = 0.0;
			}
			ds[0] = p;
			ds[1] = y;

			if (db) {
				out[d][i] = (float)(y > DYN_FLOOR_LIN ? 20.0 * log10(y) : DYN_FLOOR_DB);
			} else {
				out[d][i] = (float)y;
			}
		}

		if (++fk >= MB_FLUSH_GRID) {
			fk = 0;
			for (long j = 0; j < nch * 4 * sections; j++) {
				mb_flush_value(&net[j]);
			}
		}
	}

	st[nstate] = (double)fk;

	for (long c = 0; c < nch; c++) {
		RB_GC_GUARD(in_v[c]);
	}
	for (long t = 0; t < ET_COUNT; t++) {
		RB_GC_GUARD(time_v[t]);
	}
	RB_GC_GUARD(outs);
	RB_GC_GUARD(ins);
	RB_GC_GUARD(params);
	RB_GC_GUARD(times);
	RB_GC_GUARD(coeffs);
	RB_GC_GUARD(state);

	return outs;
}

// Crossover program rows (see ruby_crossover).
#define XO_ROW 9
enum xo_kind {
	XO_SPLIT, // dst1 = lowpass, dst2 = highpass * sign
	XO_LOW, // dst1 = lowpass
	XO_HIGH, // dst1 = highpass * sign
	XO_ALLPASS, // dst1 = x - 2k bandpass (second-order allpass)
	XO_LOW_MINUS_HIGH, // dst1 = lowpass - highpass (first-order allpass at Q 0.5)
};

/*
 * call-seq:
 *   MB::Sound::FastDynamics.crossover(outs, input, program, bands, state, registers, from) -> outs
 *
 * Runs a band-splitting program of TPT state-variable filters (Simper's
 * linear trapezoidal SVF) one sample at a time.  +program+ is a DFloat of
 * rows [src, dst1, dst2, kind, a1, a2, a3, k, sign] (register numbers,
 * enum xo_kind, and the SVF's coefficients); register 0 holds the input.
 * +bands+ is an Array of register numbers, one per output in +outs+.
 * +state+ is a DFloat of two integrator states per row.  +registers+ is the
 * register count.  +from+ is nil, or the program before a turn (the same
 * rows at other frequencies): each filter's frequency then glides from there
 * to +program+'s over the block, evenly in octaves, so a turn has no step.
 */
static VALUE ruby_crossover(VALUE self, VALUE outs, VALUE input, VALUE program, VALUE bands, VALUE state, VALUE registers, VALUE from)
{
	long n = dyn_check_outputs(outs);
	long nb = RARRAY_LEN(outs);
	Check_Type(bands, T_ARRAY);
	if (RARRAY_LEN(bands) != nb) {
		rb_raise(rb_eArgError, "Expected one band register per output");
	}
	long nreg = NUM2LONG(registers);
	if (nreg < 1 || nreg > 256) {
		rb_raise(rb_eArgError, "Register count must be 1..256");
	}
	const double *prog = dyn_dfloat_read(program, 0, "Program");
	long nrow = (long)RNARRAY_SIZE(program) / XO_ROW;
	double *st = dyn_dfloat_ptr(state, nrow * 2, "State");
	mb_finite_state(st, 2 * (size_t)nrow);

	// Turned: each row's g (tan(pi f / rate) = a2 / a1) and its ratio from
	// one sample to the next, up to +program+'s at the last
	double *g = NULL, *step = NULL;
	if (!NIL_P(from) && n > 0) {
		const double *old = dyn_dfloat_read(from, nrow * XO_ROW, "The program before");
		g = ALLOCA_N(double, nrow);
		step = ALLOCA_N(double, nrow);
		for (long r = 0; r < nrow; r++) {
			const double *a = old + r * XO_ROW, *b = prog + r * XO_ROW;
			g[r] = a[5] / a[4];
			step[r] = pow((b[5] / b[4]) / g[r], 1.0 / (double)n);
		}
	}

	long band_reg[256];
	if (nb > 256) {
		rb_raise(rb_eArgError, "Too many bands");
	}
	for (long b = 0; b < nb; b++) {
		band_reg[b] = NUM2LONG(rb_ary_entry(bands, b));
		if (band_reg[b] < 0 || band_reg[b] >= nreg) {
			rb_raise(rb_eArgError, "Band register out of range");
		}
	}
	for (long r = 0; r < nrow; r++) {
		const double *row = prog + r * XO_ROW;
		for (int j = 0; j < 3; j++) {
			if (row[j] < 0 || row[j] >= nreg) {
				rb_raise(rb_eArgError, "Program register out of range");
			}
		}
		if (row[3] < XO_SPLIT || row[3] > XO_LOW_MINUS_HIGH) {
			rb_raise(rb_eArgError, "Unknown crossover op kind");
		}
	}

	struct mb_signal x;
	mb_signal_input(&input, n, "Input", &x);
	float **out = ALLOCA_N(float *, nb);
	for (long b = 0; b < nb; b++) {
		out[b] = mb_sfloat_ptr(rb_ary_entry(outs, b));
	}

	double reg[256];
	memset(reg, 0, sizeof(reg));

	for (long i = 0; i < n; i++) {
		reg[0] = mb_signal_at(&x, i);
		for (long r = 0; r < nrow; r++) {
			const double *row = prog + r * XO_ROW;
			double *s = st + r * 2;
			double a1 = row[4], a2 = row[5], a3 = row[6], k = row[7], sign = row[8];
			if (g) {
				g[r] *= step[r];
				a1 = 1.0 / (1.0 + g[r] * (g[r] + k));
				a2 = g[r] * a1;
				a3 = g[r] * a2;
			}
			double v0 = reg[(long)row[0]];
			double v3 = v0 - s[1];
			double v1 = a1 * s[0] + a2 * v3;
			double v2 = s[1] + a2 * s[0] + a3 * v3;
			s[0] = 2.0 * v1 - s[0];
			s[1] = 2.0 * v2 - s[1];
			if (fabs(s[0]) < DYN_FLUSH) {
				s[0] = 0.0;
			}
			if (fabs(s[1]) < DYN_FLUSH) {
				s[1] = 0.0;
			}
			double lp = v2;
			double hp = v0 - k * v1 - v2;
			switch ((int)row[3]) {
			case XO_SPLIT:
				reg[(long)row[1]] = lp;
				reg[(long)row[2]] = hp * sign;
				break;
			case XO_LOW:
				reg[(long)row[1]] = lp;
				break;
			case XO_HIGH:
				reg[(long)row[1]] = hp * sign;
				break;
			case XO_ALLPASS:
				reg[(long)row[1]] = v0 - 2.0 * k * v1;
				break;
			default:
				reg[(long)row[1]] = lp - hp;
				break;
			}
		}
		for (long b = 0; b < nb; b++) {
			out[b][i] = (float)reg[band_reg[b]];
		}
	}

	RB_GC_GUARD(input);
	RB_GC_GUARD(outs);
	RB_GC_GUARD(program);
	RB_GC_GUARD(bands);
	RB_GC_GUARD(state);
	RB_GC_GUARD(from);

	return outs;
}

void Init_fast_dynamics(void)
{
	VALUE mb = rb_define_module("MB");
	VALUE sound = rb_define_module_under(mb, "Sound");
	VALUE fast_dynamics = rb_define_module_under(sound, "FastDynamics");

	rb_define_module_function(fast_dynamics, "compand", ruby_compand, 8);
	rb_define_module_function(fast_dynamics, "limit", ruby_limit, 6);
	rb_define_module_function(fast_dynamics, "crossover", ruby_crossover, 7);
	rb_define_module_function(fast_dynamics, "transient", ruby_transient, 5);
	rb_define_module_function(fast_dynamics, "follower", ruby_follower, 6);
}
