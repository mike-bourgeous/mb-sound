/*
 * MB::Sound::FastFilter: analog-style filter kernels (the four-pole, the
 * diode ladder (ruby_diode_ladder below), the state-variable filter,
 * ruby_svf below, the filter bank (GraphNode::FilterBank and Formant),
 * ruby_filter_bank (mb_filter_bank.h), and a phaser's allpass chain,
 * ruby_phaser, with a self-oscillating loop in ruby_phaser_osc), and a
 * single-sideband frequency shifter, ruby_freq_shift.
 *
 * four_pole: a 4-pole resonant lowpass in the style of the CEM3379 (and
 * CEM3320): four one-pole OTA-C stages in a cascade with resonance feedback
 * from the last stage to the input, simulated with the topology-preserving
 * transform (trapezoidal integrators) and the feedback loop solved in closed
 * form (zero-delay feedback), after Zavalishin, "The Art of VA Filter
 * Design".
 *
 * Passband compensation: part of the input is added to the resonance path,
 * u = x (1 + c k) - k y4 = x - k (y4 - c x), so the DC gain is
 * (1 + c k) / (1 + k); c = 0.375 loses 6 dB of bass at k = 4 instead of
 * 12 dB (the CEM3379 datasheet's "constant amplitude" behavior).
 *
 * Resonance curve: the resonance r (0..1) gives the loop gain k = f(r) ×
 * k_max, with f(r) = r (linear) or the dB curve (fp_resonance_curve), which
 * makes the gain at the cutoff frequency (relative to DC) rise linearly in
 * dB from -12 dB at r = 0 to +33.8 dB at r = 1 (k = 3.9).
 *
 * Self-oscillation curves (curve 2: linear below the onset, 3: dB below the
 * onset; fp_self_osc_gain): the bottom FP_SELF_OSC_ONSET (0.9) of the knob
 * is the linear or dB curve, compressed and reaching the oscillation edge
 * k = 4 at the onset, and above it k rises as 4 + (k_max - 4) x^2 (x = 0..1
 * over the rest of the knob), so the oscillation's amplitude (about
 * proportional to sqrt(k - 4) near the edge) grows roughly linearly with
 * the knob instead of jumping in.
 *
 * Drive modes (all off with drive 0; tanh_d(z) = tanh(d z) / d):
 * - input: tanh_d on the solved input u of the cascade (one step after the
 *   linear loop solution).
 * - stages: every OTA stage saturates its drive current, dy/dt = wc
 *   tanh_d(x - y).  Zavalishin's "cheap" one-step method: the linear loop
 *   solution predicts each stage's input difference e, the stage's gain g
 *   becomes g tanh_d(e) / e (the secant), and the loop is solved again in
 *   closed form with those per-stage gains.
 * - feedback: a clipper (soft tanh_d, or hard: a clamp with a short
 *   quadratic knee) on the resonance feedback signal y4 - c x only (the
 *   Korg MS-20's diode clipper idea), with the same secant step: the loop
 *   gain becomes k clip_d(r) / r at the linear prediction r.
 *
 * tan, tanh, and 2^x are approximations using only +, -, *, /, floor, and
 * ldexp, so that every platform (glibc, macOS libm) and the Ruby mirror,
 * MB::Sound::Filter::FourPole.process_ruby, give identical samples; the
 * extension is built with -ffp-contract=off so no multiply-adds are fused.
 * Keep the operations here and in the mirror identical.
 */

#include <stdlib.h>
#include <math.h>

#include <ruby.h>
#include "numo/narray.h"

#include "mb_ext_helpers.h"
#include "mb_svf.h"
#include "mb_four_pole.h"
#include "mb_filter_bank.h"
#include "mb_freq_shift.h"

/*
 * Filters +buffer+ (SFloat, modified in place if marked inplace):
 *   four_pole(buffer, cutoff, resonance, state, sample_rate, k_max,
 *             compensation, drive, mix, curve = 0, drive_mode = 0, clip = 0,
 *             tuning = 0, drive_falls = 0)
 *
 * +cutoff+ (Hz) and +resonance+ (0..1, through the curve and times +k_max+
 * for the loop gain k) are Numerics or NArrays of the buffer's length (read
 * as float32).  +state+ is a 4-element Array of the integrator states,
 * updated.  +drive+ 0 is linear; an NArray of the buffer's length is a live
 * drive read per sample (negative values read as 0).  +mix+ is 5 output gains for the cascade
 * input and the four stage outputs (lowpass 4: [0, 0, 0, 0, 1]).  +curve+ is
 * 0 (linear), 1 (dB), 2 (self-oscillation over linear), or 3
 * (self-oscillation over dB; +k_max+ is then the loop gain at r = 1);
 * +drive_mode+ 0 (input), 1 (stages), 2
 * (feedback), 3 (output), or 4 (bias; the state's sixth element, after the
 * flush grid count, is its DC blocker's); +clip+ 0 (soft) or 1 (hard), for the feedback mode.
 * +tuning+ 0 is the hardware tuning (the cutoff is the frequency the
 * filter would oscillate at), 1..6 the musical tuning for the output taps lp4,
 * lp2, bp2, bp4, hp2, hp4 (fp_tuning_scale in mb_four_pole.h).
 * +drive_falls+ 0 scales the :input and :stages drive's output by
 * fp_drive_makeup (about the same level at every drive); 1 lets the level
 * fall as 1 / drive (before 2026-12-20; the SQ-80 voice).
 */
