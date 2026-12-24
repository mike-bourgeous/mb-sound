/*
 * MB::Sound::FastLofi: lo-fi kernels (deliberate aliasing).
 *
 * decimate(out, x, rate, state, rng, sample_rate, jitter, mode): a sample-rate
 * reducer ("decimator", "rate crusher") for GraphNode::Decimator.  A phase
 * accumulator advances by rate / sample_rate cycles each sample; on the
 * sample where it reaches 1 it wraps and the output takes that sample of
 * the input, holding it until the next wrap (a zero-order hold at a
 * fractional rate, with no lowpass before or after, so the input's
 * spectrum folds around the hold rate on purpose).  +x+ and +rate+ are
 * signal inputs (a Numeric or an NArray of out.length values, read as
 * float32 like the other kernels), so the rate can move every sample, e.g.
 * key-tracked from a note's frequency.  A rate at or above the sample rate
 * passes the input through (increments are capped at one cycle, so even
 * infinite rates keep the phase finite); zero, negative, or NaN rates hold
 * the last value.
 *
 * +mode+ 1 (linear, a first-order hold) ramps instead of holding: the
 * output moves in a straight line from the previous held value to the
 * newest one over each hold period (the phase, 0 at a hold and 1 at the
 * next, is the position), so the steps become corners: the images above
 * half the rate fall with sinc^2 instead of sinc (much less high ringing,
 * still folded), at the cost of one hold period of delay.  Mode 0 (the
 * default) is the zero-order hold.
 *
 * +state+ is a DFloat [phase, held value, period factor, previous held
 * value], updated in place (the phase starts at 1, so the first sample is
 * taken).  With +jitter+ > 0
 * (0..0.95) each hold period's increment is scaled by a new factor 1 +
 * jitter * (2u - 1), u uniform from the splitmix64 generator state in +rng+
 * (a one-value Numo::UInt64; the same generator as the noise oscillators).
 *
 * crush(out, x, rate, step, amount, state, rng, dither_state, dither_rng,
 * sample_rate, jitter, mode): decimate, then rounding to multiples of +step+
 * with dither (GraphNode::Dither; mb_dither.h).  +step+ and +amount+ are
 * signal inputs too.  Each held sample gets one random number, so the noise
 * has the hold's rate, not the sample rate's.  A nil +rate+ holds nothing:
 * every sample is rounded with its own number, and +state+, +rng+, +jitter+,
 * and +mode+ aren't read.
 *
 * The Ruby mirrors (GraphNode::Decimator.process_ruby, Dither.crush_ruby)
 * give exactly the same samples (specs check it), so keep the operations
 * identical; built with -ffp-contract=off.
 */

#include <stdint.h>

#include <ruby.h>
#include "numo/narray.h"

#include "mb_ext_helpers.h"
#include "mb_decimate.h"
#include "mb_dither.h"

#define DECIMATE_STATE_LENGTH MB_DECIMATE_STATE_LENGTH

static void check_output(VALUE out)
{
	if (CLASS_OF(out) != numo_cSFloat || RNARRAY_NDIM(out) != 1 || !RTEST(nary_check_contiguous(out))) {
		rb_raise(rb_eArgError, "The output must be a contiguous 1D SFloat");
	}
	rb_check_frozen(out);
}

// The data of a state +v+ (a contiguous DFloat of +length+ values), for
// writing.
static double *state_ptr(VALUE v, size_t length, const char *name)
{
	if (CLASS_OF(v) != numo_cDFloat || RNARRAY_NDIM(v) != 1 || RNARRAY_SHAPE(v)[0] != length || !RTEST(nary_check_contiguous(v))) {
		rb_raise(rb_eArgError, "%s must be a contiguous DFloat of %d values", name, (int)length);
	}
	rb_check_frozen(v);
	return (double *)(nary_get_pointer_for_write(v) + nary_get_offset(v));
}

// The data of a random state +v+ (a contiguous one-value UInt64), for writing.
static uint64_t *rng_ptr(VALUE v, const char *name)
{
	if (CLASS_OF(v) != numo_cUInt64 || RNARRAY_NDIM(v) != 1 || RNARRAY_SHAPE(v)[0] != 1 || !RTEST(nary_check_contiguous(v))) {
		rb_raise(rb_eArgError, "%s must be a contiguous one-value UInt64", name);
	}
	rb_check_frozen(v);
	return (uint64_t *)(nary_get_pointer_for_write(v) + nary_get_offset(v));
}