static VALUE ruby_four_pole(int argc, VALUE *argv, VALUE self)
{
	if (argc < 9 || argc > 14) {
		rb_raise(rb_eArgError, "wrong number of arguments (given %d, expected 9..14)", argc);
	}
	VALUE buffer = argv[0], cutoff = argv[1], resonance = argv[2], state = argv[3];
	double rate = NUM2DBL(argv[4]);
	if (!(rate > 0) || !isfinite(rate)) {
		rb_raise(rb_eArgError, "Sample rate must be positive and finite");
	}
	double k_max = NUM2DBL(argv[5]);
	double comp = NUM2DBL(argv[6]);
	VALUE drive_v = argv[7];
	_Bool live_drive = RTEST(rb_obj_is_kind_of(drive_v, numo_cNArray));
	double drive = live_drive ? 0.0 : NUM2DBL(drive_v);
	VALUE mix_v = argv[8];
	if (!isfinite(k_max) || !isfinite(comp) || !(drive >= 0) || !isfinite(drive)) {
		rb_raise(rb_eArgError, "Filter parameters must be finite (and drive not negative)");
	}
	int curve = argc > 9 ? NUM2INT(argv[9]) : 0;
	int drive_mode = argc > 10 ? NUM2INT(argv[10]) : FP_DRIVE_INPUT;
	int clip = argc > 11 ? NUM2INT(argv[11]) : FP_CLIP_SOFT;
	int tuning = argc > 12 ? NUM2INT(argv[12]) : 0;
	int drive_falls = argc > 13 ? NUM2INT(argv[13]) : 0;
	if (drive_falls != 0 && drive_falls != 1) {
		rb_raise(rb_eArgError, "Drive falls must be 0 (makeup) or 1 (falling level)");
	}
	if (!fp_tuning_valid(tuning, 0)) {
		rb_raise(rb_eArgError, "Four-pole tuning must be 0 (hardware) or 1..6 (musical, by output tap)");
	}
	if (curve < FP_CURVE_LINEAR || curve > FP_CURVE_SELF_OSC_DB) {
		rb_raise(rb_eArgError, "Resonance curve must be 0 (linear), 1 (dB), 2 (self-oscillating linear), or 3 (self-oscillating dB)");
	}
	if (drive_mode < FP_DRIVE_INPUT || drive_mode > FP_DRIVE_BIAS) {
		rb_raise(rb_eArgError, "Drive mode must be 0 (input), 1 (stages), 2 (feedback), 3 (output), or 4 (bias)");
	}
	if (clip < FP_CLIP_SOFT || clip > FP_CLIP_HARD) {
		rb_raise(rb_eArgError, "Clip must be 0 (soft) or 1 (hard)");
	}

	Check_Type(state, T_ARRAY);
	if (RARRAY_LEN(state) < 4 || RARRAY_LEN(state) > 6) {
		rb_raise(rb_eArgError, "Four-pole state must have four elements (five with the flush grid count, six with the :bias DC blocker's)");
	}
	Check_Type(mix_v, T_ARRAY);
	if (RARRAY_LEN(mix_v) != 5) {
		rb_raise(rb_eArgError, "Four-pole mix must have five elements");
	}
	double m0 = NUM2DBL(rb_ary_entry(mix_v, 0));
	double m1 = NUM2DBL(rb_ary_entry(mix_v, 1));
	double m2 = NUM2DBL(rb_ary_entry(mix_v, 2));
	double m3 = NUM2DBL(rb_ary_entry(mix_v, 3));
	double m4 = NUM2DBL(rb_ary_entry(mix_v, 4));

	double s0 = mb_finite_entry(state, 0);
	double s1 = mb_finite_entry(state, 1);
	double s2 = mb_finite_entry(state, 2);
	double s3 = mb_finite_entry(state, 3);

	_Bool was_inplace;
	mb_ensure_inplace_sfloat(&buffer, &was_inplace);
	size_t length = RNARRAY_SHAPE(buffer)[0];
	float *data = mb_sfloat_ptr(buffer);

	struct mb_signal fc_in, res_in, drive_in;
	mb_signal_input(&cutoff, length, "Cutoff", &fc_in);
	mb_signal_input(&resonance, length, "Resonance", &res_in);
	if (live_drive) {
		mb_signal_input(&drive_v, length, "Drive", &drive_in);
	}

	struct mb_fp_args args = {
		.rate = rate, .k_max = k_max, .comp = comp, .drive = drive,
		.mix = { m0, m1, m2, m3, m4 },
		.curve = curve, .drive_mode = drive_mode, .clip = clip, .normalize = 0, .tuning = tuning, .drive_falls = drive_falls,
	};
	double st[5] = { s0, s1, s2, s3, drive_mode >= FP_DRIVE_OUTPUT && RARRAY_LEN(state) > 5 ? mb_finite_entry(state, 5) : 0.0 };
	long fk = mb_flush_count_read(state, 4);
	mb_four_pole_run(&args, data, data, length, &fc_in, &res_in, live_drive ? &drive_in : NULL, st, &fk);
	for (int j = 0; j < 4; j++) {
		rb_ary_store(state, j, rb_float_new(st[j]));
	}
	rb_ary_store(state, 4, rb_float_new((double)fk));
	if (drive_mode >= FP_DRIVE_OUTPUT) {
		rb_ary_store(state, 5, rb_float_new(st[4]));
	}

	if (!was_inplace) {
		UNSET_INPLACE(buffer);
	}

	RB_GC_GUARD(buffer);
	RB_GC_GUARD(cutoff);
	RB_GC_GUARD(resonance);
	RB_GC_GUARD(drive_v);

	return buffer;
}

/*
 * svf: a linear trapezoidal state-variable filter (Andrew Simper's
 * "Cytomic" SVF, "Linear Trap Optimised 2"), with output mixes for the
 * RBJ cookbook responses (the same bilinear transform with the cutoff
 * prewarped, so static responses match MB::Sound::Filter::Cookbook).
 *
 * Its two states are integrator (capacitor) states rather than past
 * samples, so changing the cutoff, Q, or gain on any sample keeps the
 * output continuous: no thumps when a cutoff dives quickly to low values
 * (the direct form biquad's past outputs don't match new coefficients).
 *
 * Per change of cutoff fc, quality Q, or linear gain G:
 *   g = tan(pi fc / rate) (mb_tan_pade), k = 1 / Q
 *   a1 = 1 / (1 + g (g + k)), a2 = g a1, a3 = g a2
 * and per sample (ic1, ic2 the states):
 *   v3 = x - ic2
 *   v1 = a1 ic1 + a2 v3          (band)
 *   v2 = ic2 + a2 ic1 + a3 v3    (low)
 *   ic1 = 2 v1 - ic1, ic2 = 2 v2 - ic2
 *   y = m0 x + m1 v1 + m2 v2
 *
 * Output mixes (m0, m1, m2), with A = sqrt(G) (the cookbook's
 * 10^(dB / 40)):
 *   lowpass (0, 0, 1); highpass (1, -k, -1); bandpass, 0 dB peak (0, k G, 0);
 *   bandpass_skirt, peak Q (0, G, 0); notch (1, -k, 0); allpass (1, -2k, 0);
 *   peak: k = 1 / (Q A), (1, k (G - 1), 0);
 *   lowshelf: g / sqrt(A), (1, k (A - 1), G - 1);
 *   highshelf: g sqrt(A), (G, k (1 - A) A, 1 - G);
 *   first-order types at k = 2 (a double pole, one cancelled): lowpass1p
 *   (0, 1, 1); highpass1p (1, -1, -1); lowshelf1p (1, G - 1, G - 1) with
 *   g / G for a cut; highshelf1p (G, 1 - G, 1 - G) with g G for a cut.
 * Types + 16 (SVF_MATCHED) use the matched-response design (mb_svf_matched in
 * mb_svf.h) instead of the bilinear transform.
 *
 * Exact Ruby mirror: MB::Sound::Filter::SVF.process_ruby (same operations;
 * the extension is built with -ffp-contract=off).
 */

/*
 *   svf(buffer, cutoff, quality, gain, type, state, sample_rate)
 *
 * Filters +buffer+ (SFloat; modified in place if marked inplace).
 * +cutoff+ (Hz), +quality+, and +gain+ (linear; used by bandpass, peak,
 * and shelves) are Numerics or NArrays of the buffer's length (read as
 * float32).  +state+ is [ic1, ic2] or [ic1, ic2, flush grid count] (see
 * MB_FLUSH_GRID in mb_svf.h), updated (with the count).
 */
static VALUE ruby_svf(VALUE self, VALUE buffer, VALUE cutoff, VALUE quality, VALUE gain, VALUE type_v, VALUE state, VALUE rate_v)
{
	int type = NUM2INT(type_v);
	if (!mb_svf_type_valid(type)) {
		rb_raise(rb_eArgError, "SVF filter type must be 0..12, or a matched-response type (+16)");
	}
	double rate = NUM2DBL(rate_v);
	if (!(rate > 0) || !isfinite(rate)) {
		rb_raise(rb_eArgError, "Sample rate must be positive and finite");
	}
	Check_Type(state, T_ARRAY);
	if (RARRAY_LEN(state) != 2 && RARRAY_LEN(state) != 3) {
		rb_raise(rb_eArgError, "SVF state must have two elements (three with the flush grid count)");
	}
	double ic1 = mb_finite_entry(state, 0);
	double ic2 = mb_finite_entry(state, 1);
	long fk = mb_flush_count_read(state, 2);

	_Bool was_inplace;
	mb_ensure_inplace_sfloat(&buffer, &was_inplace);
	size_t length = RNARRAY_SHAPE(buffer)[0];
	float *data = mb_sfloat_ptr(buffer);

	struct mb_signal fc_in, q_in, g_in;
	mb_signal_input(&cutoff, length, "Cutoff", &fc_in);
	mb_signal_input(&quality, length, "Quality", &q_in);
	if (NIL_P(gain)) {
		gain = DBL2NUM(1.0);
	}
	mb_signal_input(&gain, length, "Gain", &g_in);

	double pi_over_rate = M_PI / rate;
	double fc_max = rate * FP_MAX_CUTOFF_RATIO;

	// Coefficients, recomputed only when an input changes
	struct mb_svf svf;
	mb_svf_init(&svf);

	for (size_t i = 0; i < length; i++) {
		mb_svf_coefficients(&svf, type, mb_signal_at(&fc_in, i), mb_signal_at(&q_in, i), mb_signal_at(&g_in, i), pi_over_rate, fc_max);
		data[i] = mb_svf_step(&svf, data[i], &ic1, &ic2);
		if (++fk >= MB_FLUSH_GRID) {
			fk = 0;
			mb_flush_value(&ic1);
			mb_flush_value(&ic2);
		}
	}

	rb_ary_store(state, 0, rb_float_new(ic1));
	rb_ary_store(state, 1, rb_float_new(ic2));
	rb_ary_store(state, 2, rb_float_new((double)fk));

	if (!was_inplace) {
		UNSET_INPLACE(buffer);
	}

	RB_GC_GUARD(buffer);
	RB_GC_GUARD(cutoff);
	RB_GC_GUARD(quality);
	RB_GC_GUARD(gain);

	return buffer;
}