static void check_clock(double fs, double jitter, int mode)
{
	if (!(fs > 0)) {
		rb_raise(rb_eArgError, "The sample rate must be positive");
	}
	if (!(jitter >= 0 && jitter <= 0.95)) {
		rb_raise(rb_eArgError, "The jitter must be from 0 to 0.95");
	}
	if (mode != 0 && mode != 1) {
		rb_raise(rb_eArgError, "The mode must be 0 (hold) or 1 (linear)");
	}
}

static VALUE ruby_decimate(VALUE self, VALUE out, VALUE x, VALUE rate, VALUE state, VALUE rng, VALUE sample_rate, VALUE jitter_v, VALUE mode_v)
{
	check_output(out);
	double fs = NUM2DBL(sample_rate);
	double jitter = NUM2DBL(jitter_v);
	int mode = NUM2INT(mode_v);
	check_clock(fs, jitter, mode);

	size_t length = RNARRAY_SHAPE(out)[0];
	struct mb_signal xs, rs;
	mb_signal_input(&x, length, "The input", &xs);
	mb_signal_input(&rate, length, "The rate", &rs);

	float *op = mb_sfloat_ptr(out);
	double *st = state_ptr(state, DECIMATE_STATE_LENGTH, "The state");
	uint64_t *rp = rng_ptr(rng, "The random state");

	mb_decimate(op, &xs, &rs, st, rp, fs, jitter, mode, length);

	RB_GC_GUARD(x);
	RB_GC_GUARD(rate);

	return out;
}

// +sig+ starting at sample +i+.
static inline struct mb_signal signal_from(const struct mb_signal *sig, size_t i)
{
	struct mb_signal s = *sig;
	if (s.ptr) {
		s.ptr += i * s.step;
	}
	return s;
}

static VALUE ruby_crush(VALUE self, VALUE out, VALUE x, VALUE rate, VALUE step, VALUE amount, VALUE state, VALUE rng,
		VALUE dither_state, VALUE dither_rng, VALUE sample_rate, VALUE jitter_v, VALUE mode_v)
{
	check_output(out);
	double fs = NUM2DBL(sample_rate);
	double jitter = NUM2DBL(jitter_v);
	int mode = NUM2INT(mode_v);
	check_clock(fs, jitter, mode);

	_Bool hold = !NIL_P(rate);
	size_t length = RNARRAY_SHAPE(out)[0];
	struct mb_signal xs, rs, ss, as;
	mb_signal_input(&x, length, "The input", &xs);
	mb_signal_input(&rate, length, "The rate", &rs);
	mb_signal_input(&step, length, "The step", &ss);
	mb_signal_input(&amount, length, "The dither amount", &as);

	float *op = mb_sfloat_ptr(out);
	double *st = hold ? state_ptr(state, DECIMATE_STATE_LENGTH, "The state") : NULL;
	uint64_t *rp = hold ? rng_ptr(rng, "The random state") : NULL;
	double *ds = state_ptr(dither_state, MB_DITHER_STATE_LENGTH, "The dither state");
	uint64_t *dr = rng_ptr(dither_rng, "The dither's random state");

	struct mb_dither d;
	mb_dither_open(&d, ds, *dr, fs);

	for (size_t i = 0; i < length; i++) {
		float s = fabsf((float)mb_signal_at(&ss, i));
		float v;
		double level;
		_Bool taken = 1;

		if (hold) {
			struct mb_signal xi = signal_from(&xs, i), ri = signal_from(&rs, i);
			taken = st[0] >= 1.0 - MB_DECIMATE_EDGE;
			mb_decimate(&v, &xi, &ri, st, rp, fs, jitter, mode, 1);
			// (a ramp starts at the sample before: the one it goes to counts too)
			level = fabs(v) > fabs(st[1]) ? fabs(v) : fabs(st[1]);
		} else {
			v = (float)mb_signal_at(&xs, i);
			level = fabs(v);
		}

		mb_dither_tick(&d, level, s);
		if (taken) {
			mb_dither_draw(&d, mb_signal_at(&as, i));
		}
		op[i] = mb_dither_round(v, d.noise, s);
	}

	mb_dither_close(&d, ds, dr);

	RB_GC_GUARD(x);
	RB_GC_GUARD(rate);
	RB_GC_GUARD(step);
	RB_GC_GUARD(amount);

	return out;
}

void Init_fast_lofi(void)
{
	VALUE mb = rb_define_module("MB");
	VALUE sound = rb_define_module_under(mb, "Sound");
	VALUE fast_lofi = rb_define_module_under(sound, "FastLofi");

	rb_define_module_function(fast_lofi, "decimate", ruby_decimate, 8);
	rb_define_module_function(fast_lofi, "crush", ruby_crush, 12);
}