/*
 *   filter_bank(outs, x, config, signals, state, sample_rate)
 *
 * GraphNode::FilterBank's kernel (mb_filter_bank.h, which describes the
 * config): +outs+ is an Array of one contiguous 1D SFloat per channel, all
 * the block's length; +x+ the input and +signals+ an Array of the bank's
 * signal inputs (Numerics or NArrays of the block's length, read as
 * float32); +config+ and +state+ contiguous 1D DFloats (the state
 * updated).  Returns +outs+.  Exact Ruby mirror:
 * MB::Sound::GraphNode::FilterBank.process_ruby.
 */
static VALUE ruby_filter_bank(VALUE self, VALUE outs, VALUE x, VALUE config, VALUE signals, VALUE state, VALUE rate_v)
{
	Check_Type(outs, T_ARRAY);
	Check_Type(signals, T_ARRAY);
	if (CLASS_OF(config) != numo_cDFloat || RNARRAY_NDIM(config) != 1 || !RTEST(nary_check_contiguous(config))) {
		rb_raise(rb_eArgError, "The filter bank config must be a contiguous 1D DFloat");
	}
	if (CLASS_OF(state) != numo_cDFloat || RNARRAY_NDIM(state) != 1 || !RTEST(nary_check_contiguous(state))) {
		rb_raise(rb_eArgError, "The filter bank state must be a contiguous 1D DFloat");
	}
	rb_check_frozen(state);

	double rate = NUM2DBL(rate_v);
	if (!(rate > 0) || !isfinite(rate)) {
		rb_raise(rb_eArgError, "Sample rate must be positive and finite");
	}

	long nouts = RARRAY_LEN(outs);
	long nsig = RARRAY_LEN(signals);
	const double *cfg = (const double *)(nary_get_pointer_for_read(config) + nary_get_offset(config));
	mb_fbank_check(cfg, RNARRAY_SHAPE(config)[0], nsig, nouts, RNARRAY_SHAPE(state)[0]);

	size_t length = 0;
	float *op[MB_FB_MAX_CHANNELS];
	for (long c = 0; c < nouts; c++) {
		VALUE o = rb_ary_entry(outs, c);
		if (CLASS_OF(o) != numo_cSFloat || RNARRAY_NDIM(o) != 1 || !RTEST(nary_check_contiguous(o))) {
			rb_raise(rb_eArgError, "Filter bank outputs must be contiguous 1D SFloats");
		}
		rb_check_frozen(o);
		if (c == 0) {
			length = RNARRAY_SHAPE(o)[0];
		} else if (RNARRAY_SHAPE(o)[0] != length) {
			rb_raise(rb_eArgError, "Filter bank outputs must have the same length");
		}
		op[c] = mb_sfloat_ptr(o);
	}

	struct mb_signal xs;
	mb_signal_input(&x, length, "The input", &xs);

	// (cast copies, made only for signals that aren't contiguous SFloats or
	// numbers, are kept in +held+, guarded below; no allocation otherwise)
	VALUE held = Qnil;
	struct mb_signal sig[nsig > 0 ? nsig : 1];
	for (long s = 0; s < nsig; s++) {
		VALUE orig = rb_ary_entry(signals, s);
		VALUE v = orig;
		mb_signal_input(&v, length, "A filter bank signal", &sig[s]);
		if (v != orig) {
			if (NIL_P(held)) {
				held = rb_ary_new();
			}
			rb_ary_push(held, v);
		}
	}

	double *st = (double *)(nary_get_pointer_for_write(state) + nary_get_offset(state));
	mb_fbank_run(cfg, &xs, sig, nsig, op, st, rate, length);

	RB_GC_GUARD(x);
	RB_GC_GUARD(held);
	RB_GC_GUARD(config);
	RB_GC_GUARD(outs);

	return outs;
}

/*
 * phaser: GraphNode::Phaser's chain of first-order allpass stages, all at
 * one moving frequency, with feedback around the chain and a dry/wet sum.
 *
 * Each stage is the topology-preserving transform (trapezoidal integrator)
 * one-pole allpass: with g = tan(pi fc / rate) (mb_tan_pade) and
 * G = g / (1 + g), v = (u - s) G, lp = v + s, s' = lp + v, y = 2 lp - u
 * (analog H(s) = (wc - s) / (wc + s): 0 degrees at DC, -90 at fc, -180 at
 * Nyquist).  A stage's output is linear in its input, y = (2G - 1) u +
 * 2 (1 - G) s, so the chain is Y = A u + B, and the feedback loop
 * u = x + k Y is solved in closed form (zero-delay feedback):
 * u = (x + k B) / (1 - k A), with |A| <= 1 and |k| <= PHASER_MAX_FEEDBACK.
 *
 * The frequency of every stage is fc = center * exp(ln(2) / 2 * range *
 * depth * sweep): +sweep+ (an LFO, -1..1) moves it +depth+ times half of
 * +range+ octaves either side of +center+ Hz, clamped to
 * PHASER_MIN_HZ..rate * FP_MAX_CUTOFF_RATIO; coefficients are recomputed
 * only when fc changes.  The output is dry * x + wet * Y as float32.
 * +x+, +sweep+, +center+, +range+, +depth+, +feedback+ (clamped to
 * +-PHASER_MAX_FEEDBACK), +dry+, and +wet+ are signal inputs.
 *
 * +state+ is a DFloat of one integrator state per stage plus the samples
 * since the last flush grid point (MB_FLUSH_GRID in mb_svf.h), so the
 * stage count is its length - 1.  Exact Ruby mirror:
 * MB::Sound::GraphNode::Phaser.process_ruby.
 */
#define PHASER_MAX_STAGES 64
#define PHASER_MIN_HZ 1.0
#define PHASER_MAX_FEEDBACK 0.95

static VALUE ruby_phaser(VALUE self, VALUE out, VALUE x, VALUE sweep, VALUE center, VALUE range, VALUE depth, VALUE feedback, VALUE dry, VALUE wet, VALUE state, VALUE rate_v)
{
	if (CLASS_OF(out) != numo_cSFloat || RNARRAY_NDIM(out) != 1 || !RTEST(nary_check_contiguous(out))) {
		rb_raise(rb_eArgError, "The output must be a contiguous 1D SFloat");
	}
	if (CLASS_OF(state) != numo_cDFloat || RNARRAY_NDIM(state) != 1 ||
			RNARRAY_SHAPE(state)[0] < 2 || RNARRAY_SHAPE(state)[0] > PHASER_MAX_STAGES + 1 ||
			!RTEST(nary_check_contiguous(state))) {
		rb_raise(rb_eArgError, "The phaser state must be a contiguous DFloat of 2 to %d values (one per stage and the flush grid count)", PHASER_MAX_STAGES + 1);
	}
	rb_check_frozen(out);
	rb_check_frozen(state);

	double rate = NUM2DBL(rate_v);
	if (!(rate > 0) || !isfinite(rate)) {
		rb_raise(rb_eArgError, "Sample rate must be positive and finite");
	}

	size_t length = RNARRAY_SHAPE(out)[0];
	struct mb_signal xs, sws, cs, rs, ds, fs, drs, ws;
	mb_signal_input(&x, length, "The input", &xs);
	mb_signal_input(&sweep, length, "Sweep", &sws);
	mb_signal_input(&center, length, "Center", &cs);
	mb_signal_input(&range, length, "Range", &rs);
	mb_signal_input(&depth, length, "Depth", &ds);
	mb_signal_input(&feedback, length, "Feedback", &fs);
	mb_signal_input(&dry, length, "Dry", &drs);
	mb_signal_input(&wet, length, "Wet", &ws);

	long stages = (long)RNARRAY_SHAPE(state)[0] - 1;
	double *st = (double *)(nary_get_pointer_for_write(state) + nary_get_offset(state));
	float *op = mb_sfloat_ptr(out);

	double pi_over_rate = M_PI / rate;
	double fc_max = rate * FP_MAX_CUTOFF_RATIO;
	double half_ln2 = 0.5 * log(2.0);

	long fk = 0;
	if (st[stages] >= 0 && st[stages] < MB_FLUSH_GRID) {
		fk = (long)st[stages];
	}

	double last_fc = NAN;
	double gg = 0.0, alpha = 0.0, beta = 0.0, a_all = 0.0;
	for (size_t i = 0; i < length; i++) {
		double fc = mb_signal_at(&cs, i) * exp(half_ln2 * mb_signal_at(&rs, i) * mb_signal_at(&ds, i) * mb_signal_at(&sws, i));
		if (!(fc >= PHASER_MIN_HZ)) {
			fc = PHASER_MIN_HZ;
		} else if (fc > fc_max) {
			fc = fc_max;
		}
		if (fc != last_fc) {
			last_fc = fc;
			double g = mb_tan_pade(fc * pi_over_rate);
			gg = g / (1.0 + g);
			alpha = 2.0 * gg - 1.0;
			beta = 2.0 * (1.0 - gg);
			a_all = 1.0;
			for (long j = 0; j < stages; j++) {
				a_all = a_all * alpha;
			}
		}

		double k = mb_signal_at(&fs, i);
		if (!(k >= -PHASER_MAX_FEEDBACK)) {
			k = isnan(k) ? 0.0 : -PHASER_MAX_FEEDBACK;
		} else if (k > PHASER_MAX_FEEDBACK) {
			k = PHASER_MAX_FEEDBACK;
		}

		double xi = mb_signal_at(&xs, i);
		double b = 0.0;
		for (long j = 0; j < stages; j++) {
			b = alpha * b + beta * st[j];
		}
		double u = (xi + k * b) / (1.0 - k * a_all);
		for (long j = 0; j < stages; j++) {
			double s = st[j];
			double v = (u - s) * gg;
			double lp = v + s;
			st[j] = lp + v;
			u = 2.0 * lp - u;
		}
		op[i] = (float)(mb_signal_at(&drs, i) * xi + mb_signal_at(&ws, i) * u);

		if (++fk >= MB_FLUSH_GRID) {
			fk = 0;
			for (long j = 0; j < stages; j++) {
				mb_flush_value(&st[j]);
			}
		}
	}
	st[stages] = (double)fk;

	RB_GC_GUARD(x);
	RB_GC_GUARD(sweep);
	RB_GC_GUARD(center);
	RB_GC_GUARD(range);
	RB_GC_GUARD(depth);
	RB_GC_GUARD(feedback);
	RB_GC_GUARD(dry);
	RB_GC_GUARD(wet);

	return out;
}

/*
 * diode_ladder: a TB-303-style 4-pole diode ladder lowpass (a behavioral
 * model, not a circuit simulation), with lp4's resonance scale, curves,
 * compensation, and drive.
 *
 * Four one-pole stages that load their neighbors (the diode ladder's
 * coupling), in units of the angular frequency wc:
 *   y1' = wc ((u - y1) + (y2 - y1))
 *   y2' = wc ((y1 - y2) + (y3 - y2))
 *   y3' = wc ((y2 - y3) + (y4 - y3))
 *   y4' = wc (y3 - y4)
 * i.e. y' = wc (A y + e1 u) with A tridiagonal (diagonal -2, -2, -2, -1,
 * off-diagonals 1), and resonance feedback u = x (1 + c k) - k y4 (lp4's
 * passband compensation c).  The open loop from u to y4 is 1 / D(s) with
 * D(s) = s^4 + 7 s^3 + 15 s^2 + 10 s + 1 (s in units of wc), so its phase
 * reaches -180 degrees at s = j sqrt(10/7) (DL_W180), where |1 / D| =
 * 49 / 901: the loop oscillates at k = 901 / 49 = 18.39 (DL_EDGE_K;
 * folklore says 17-18 for diode ladders, against 4 for a transistor
 * ladder).  The cutoff is normalized so that frequency is the cutoff, as
 * lp4's resonant peak is at its cutoff: the poles spread, so without
 * resonance the response is already -25.3 dB there (dark; it wants
 * resonance, like a 303), with slopes of about 14, 18, and 22 dB per
 * octave over the first three octaves above.
 *
 * Resonance: lp4's curves scaled from lp4's oscillation edge (k = 4) to
 * this one's (DL_SCALE = DL_EDGE_K / 4): the same knob positions sit the
 * same distance from oscillation, with the same top (0.975 of the edge by
 * default) and self-oscillation onset (0.9) and rise.  The dB curve
 * (dl_resonance_curve) is defined like lp4's: the gain at the cutoff
 * (relative to DC), (1 + k) / (K - k) for edge K, rises linearly in dB
 * from 1 / K (-25.3 dB) at r = 0 to +32.3 dB at r = 1 (k = 0.975 K).
 *
 * Normalization (normalize = 1, the default; user decision 2026-10-09: easy
 * switching between lp4 and the diode at the same settings, not hardware
 * fidelity): the stages' frequency is raised by dl_cutoff_scale(k) (2.86
 * without resonance, where the response falls 12 dB below DC at the cutoff
 * like lp4's, to 1 at the oscillation edge; the resonant peak is at lp4's
 * frequency from resonance 0.3 up), the compensation is replaced by
 * dl_compensation (the DC gain is lp4's at the same knob position), and the
 * input drive's saturator gets dl_headroom(k) (up to DL_SCALE), so ringing
 * and self-oscillation reach lp4's levels.  All three change only with the
 * resonance; normalize = 0 is the round-1 ladder described above.
 *
 * Simulation: trapezoidal integrators (TPT) with every stage and the loop
 * solved implicitly each sample (zero-delay feedback): with g = tan(pi fc
 * / rate) m / W180 (m the normalization, 1 without) and integrator states
 * s, the stage outputs solve (I - g A) y = s + g e1 u, a tridiagonal system
 * (Thomas algorithm, coefficients recomputed when the cutoff or resonance
 * changes, so both may move every sample), linear in u: y = p + q u, where p comes from the states
 * and q from the coefficients.  The loop is then solved in closed form,
 * u = (x (1 + c k) - k p4) / (1 + k q4), the drive applied like lp4's
 * (:input: tanh on u; :feedback: the secant step on the feedback y4 - c
 * x), y = p + q u back-substituted, and the states updated s = 2 y - s.
 *
 * Exact Ruby mirror: MB::Sound::Filter::FourPole.diode_process_ruby.
 */

/*
 * Filters +buffer+ (SFloat, modified in place if marked inplace):
 *   diode_ladder(buffer, cutoff, resonance, state, sample_rate, k_max,
 *                compensation, drive, curve = 0, drive_mode = 0, clip = 0,
 *                normalize = 1, tuning = 0, drive_falls = 0)
 *
 * The arguments are four_pole's without the output mix (the output is the
 * fourth stage); +k_max+ is lp4's (3.9, or 5 with self-oscillation), scaled
 * by DL_SCALE here.  +drive_mode+ 0 (input), 2 (feedback), 3 (output), or
 * 4 (bias).  +normalize+
 * 1 matches the compensation and saturation to lp4's (and, with the
 * hardware tuning, the cutoff to lp4's hardware tuning); +tuning+ 0 is the
 * hardware tuning, FP_TUNING_DIODE (7) the musical tuning.  +drive_falls+
 * as four_pole's (the :input drive's makeup, or none).
 */
static VALUE ruby_diode_ladder(int argc, VALUE *argv, VALUE self)
{
	if (argc < 8 || argc > 14) {
		rb_raise(rb_eArgError, "wrong number of arguments (given %d, expected 8..14)", argc);
	}
	VALUE buffer = argv[0], cutoff = argv[1], resonance = argv[2], state = argv[3];
	double rate = NUM2DBL(argv[4]);
	if (!(rate > 0) || !isfinite(rate)) {
		rb_raise(rb_eArgError, "Sample rate must be positive and finite");
	}
	double k_max = NUM2DBL(argv[5]);
	double comp = NUM2DBL(argv[6]);
	VALUE drive_v = argv[7];
	_Bool live_drive = RTEST(rb_obj_is_kind_of(drive_v, numo_cNArray));
	double drive = live_drive ? 0.0 : NUM2DBL(drive_v);
	if (!isfinite(k_max) || !isfinite(comp) || !(drive >= 0) || !isfinite(drive)) {
		rb_raise(rb_eArgError, "Filter parameters must be finite (and drive not negative)");
	}
	int curve = argc > 8 ? NUM2INT(argv[8]) : 0;
	int drive_mode = argc > 9 ? NUM2INT(argv[9]) : FP_DRIVE_INPUT;
	int clip = argc > 10 ? NUM2INT(argv[10]) : FP_CLIP_SOFT;
	int normalize = argc > 11 ? NUM2INT(argv[11]) : 1;
	int tuning = argc > 12 ? NUM2INT(argv[12]) : 0;
	int drive_falls = argc > 13 ? NUM2INT(argv[13]) : 0;
	if (drive_falls != 0 && drive_falls != 1) {
		rb_raise(rb_eArgError, "Drive falls must be 0 (makeup) or 1 (falling level)");
	}
	if (!fp_tuning_valid(tuning, 1)) {
		rb_raise(rb_eArgError, "Diode ladder tuning must be 0 (hardware) or 7 (musical)");
	}
	if (curve < FP_CURVE_LINEAR || curve > FP_CURVE_SELF_OSC_DB) {
		rb_raise(rb_eArgError, "Resonance curve must be 0 (linear), 1 (dB), 2 (self-oscillating linear), or 3 (self-oscillating dB)");
	}
	if (drive_mode < FP_DRIVE_INPUT || drive_mode > FP_DRIVE_BIAS || drive_mode == FP_DRIVE_STAGES) {
		rb_raise(rb_eArgError, "Diode ladder drive mode must be 0 (input), 2 (feedback), 3 (output), or 4 (bias)");
	}
	if (clip < FP_CLIP_SOFT || clip > FP_CLIP_HARD) {
		rb_raise(rb_eArgError, "Clip must be 0 (soft) or 1 (hard)");
	}
	if (normalize != 0 && normalize != 1) {
		rb_raise(rb_eArgError, "Normalize must be 0 (off) or 1 (on)");
	}

	Check_Type(state, T_ARRAY);
	if (RARRAY_LEN(state) < 4 || RARRAY_LEN(state) > 6) {
		rb_raise(rb_eArgError, "Diode ladder state must have four elements (five with the flush grid count, six with the :bias DC blocker's)");
	}

	double s0 = mb_finite_entry(state, 0);
	double s1 = mb_finite_entry(state, 1);
	double s2 = mb_finite_entry(state, 2);
	double s3 = mb_finite_entry(state, 3);

	_Bool was_inplace;
	mb_ensure_inplace_sfloat(&buffer, &was_inplace);
	size_t length = RNARRAY_SHAPE(buffer)[0];
	float *data = mb_sfloat_ptr(buffer);

	struct mb_signal fc_in, res_in, drive_in;
	mb_signal_input(&cutoff, length, "Cutoff", &fc_in);
	mb_signal_input(&resonance, length, "Resonance", &res_in);
	if (live_drive) {
		mb_signal_input(&drive_v, length, "Drive", &drive_in);
	}

	struct mb_fp_args args = {
		.rate = rate, .k_max = k_max, .comp = comp, .drive = drive,
		.mix = { 0, 0, 0, 0, 1 },
		.curve = curve, .drive_mode = drive_mode, .clip = clip, .normalize = normalize, .tuning = tuning, .drive_falls = drive_falls,
	};
	double st[5] = { s0, s1, s2, s3, drive_mode >= FP_DRIVE_OUTPUT && RARRAY_LEN(state) > 5 ? mb_finite_entry(state, 5) : 0.0 };
	long fk = mb_flush_count_read(state, 4);
	mb_diode_ladder_run(&args, data, data, length, &fc_in, &res_in, live_drive ? &drive_in : NULL, st, &fk);
	for (int j = 0; j < 4; j++) {
		rb_ary_store(state, j, rb_float_new(st[j]));
	}
	rb_ary_store(state, 4, rb_float_new((double)fk));
	if (drive_mode >= FP_DRIVE_OUTPUT) {
		rb_ary_store(state, 5, rb_float_new(st[4]));
	}

	if (!was_inplace) {
		UNSET_INPLACE(buffer);
	}

	RB_GC_GUARD(buffer);
	RB_GC_GUARD(cutoff);
	RB_GC_GUARD(resonance);
	RB_GC_GUARD(drive_v);

	return buffer;
}

// Exposes the diode ladder's dB resonance curve (k / DL_CURVE_K) for specs.
static VALUE ruby_diode_resonance_curve(VALUE self, VALUE r)
{
	return rb_float_new(dl_resonance_curve(NUM2DBL(r)));
}

// Exposes the diode ladder's loop gain for specs.
static VALUE ruby_diode_loop_gain(VALUE self, VALUE r, VALUE curve, VALUE k_max)
{
	return rb_float_new(dl_loop_gain(NUM2DBL(r), NUM2INT(curve), NUM2DBL(k_max)));
}

// Exposes the diode ladder's cutoff normalization factor for specs.
static VALUE ruby_diode_cutoff_scale(VALUE self, VALUE k)
{
	return rb_float_new(dl_cutoff_scale(NUM2DBL(k)));
}

// Exposes the normalized diode ladder's passband compensation for specs.
static VALUE ruby_diode_compensation(VALUE self, VALUE k, VALUE k4, VALUE comp)
{
	return rb_float_new(dl_compensation(NUM2DBL(k), NUM2DBL(k4), NUM2DBL(comp)));
}

// Exposes the diode ladder's input saturation headroom for specs.
static VALUE ruby_diode_headroom(VALUE self, VALUE k)
{
	return rb_float_new(dl_headroom(NUM2DBL(k)));
}

// Exposes the musical tuning's cutoff scale for specs (fp_tuning_scale).
static VALUE ruby_tuning_scale(VALUE self, VALUE tuning, VALUE x)
{
	return rb_float_new(fp_tuning_scale(NUM2INT(tuning), NUM2DBL(x)));
}

// Exposes the tan approximation for specs and the Ruby mirror's checks.
static VALUE ruby_tan(VALUE self, VALUE w)
{
	return rb_float_new(mb_tan_pade(NUM2DBL(w)));
}

// Exposes the tanh approximation for specs.
static VALUE ruby_tanh(VALUE self, VALUE x)
{
	return rb_float_new(fp_tanh(NUM2DBL(x)));
}

// Exposes the saturators' secant gains for specs: clip 0 soft, 1 hard.
static VALUE ruby_secant(VALUE self, VALUE x, VALUE clip)
{
	double v = NUM2DBL(x);
	return rb_float_new(NUM2INT(clip) == FP_CLIP_HARD ? fp_hard_secant(v) : fp_tanh_secant(v));
}

// Exposes the dB resonance curve (k / k_max for resonance r) for specs.
static VALUE ruby_resonance_curve(VALUE self, VALUE r)
{
	return rb_float_new(fp_resonance_curve(NUM2DBL(r)));
}

// Exposes the self-oscillation curves' loop gain for specs.
/*
 * phaser_osc: ruby_phaser's chain with a self-oscillating loop (effects-4:
 * the maintainer's phaser plug-in "whistle", feedback -100%; generalized
 * in effects-5).  The feedback path saturates the chain's output
 * (level * tanh(Y / level)) and runs it through a bandpass (a TPT
 * state-variable filter, Q PHASER_OSC_Q, unity gain at its center) tuned
 * to one resonance of the chain, so the loop gain is |k| at that mode and
 * below 1 at the others: above |k| = 1 the loop oscillates on that one
 * mode at a level the saturator sets (proportional to +level+), input or
 * not.
 *
 * Modes: with negative feedback the chain's phase must be an odd multiple
 * of -180 degrees, the dry-mixed phaser's notches: mode m (0 the lowest)
 * is at tan(pi f / rate) = g tan((2m + 1) pi / (2 stages)); with positive
 * feedback a whole number of turns, the peaks between the notches: mode m
 * at g tan((m + 1) pi / stages) (DC and Nyquist left out).  +mode+ is a
 * signal input (effects-5), clamped to 0 and the modes there are
 * (stages / 2 or stages / 2 - 1; NaN reads as 0); a fraction tunes the
 * bandpass between two modes.  The bandpass center is clamped below
 * rate * FP_MAX_CUTOFF_RATIO.
 *
 * +tuned+ (effects-5): when true, +center+ is the mode's frequency (the
 * whistle's pitch at the sweep's middle) instead of the stages': the
 * stages' center is atan(tan(pi center / rate) / T) rate / pi, T the
 * mode's tangent above (center clamped like fc first).
 *
 * The loop, zero-delay: the chain is Y = A u + B, the bandpass of the
 * saturated output w = P L tanh(Y / L) + Q0 (TPT SVF, linear in its
 * input), and u = x + k w, so Y = C1 + C2 L tanh(Y / L) with
 * C1 = A (x + k Q0) + B and C2 = A k P (|C2| < 0.14: P <= R / (R + 1)),
 * solved by PHASER_OSC_NEWTON Newton steps from the last Y.  While |k| > 1
 * and the bandpass is silent (|s1| + |s2| < PHASER_OSC_QUIET L), its first
 * state gets PHASER_OSC_KICK L so the oscillation starts from silence, at
 * the mode: once per mode (the nearest whole mode) until |k| falls to 1
 * or below (effects-5: a loop that can't sustain itself, between two
 * modes or at 2 stages with positive feedback, used to be kicked again
 * each time it fell quiet, a faint tick train).  +feedback+ is clamped to +-PHASER_OSC_MAX_FEEDBACK, +level+
 * (L, a signal input) to PHASER_OSC_MIN_LEVEL..PHASER_OSC_MAX_LEVEL (NaN
 * reads as 1); at level 1 the loop is the effects-4 loop bit for bit.
 * A level signal (an NArray; effects-6) plays the whistle like a VCA: the
 * stages' states are split into the input's part and the feedback's (the
 * chain is linear, so the two run through their own states and add up to
 * the single chain), the level glides through two one-poles of
 * PHASER_OSC_LEVEL_TAU seconds (no click; half level 8.7 ms after a gate
 * from the floor), and each sample its glide scales the oscillation's
 * states, the bandpass's two and the feedback part of the stages', by the
 * new level over the last: the loop is homogeneous in its level, so the
 * whistle follows the level while the input's phasing is untouched (it
 * used to regrow at the loop's rate, half a second from the floor).  A
 * numeric level runs the single chain (folding in any feedback part).
 *
 * +state+: the stages' states, the bandpass's two, the last Y, the
 * samples since the last flush grid point, the kick's mark (the nearest
 * whole mode + 1 of the last kick, 0 when armed), the level glide's two
 * (0 before the first sample), and the stages' feedback part (2 stages +
 * 7 values).  Exact Ruby mirror: MB::Sound::GraphNode::Phaser.process_osc_ruby.
 */
#define PHASER_OSC_MAX_FEEDBACK 1.25
#define PHASER_OSC_Q 4.0
#define PHASER_OSC_NEWTON 3
#define PHASER_OSC_QUIET 1e-9
#define PHASER_OSC_KICK 1e-3
#define PHASER_OSC_MIN_LEVEL 1e-6
#define PHASER_OSC_MAX_LEVEL 1e4
#define PHASER_OSC_LEVEL_TAU 0.005
#define PHASER_OSC_LEVEL_SNAP 1e-9

// The tangent of mode +mode+'s chain phase step (see phaser_osc) for
// negative (+negative+ true) or positive feedback.
static inline double phaser_mode_tangent(double mode, long stages, int negative)
{
	double m = mode >= 0.0 ? mode : 0.0; // (NaN: 0)
	if (negative) {
		double last = (double)(stages / 2 - 1);
		m = m < last ? m : last;
		return tan((2.0 * m + 1.0) * M_PI / (2.0 * stages));
	}
	long count = stages / 2 - 1;
	if (count <= 0) {
		return 1.0;
	}
	double last = (double)(count - 1);
	m = m < last ? m : last;
	return tan((m + 1.0) * M_PI / stages);
}

static VALUE ruby_phaser_osc(int argc, VALUE *argv, VALUE self)
{
	if (argc != 14) {
		rb_raise(rb_eArgError, "wrong number of arguments (given %d, expected 14)", argc);
	}
	VALUE out = argv[0], x = argv[1], sweep = argv[2], center = argv[3], range = argv[4], depth = argv[5];
	VALUE feedback = argv[6], dry = argv[7], wet = argv[8], state = argv[9], rate_v = argv[10], mode = argv[11];
	VALUE level = argv[12];
	int tuned = RTEST(argv[13]);

	if (CLASS_OF(out) != numo_cSFloat || RNARRAY_NDIM(out) != 1 || !RTEST(nary_check_contiguous(out))) {
		rb_raise(rb_eArgError, "The output must be a contiguous 1D SFloat");
	}
	if (CLASS_OF(state) != numo_cDFloat || RNARRAY_NDIM(state) != 1 ||
			RNARRAY_SHAPE(state)[0] < 11 || RNARRAY_SHAPE(state)[0] > 2 * PHASER_MAX_STAGES + 7 ||
			(RNARRAY_SHAPE(state)[0] - 7) % 2 != 0 ||
			!RTEST(nary_check_contiguous(state))) {
		rb_raise(rb_eArgError, "The oscillating phaser state must be a contiguous DFloat of 11 to %d values (one per stage, two bandpass states, the last output, the flush grid count, the kick mark, the level glide's two, and one per stage for the feedback's part)", 2 * PHASER_MAX_STAGES + 7);
	}
	rb_check_frozen(out);
	rb_check_frozen(state);

	double rate = NUM2DBL(rate_v);
	if (!(rate > 0) || !isfinite(rate)) {
		rb_raise(rb_eArgError, "Sample rate must be positive and finite");
	}
	if (RB_FLOAT_TYPE_P(mode) || RB_INTEGER_TYPE_P(mode)) {
		if (!(NUM2DBL(mode) >= 0)) {
			rb_raise(rb_eArgError, "The oscillation mode must be at least 0");
		}
	}

	size_t length = RNARRAY_SHAPE(out)[0];
	struct mb_signal xs, sws, cs, rs, ds, fs, drs, ws, ms, ls;
	mb_signal_input(&x, length, "The input", &xs);
	mb_signal_input(&sweep, length, "Sweep", &sws);
	mb_signal_input(&center, length, "Center", &cs);
	mb_signal_input(&range, length, "Range", &rs);
	mb_signal_input(&depth, length, "Depth", &ds);
	mb_signal_input(&feedback, length, "Feedback", &fs);
	mb_signal_input(&dry, length, "Dry", &drs);
	mb_signal_input(&wet, length, "Wet", &ws);
	mb_signal_input(&mode, length, "Mode", &ms);
	mb_signal_input(&level, length, "Level", &ls);

	long stages = ((long)RNARRAY_SHAPE(state)[0] - 7) / 2;
	double *st = (double *)(nary_get_pointer_for_write(state) + nary_get_offset(state));
	double *sw = st + stages + 7; // (the feedback's part of the stages' states)
	float *op = mb_sfloat_ptr(out);

	// (a level signal splits the stages' states into the input's part and the
	// feedback's, so a moving level can scale the oscillation alone; a numeric
	// level runs the single chain, folding in any feedback part)
	int split = ls.ptr != NULL;
	if (!split) {
		for (long j = 0; j < stages; j++) {
			if (sw[j] != 0.0) {
				st[j] = st[j] + sw[j];
				sw[j] = 0.0;
			}
		}
	}

	double pi_over_rate = M_PI / rate;
	double fc_max = rate * FP_MAX_CUTOFF_RATIO;
	double half_ln2 = 0.5 * log(2.0);
	double g2_max = mb_tan_pade(fc_max * pi_over_rate);
	double r2 = 1.0 / PHASER_OSC_Q; // (2R, R = 1 / (2 Q))

	double s1 = st[stages];
	double s2 = st[stages + 1];
	double yl = st[stages + 2];
	long fk = 0;
	if (st[stages + 3] >= 0 && st[stages + 3] < MB_FLUSH_GRID) {
		fk = (long)st[stages + 3];
	}
	double kicked = st[stages + 4];
	double l1 = st[stages + 5];
	double le = st[stages + 6];
	double la = 1.0 - exp(-1.0 / (PHASER_OSC_LEVEL_TAU * rate));

	// (the modes' tangents, negative and positive feedback, for the last mode)
	double last_mode = NAN;
	double tan_neg = 1.0, tan_pos = 1.0;
	double last_cw = NAN, last_tan = NAN, base = 0.0;
	double last_fc = NAN;
	double g = 0.0, gg = 0.0, alpha = 0.0, beta = 0.0, a_all = 0.0;
	for (size_t i = 0; i < length; i++) {
		double k = mb_signal_at(&fs, i);
		if (!(k >= -PHASER_OSC_MAX_FEEDBACK)) {
			k = isnan(k) ? 0.0 : -PHASER_OSC_MAX_FEEDBACK;
		} else if (k > PHASER_OSC_MAX_FEEDBACK) {
			k = PHASER_OSC_MAX_FEEDBACK;
		}

		double md = mb_signal_at(&ms, i);
		if (!(md >= 0.0)) {
			md = 0.0;
		}
		if (md != last_mode) {
			last_mode = md;
			tan_neg = phaser_mode_tangent(md, stages, 1);
			tan_pos = phaser_mode_tangent(md, stages, 0);
		}
		double tan_mode = k < 0.0 ? tan_neg : tan_pos;

		double lv = mb_signal_at(&ls, i);
		if (!(lv >= PHASER_OSC_MIN_LEVEL)) {
			lv = isnan(lv) ? 1.0 : PHASER_OSC_MIN_LEVEL;
		} else if (lv > PHASER_OSC_MAX_LEVEL) {
			lv = PHASER_OSC_MAX_LEVEL;
		}
		// (a level signal glides through two one-poles and takes the
		// oscillation's states along each sample)
		if (split && le > 0) {
			if (lv != l1 || l1 != le) {
				l1 = l1 + (lv - l1) * la;
				if (fabs(lv - l1) <= PHASER_OSC_LEVEL_SNAP * lv) {
					l1 = lv;
				}
				double nl = le + (l1 - le) * la;
				if (fabs(l1 - nl) <= PHASER_OSC_LEVEL_SNAP * l1) {
					nl = l1;
				}
				double ratio = nl / le;
				s1 = s1 * ratio;
				s2 = s2 * ratio;
				for (long j = 0; j < stages; j++) {
					sw[j] = sw[j] * ratio;
				}
				le = nl;
			}
			lv = le;
		} else {
			l1 = lv;
			le = lv;
		}

		double cw = mb_signal_at(&cs, i);
		if (tuned) {
			if (!(cw >= PHASER_MIN_HZ)) {
				cw = PHASER_MIN_HZ;
			} else if (cw > fc_max) {
				cw = fc_max;
			}
			if (cw != last_cw || tan_mode != last_tan) {
				last_cw = cw;
				last_tan = tan_mode;
				base = atan(tan(cw * pi_over_rate) / tan_mode) / pi_over_rate;
			}
			cw = base;
		}

		double fc = cw * exp(half_ln2 * mb_signal_at(&rs, i) * mb_signal_at(&ds, i) * mb_signal_at(&sws, i));
		if (!(fc >= PHASER_MIN_HZ)) {
			fc = PHASER_MIN_HZ;
		} else if (fc > fc_max) {
			fc = fc_max;
		}
		if (fc != last_fc) {
			last_fc = fc;
			g = mb_tan_pade(fc * pi_over_rate);
			gg = g / (1.0 + g);
			alpha = 2.0 * gg - 1.0;
			beta = 2.0 * (1.0 - gg);
			a_all = 1.0;
			for (long j = 0; j < stages; j++) {
				a_all = a_all * alpha;
			}
		}

		double xd = mb_signal_at(&xs, i);
		double xi = xd;
		if (fabs(k) > 1.0) {
			double mark = floor(md + 0.5) + 1.0;
			if (kicked != mark && fabs(s1) + fabs(s2) < PHASER_OSC_QUIET * lv) {
				// (into the bandpass, so the kick starts at the mode)
				s1 = s1 + PHASER_OSC_KICK * lv;
				kicked = mark;
			}
		} else {
			kicked = 0.0;
		}

		double g2 = g * tan_mode;
		if (g2 > g2_max) {
			g2 = g2_max;
		}
		double dd = 1.0 + r2 * g2 + g2 * g2;
		double p = r2 * g2 / dd;
		double q0 = r2 * (s1 - g2 * ((r2 + g2) * s1 + s2) / dd);

		double b = 0.0;
		for (long j = 0; j < stages; j++) {
			b = alpha * b + beta * st[j];
		}
		double c1;
		if (split) {
			double bw = 0.0;
			for (long j = 0; j < stages; j++) {
				bw = alpha * bw + beta * sw[j];
			}
			c1 = a_all * (xi + k * q0) + b + bw;
		} else {
			c1 = a_all * (xi + k * q0) + b;
		}
		double c2 = a_all * k * p;
		double y = yl;
		for (int n = 0; n < PHASER_OSC_NEWTON; n++) {
			double t = tanh(y / lv);
			double f = y - c2 * (lv * t) - c1;
			double fp = 1.0 - c2 * (1.0 - t * t);
			y = y - f / fp;
		}
		double sat = lv * tanh(y / lv);
		double w = p * sat + q0;

		double u;
		if (split) {
			// (the input and the feedback through their own states: the same
			// linear chain, superposed)
			u = xi;
			double uw = k * w;
			for (long j = 0; j < stages; j++) {
				double s = st[j];
				double v = (u - s) * gg;
				double lp = v + s;
				st[j] = lp + v;
				u = 2.0 * lp - u;
				s = sw[j];
				v = (uw - s) * gg;
				lp = v + s;
				sw[j] = lp + v;
				uw = 2.0 * lp - uw;
			}
			u = u + uw;
		} else {
			u = xi + k * w;
			for (long j = 0; j < stages; j++) {
				double s = st[j];
				double v = (u - s) * gg;
				double lp = v + s;
				st[j] = lp + v;
				u = 2.0 * lp - u;
			}
		}

		// (the bandpass takes the saturated output)
		double hp = (sat - (r2 + g2) * s1 - s2) / dd;
		double v1 = g2 * hp;
		double bp = v1 + s1;
		s1 = bp + v1;
		double v2 = g2 * bp;
		double lpo = v2 + s2;
		s2 = lpo + v2;
		yl = u;

		op[i] = (float)(mb_signal_at(&drs, i) * xd + mb_signal_at(&ws, i) * u);

		if (++fk >= MB_FLUSH_GRID) {
			fk = 0;
			for (long j = 0; j < stages; j++) {
				mb_flush_value(&st[j]);
				mb_flush_value(&sw[j]);
			}
			mb_flush_value(&s1);
			mb_flush_value(&s2);
			mb_flush_value(&yl);
		}
	}
	st[stages] = s1;
	st[stages + 1] = s2;
	st[stages + 2] = yl;
	st[stages + 3] = (double)fk;
	st[stages + 4] = kicked;
	st[stages + 5] = l1;
	st[stages + 6] = le;

	RB_GC_GUARD(x);
	RB_GC_GUARD(sweep);
	RB_GC_GUARD(center);
	RB_GC_GUARD(range);
	RB_GC_GUARD(depth);
	RB_GC_GUARD(feedback);
	RB_GC_GUARD(dry);
	RB_GC_GUARD(wet);
	RB_GC_GUARD(mode);
	RB_GC_GUARD(level);

	return out;
}

/*
 * freq_shift: GraphNode::FrequencyShifter, a single-sideband (Bode)
 * frequency shifter.  Two chains of first-order allpasses (the phase
 * difference network of Filter::HilbertIIR, whose coefficients come in
 * +coeffs+) turn the input into the two parts of an analytic signal, I + jQ
 * (Q lags I by 90 degrees over the audio band); multiplied by a quadrature
 * oscillator e^(j 2 pi phase), the real part I cos - Q sin moves every
 * frequency up by the oscillator's frequency (down for a negative one).
 *
 * Each section is y = b (y1 - u) + x1 (H(z) = (z^-1 - b) / (1 - b z^-1),
 * the Biquad(-b, 1, 0, -b, 0) of HilbertIIR), in double from section to
 * section.  Each sample's oscillator reads the phase in cycles, which then
 * advances by sign * hz / rate (hz a signal input; NaN reads as 0) and
 * wraps to 0...1, so a moving frequency passes through zero.  The output is
 * (1 - mix) x + mix (I cos - Q sin) as float32.
 *
 * +coeffs+ is a DFloat of 2 M values (the cosine chain's M coefficients,
 * then the sine chain's), +state+ a DFloat of 4 M + 2 values (each
 * section's last input and output, cosine chain first, then the phase and
 * the samples since the last flush grid point, MB_FLUSH_GRID in mb_svf.h).
 * Ruby mirror: MB::Sound::GraphNode::FrequencyShifter.process_ruby (the
 * same operations; libm's sin and cos, which a compiler may merge into one
 * sincos call, so specs compare within a tolerance).
 */
static VALUE ruby_freq_shift(VALUE self, VALUE out, VALUE x, VALUE hz, VALUE sign_v, VALUE mix, VALUE coeffs, VALUE state, VALUE rate_v)
{
	if (CLASS_OF(out) != numo_cSFloat || RNARRAY_NDIM(out) != 1 || !RTEST(nary_check_contiguous(out))) {
		rb_raise(rb_eArgError, "The output must be a contiguous 1D SFloat");
	}
	if (CLASS_OF(coeffs) != numo_cDFloat || RNARRAY_NDIM(coeffs) != 1 ||
			RNARRAY_SHAPE(coeffs)[0] < 2 || RNARRAY_SHAPE(coeffs)[0] > 2 * MB_FREQ_SHIFT_MAX_SECTIONS ||
			RNARRAY_SHAPE(coeffs)[0] % 2 != 0 || !RTEST(nary_check_contiguous(coeffs))) {
		rb_raise(rb_eArgError, "The coefficients must be a contiguous DFloat of 2 to %d values (two chains of equal length)", 2 * MB_FREQ_SHIFT_MAX_SECTIONS);
	}
	long sections = (long)RNARRAY_SHAPE(coeffs)[0] / 2;
	if (CLASS_OF(state) != numo_cDFloat || RNARRAY_NDIM(state) != 1 ||
			RNARRAY_SHAPE(state)[0] != (size_t)(4 * sections + 2) || !RTEST(nary_check_contiguous(state))) {
		rb_raise(rb_eArgError, "The frequency shifter state must be a contiguous DFloat of %ld values (four per coefficient pair, the phase, and the flush grid count)", 4 * sections + 2);
	}
	rb_check_frozen(out);
	rb_check_frozen(state);

	double rate = NUM2DBL(rate_v);
	if (!(rate > 0) || !isfinite(rate)) {
		rb_raise(rb_eArgError, "Sample rate must be positive and finite");
	}
	double sign = NUM2DBL(sign_v);

	size_t length = RNARRAY_SHAPE(out)[0];
	struct mb_signal xs, hs, ms;
	mb_signal_input(&x, length, "The input", &xs);
	mb_signal_input(&hz, length, "Frequency", &hs);
	mb_signal_input(&mix, length, "Mix", &ms);

	const double *cb = (const double *)(nary_get_pointer_for_read(coeffs) + nary_get_offset(coeffs));
	double *st = (double *)(nary_get_pointer_for_write(state) + nary_get_offset(state));
	float *op = mb_sfloat_ptr(out);

	// (the step is shared with feedback loops' OP_FREQ_SHIFT: mb_freq_shift.h)
	struct mb_freq_shift fs;
	mb_freq_shift_open(&fs, cb, st, sections, sign, rate);
	for (size_t i = 0; i < length; i++) {
		double xi = mb_signal_at(&xs, i);
		op[i] = (float)mb_freq_shift_step(&fs, xi, mb_signal_at(&hs, i), mb_signal_at(&ms, i));
	}
	mb_freq_shift_close(&fs);

	RB_GC_GUARD(x);
	RB_GC_GUARD(hz);
	RB_GC_GUARD(mix);

	return out;
}

static VALUE ruby_self_osc_gain(VALUE self, VALUE r, VALUE db, VALUE k_max)
{
	return rb_float_new(fp_self_osc_gain(NUM2DBL(r), RTEST(db), NUM2DBL(k_max)));
}

void Init_fast_filter(void)
{
	VALUE mb = rb_define_module("MB");
	VALUE sound = rb_define_module_under(mb, "Sound");
	VALUE fast_filter = rb_define_module_under(sound, "FastFilter");

	rb_define_module_function(fast_filter, "four_pole", ruby_four_pole, -1);
	rb_define_module_function(fast_filter, "svf", ruby_svf, 7);
	rb_define_module_function(fast_filter, "filter_bank", ruby_filter_bank, 6);
	rb_define_module_function(fast_filter, "phaser", ruby_phaser, 11);
	rb_define_module_function(fast_filter, "phaser_osc", ruby_phaser_osc, -1);
	rb_define_module_function(fast_filter, "freq_shift", ruby_freq_shift, 8);
	rb_define_module_function(fast_filter, "tan", ruby_tan, 1);
	rb_define_module_function(fast_filter, "tanh", ruby_tanh, 1);
	rb_define_module_function(fast_filter, "secant", ruby_secant, 2);
	rb_define_module_function(fast_filter, "resonance_curve", ruby_resonance_curve, 1);
	rb_define_module_function(fast_filter, "self_osc_gain", ruby_self_osc_gain, 3);
	rb_define_module_function(fast_filter, "diode_ladder", ruby_diode_ladder, -1);
	rb_define_module_function(fast_filter, "tuning_scale", ruby_tuning_scale, 2);
	rb_define_module_function(fast_filter, "diode_resonance_curve", ruby_diode_resonance_curve, 1);
	rb_define_module_function(fast_filter, "diode_loop_gain", ruby_diode_loop_gain, 3);
	rb_define_module_function(fast_filter, "diode_cutoff_scale", ruby_diode_cutoff_scale, 1);
	rb_define_module_function(fast_filter, "diode_headroom", ruby_diode_headroom, 1);
	rb_define_module_function(fast_filter, "diode_compensation", ruby_diode_compensation, 3);
}
