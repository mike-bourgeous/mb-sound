/*
 * Delay line kernels for MB::Sound::DelayLine (Filter::Delay,
 * GraphNode::MultitapDelay, GraphNode::DelayNetwork): reading a circular
 * buffer at constant or per-sample fractional delays with linear, cubic, or
 * windowed-sinc interpolation, and delay networks (lines, taps, and a gain
 * matrix one sample at a time).  The Ruby versions are DelayLine#read_ruby
 * and .network_ruby, and specs check that both give exactly the same
 * values.  Also the spliced pitch shifter (GraphNode::PitchShifter), one
 * delay tap that jumps where the waveform matches (mb_pitch_shift.h).  (Single delays with feedback are feedback loops, fast_loop,
 * since smoothing-1.)
 * (C)2026 Mike Bourgeous
 */
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <complex.h>

#include <ruby.h>

#include "numo/narray.h"

#include "mb_ext_helpers.h"
#include "mb_delay_interp.h"
#include "mb_biquad.h"
#include "mb_pitch_shift.h"
#include "mb_spectral_shift.h"

// Casts *narray to a contiguous 1D SFloat NArray.
static void ensure_sfloat(VALUE *narray)
{
	int dim = RNARRAY_NDIM(*narray);
	if (dim != 1) {
		rb_raise(rb_eArgError, "Only 1D NArrays may be processed (got %d dimensions)", dim);
	}

	*narray = rb_funcall(numo_cSFloat, rb_intern("cast"), 1, *narray);

	if (!RTEST(nary_check_contiguous(*narray))) {
		*narray = nary_dup(*narray);
	}
}

// Converts a Ruby Numeric (possibly Complex) to a C complex double.
static complex double num_to_complex(VALUE z)
{
	double real, imag;

	if (!RB_TYPE_P(z, T_COMPLEX)) {
		real = NUM2DBL(z);
		imag = 0;
	} else {
		real = NUM2DBL(rb_complex_real(z));
		imag = NUM2DBL(rb_complex_imag(z));
	}

	return real + I * imag;
}

// A delay line is a circular SFloat or SComplex buffer.  Delays are in
// samples, counted back from each output sample's own input sample, and
// clamped to 0..capacity - 2.  Fractional delays interpolate linearly
// between the samples at floor(delay) and floor(delay) + 1, computed in
// double precision and stored in single precision.

// A per-sample control input (delay times, gains): a number, or an SFloat,
// DFloat, or SComplex NArray with one value per sample.
struct control_input {
	double complex scalar;
	const float *f;
	const double *d;
	const float complex *c;
};

// Reads a control input from *value (see struct control_input), raising an
// error if an NArray is shorter than +length+.  Other NArray types are cast
// to DFloat (stored back into *value, which the caller keeps alive).
static void read_control_input(VALUE *value, size_t length, const char *name, struct control_input *ctl)
{
	ctl->scalar = 0;
	ctl->f = NULL;
	ctl->d = NULL;
	ctl->c = NULL;

	if (!rb_obj_is_kind_of(*value, numo_cNArray)) {
		ctl->scalar = num_to_complex(*value);
		return;
	}

	if (RNARRAY_NDIM(*value) != 1 || RNARRAY_SHAPE(*value)[0] < length) {
		rb_raise(rb_eArgError, "%s must be a number or a 1D NArray at least as long as the buffer", name);
	}

	VALUE cls = CLASS_OF(*value);
	if (cls != numo_cSFloat && cls != numo_cDFloat && cls != numo_cSComplex) {
		*value = rb_funcall(numo_cDFloat, rb_intern("cast"), 1, *value);
		cls = numo_cDFloat;
	}
	if (!RTEST(nary_check_contiguous(*value))) {
		*value = nary_dup(*value);
	}

	void *ptr = nary_get_pointer_for_read(*value) + nary_get_offset(*value);
	if (cls == numo_cSFloat) {
		ctl->f = ptr;
	} else if (cls == numo_cDFloat) {
		ctl->d = ptr;
	} else {
		ctl->c = ptr;
	}
}

static inline double complex control_value(const struct control_input *ctl, size_t i)
{
	if (ctl->f) {
		return ctl->f[i];
	} else if (ctl->d) {
		return ctl->d[i];
	} else if (ctl->c) {
		return ctl->c[i];
	}
	return ctl->scalar;
}

// Returns the delay for sample +i+, clamped to 0..max (NaN reads as 0, so
// it can't become an out-of-range table or buffer index).
static inline double delay_value(const struct control_input *ctl, size_t i, double max)
{
	double d = creal(control_value(ctl, i));
	if (!(d >= 0)) {
		return 0;
	}
	return d > max ? max : d;
}

// Checks that +buffer+ is a contiguous 1D SFloat or SComplex NArray long
// enough to delay, returning true if it is complex.
static _Bool check_delay_buffer(VALUE buffer, const char *name)
{
	VALUE cls = CLASS_OF(buffer);
	if ((cls != numo_cSFloat && cls != numo_cSComplex) || RNARRAY_NDIM(buffer) != 1 || !RTEST(nary_check_contiguous(buffer))) {
		rb_raise(rb_eArgError, "%s must be a contiguous 1D SFloat or SComplex NArray", name);
	}
	return cls == numo_cSComplex;
}

// Reads a sinc kernel ([table DFloat, half, resolution, max_rate]) for the
// sinc interpolation mode (+kernel+ must stay alive while it is used).
static void read_sinc_kernel(VALUE kernel, struct sinc_kernel *k)
{
	if (!RB_TYPE_P(kernel, T_ARRAY) || RARRAY_LEN(kernel) != 4) {
		rb_raise(rb_eArgError, "Sinc interpolation needs a kernel Array of [table, half, resolution, max_rate]");
	}

	VALUE table = rb_ary_entry(kernel, 0);
	if (CLASS_OF(table) != numo_cDFloat || RNARRAY_NDIM(table) != 1 || !RTEST(nary_check_contiguous(table))) {
		rb_raise(rb_eArgError, "The sinc kernel table must be a contiguous 1D DFloat NArray");
	}

	k->table = (const double *)(nary_get_pointer_for_read(table) + nary_get_offset(table));
	k->table_length = RNARRAY_SHAPE(table)[0];
	k->half = NUM2DBL(rb_ary_entry(kernel, 1));
	k->resolution = NUM2DBL(rb_ary_entry(kernel, 2));
	k->max_rate = NUM2DBL(rb_ary_entry(kernel, 3));
}

DELAY_INTERP(delay_interp_real, float, double)
DELAY_INTERP(delay_interp_complex, float complex, double complex)

// Reads the interpolation mode, kernel, and previous delay (state[0], for
// the read rate) shared by the delay kernels.
static void read_interpolation(VALUE mode, VALUE kernel, VALUE state, int *m, struct sinc_kernel *k, double *prev, _Bool *have_prev)
{
	*m = NUM2INT(mode);
	if (*m < DELAY_LINEAR || *m > DELAY_SINC) {
		rb_raise(rb_eArgError, "Unknown delay interpolation mode %d", *m);
	}

	memset(k, 0, sizeof(*k));
	if (*m == DELAY_SINC) {
		read_sinc_kernel(kernel, k);
	}

	*have_prev = 0;
	*prev = 0;
	if (RTEST(state)) {
		Check_Type(state, T_ARRAY);
		VALUE p = rb_ary_entry(state, 0);
		if (RTEST(p)) {
			*prev = NUM2DBL(p);
			*have_prev = 1;
		}
	}
}

// Returns the read speed for delay +d+ after delay +*prev+, and remembers
// +d+.  A constant delay (+moving+ false) reads at 1x: changing it between
// buffers is a jump, not a speed.
static inline double delay_rate(double d, double *prev, _Bool *have_prev, _Bool moving)
{
	double rate = *have_prev && moving ? fabs(1.0 - (d - *prev)) : 1.0;
	*prev = d;
	*have_prev = 1;
	return rate;
}

/*
 * Reads RNARRAY_SHAPE(target)[0] samples from the delay line +buffer+ into
 * +target+ (the same type), for a block written at +block_start+, delayed
 * by +delay+ samples (a number or a per-sample NArray), interpolating with
 * +mode+ (DelayLine::INTERPOLATION; +kernel+ is DelayLine::SINC_KERNEL for
 * sinc).  The previous delay is read from and stored in state[0] if
 * +state+ is an Array.  Returns +target+.  MB::Sound::FastDelay.read; see DelayLine#read.
 */
static VALUE ruby_delay_read(VALUE self, VALUE buffer, VALUE target, VALUE block_start, VALUE delay, VALUE mode, VALUE kernel, VALUE state)
{
	_Bool complex_buffer = check_delay_buffer(buffer, "Buffer");
	if (CLASS_OF(target) != CLASS_OF(buffer) || RNARRAY_NDIM(target) != 1 || !RTEST(nary_check_contiguous(target))) {
		rb_raise(rb_eArgError, "Target must be a contiguous 1D NArray of the buffer's type");
	}

	int m;
	struct sinc_kernel k;
	double prev;
	_Bool have_prev;
	read_interpolation(mode, kernel, state, &m, &k, &prev, &have_prev);

	long capacity = RNARRAY_SHAPE(buffer)[0];
	double max = capacity - 1 - delay_margin(m, &k);
	if (max < 0) {
		rb_raise(rb_eArgError, "The delay buffer is too small for this interpolation mode");
	}
	size_t count = RNARRAY_SHAPE(target)[0];
	long start = NUM2LONG(block_start);

	struct control_input ctl;
	read_control_input(&delay, count, "Delay", &ctl);

	void *in = nary_get_pointer_for_read(buffer) + nary_get_offset(buffer);
	void *out = nary_get_pointer_for_write(target) + nary_get_offset(target);

	// A constant whole-sample delay reads stored samples exactly in every
	// mode (sinc reads at 1x for a constant delay), so copy them in at most
	// two runs around the end of the buffer
	if (count > 0 && !(ctl.f || ctl.d || ctl.c)) {
		double d = delay_value(&ctl, 0, max);
		if (d == floor(d)) {
			size_t elem = complex_buffer ? sizeof(float complex) : sizeof(float);
			long src = wrap_index(start - (long)d, capacity);
			size_t done = 0;
			while (done < count) {
				size_t run = (size_t)(capacity - src);
				if (run > count - done) {
					run = count - done;
				}
				memcpy((char *)out + done * elem, (const char *)in + (size_t)src * elem, run * elem);
				done += run;
				src = 0;
			}

			if (RTEST(state)) {
				rb_ary_store(state, 0, DBL2NUM(d));
			}

			RB_GC_GUARD(delay);
			RB_GC_GUARD(kernel);
			return target;
		}
	}

	for (size_t i = 0; i < count; i++) {
		double d = delay_value(&ctl, i, max);
		double rate = delay_rate(d, &prev, &have_prev, ctl.f || ctl.d || ctl.c);
		long base = start + (long)i;

		if (complex_buffer) {
			((float complex *)out)[i] = delay_interp_complex(in, capacity, base, d, m, &k, rate);
		} else {
			((float *)out)[i] = delay_interp_real(in, capacity, base, d, m, &k, rate);
		}
	}

	if (RTEST(state) && have_prev) {
		rb_ary_store(state, 0, DBL2NUM(prev));
	}

	RB_GC_GUARD(delay);
	RB_GC_GUARD(kernel);

	return target;
}

// The most lines and taps FastDelay.network takes.
#define NETWORK_MAX 64

/*
 * Runs +x+ through a tap's loop filters (delay-dual-1): +sections+ direct
 * form I biquads in series, coefficients +co+ (b0 b1 b2 a1 a2 per section)
 * and state +st+ (x1 x2 y1 y2 per section, updated), in doubles.  The Ruby
 * version is in DelayLine.network_values_ruby (Filter::Biquad.step_ruby).
 */
static inline double run_tap_filters(const double *co, double *st, long sections, double x)
{
	for (long s = 0; s < sections; s++) {
		const double *c = co + 5 * s;
		double *z = st + 4 * s;
		double y = biquad_filter(c[0], c[1], c[2], c[3], c[4], x, z[0], z[1], z[2], z[3]);
		z[1] = z[0];
		z[0] = x;
		z[3] = z[2];
		z[2] = y;
		x = y;
	}
	return x;
}

// The sample of line input +x+ and the echoes in +acc+, their sum, where that
// is past +bound+ or NaN: the echoes within the bound (NaN and infinity as 0).  Gains over 1
// saturate there and die away when turned back, where they grew to infinity
// and NaN stayed in the line (DelayLine::NETWORK_BOUND has the number).
static double bounded_echo(double acc, double x, double bound)
{
	double back = acc - x;
	if (!isfinite(back)) back = 0;
	if (back > bound) back = bound;
	if (back < -bound) back = -bound;
	return x + back;
}

/*
 * Runs a delay network one sample at a time (GraphNode::DelayNetwork:
 * multitap feedback, ping-pong and cross-feedback): +buffers+ (an Array of
 * L real delay lines, SFloat) written at +offsets+ (an Array of L write
 * offsets), +inputs+ (an Array of L SFloat inputs or nils for silence),
 * +outs+ (an Array of T SFloat tap outputs, each at least +count+ long),
 * +tap_lines+ (an Array of T line indices), +delays+ (an Array of T delays
 * in samples: numbers or per-sample NArrays), +gains+ (an Array of L Arrays
 * of T gains: numbers, per-sample NArrays, or nil for none), +states+ (an
 * Array of T read-state Arrays, as for read; or nil), +filters+ (nil, or an
 * Array of T entries: nil, or [coefficients, state], contiguous DFloats of 5
 * (b0 b1 b2 a1 a2) and 4 (x1 x2 y1 y2, updated) per biquad section).  Each
 * sample writes every line's input, reads every tap (as read does:
 * whole-sample delays directly unless sinc) and runs it through its
 * filters (so a tap's echoes pass them once per trip around the loop, and
 * its output is filtered too), then adds each line's gains
 * times the taps (in tap order, in double precision) to what it wrote (what
 * they add within plus or minus +bound+, see bounded_echo), and
 * stores each tap's value in its output.  Returns an Array of the new
 * write offsets.  The Ruby version is DelayLine.network_ruby.
 */
static VALUE ruby_delay_network(VALUE self, VALUE buffers, VALUE offsets, VALUE inputs, VALUE outs, VALUE tap_lines, VALUE delays, VALUE gains, VALUE mode, VALUE kernel, VALUE states, VALUE filters, VALUE bound_v, VALUE count_v)
{
	double bound = NUM2DBL(bound_v);
	Check_Type(buffers, T_ARRAY);
	Check_Type(offsets, T_ARRAY);
	Check_Type(inputs, T_ARRAY);
	Check_Type(outs, T_ARRAY);
	Check_Type(tap_lines, T_ARRAY);
	Check_Type(delays, T_ARRAY);
	Check_Type(gains, T_ARRAY);

	long lines = RARRAY_LEN(buffers);
	long taps = RARRAY_LEN(outs);
	if (lines < 1 || taps < 1 || lines > NETWORK_MAX || taps > NETWORK_MAX) {
		rb_raise(rb_eArgError, "A delay network needs 1..%d lines and taps (got %ld lines, %ld taps)", NETWORK_MAX, lines, taps);
	}
	if (RARRAY_LEN(offsets) != lines || RARRAY_LEN(inputs) != lines || RARRAY_LEN(gains) != lines ||
			RARRAY_LEN(tap_lines) != taps || RARRAY_LEN(delays) != taps) {
		rb_raise(rb_eArgError, "Delay network Array lengths don't match its %ld lines and %ld taps", lines, taps);
	}
	if (RTEST(states)) {
		Check_Type(states, T_ARRAY);
		if (RARRAY_LEN(states) != taps) {
			rb_raise(rb_eArgError, "A delay network needs one read state per tap");
		}
	}

	size_t count = NUM2SIZET(count_v);
	int m;
	struct sinc_kernel k;
	double unused_prev;
	_Bool unused_have;
	read_interpolation(mode, kernel, Qnil, &m, &k, &unused_prev, &unused_have);
	double margin = delay_margin(m, &k);

	float *buf[NETWORK_MAX];
	long cap[NETWORK_MAX];
	long off[NETWORK_MAX];
	long w[NETWORK_MAX];
	const float *in[NETWORK_MAX];
	VALUE in_values[NETWORK_MAX];
	for (long j = 0; j < lines; j++) {
		VALUE b = rb_ary_entry(buffers, j);
		if (check_delay_buffer(b, "Delay network buffer")) {
			rb_raise(rb_eArgError, "Delay network lines must be real (SFloat)");
		}
		buf[j] = (float *)(nary_get_pointer_for_write(b) + nary_get_offset(b));
		cap[j] = RNARRAY_SHAPE(b)[0];
		if (cap[j] - 1 - margin < 0) {
			rb_raise(rb_eArgError, "A delay network buffer is too small for this interpolation mode");
		}
		off[j] = NUM2LONG(rb_ary_entry(offsets, j));

		in_values[j] = rb_ary_entry(inputs, j);
		in[j] = NULL;
		if (RTEST(in_values[j])) {
			ensure_sfloat(&in_values[j]);
			if ((size_t)RNARRAY_SHAPE(in_values[j])[0] < count) {
				rb_raise(rb_eArgError, "Delay network inputs must be at least as long as the block");
			}
			in[j] = (const float *)(nary_get_pointer_for_read(in_values[j]) + nary_get_offset(in_values[j]));
		}
	}

	long line_of[NETWORK_MAX];
	float *out[NETWORK_MAX];
	double max[NETWORK_MAX];
	double prev[NETWORK_MAX];
	_Bool have_prev[NETWORK_MAX];
	_Bool moving[NETWORK_MAX];
	struct control_input dctl[NETWORK_MAX];
	VALUE delay_values[NETWORK_MAX];
	for (long t = 0; t < taps; t++) {
		line_of[t] = NUM2LONG(rb_ary_entry(tap_lines, t));
		if (line_of[t] < 0 || line_of[t] >= lines) {
			rb_raise(rb_eArgError, "Delay network tap %ld reads line %ld of %ld", t, line_of[t], lines);
		}
		VALUE o = rb_ary_entry(outs, t);
		if (CLASS_OF(o) != numo_cSFloat || RNARRAY_NDIM(o) != 1 || !RTEST(nary_check_contiguous(o)) || (size_t)RNARRAY_SHAPE(o)[0] < count) {
			rb_raise(rb_eArgError, "Delay network outputs must be contiguous 1D SFloat NArrays at least as long as the block");
		}
		out[t] = (float *)(nary_get_pointer_for_write(o) + nary_get_offset(o));
		max[t] = cap[line_of[t]] - 1 - margin;

		delay_values[t] = rb_ary_entry(delays, t);
		read_control_input(&delay_values[t], count, "Delay", &dctl[t]);
		moving[t] = dctl[t].f || dctl[t].d || dctl[t].c;

		prev[t] = 0;
		have_prev[t] = 0;
		if (RTEST(states)) {
			VALUE st = rb_ary_entry(states, t);
			if (RTEST(st)) {
				Check_Type(st, T_ARRAY);
				VALUE p = rb_ary_entry(st, 0);
				if (RTEST(p)) {
					prev[t] = NUM2DBL(p);
					have_prev[t] = 1;
				}
			}
		}
	}

	// Tap filters: coefficient and state pointers, section counts (0: none)
	const double *fco[NETWORK_MAX];
	double *fst[NETWORK_MAX];
	long nsec[NETWORK_MAX];
	if (RTEST(filters)) {
		Check_Type(filters, T_ARRAY);
		if (RARRAY_LEN(filters) != taps) {
			rb_raise(rb_eArgError, "A delay network needs one filter entry (or nil) per tap");
		}
	}
	for (long t = 0; t < taps; t++) {
		nsec[t] = 0;
		fco[t] = NULL;
		fst[t] = NULL;
		VALUE e = RTEST(filters) ? rb_ary_entry(filters, t) : Qnil;
		if (!RTEST(e)) {
			continue;
		}
		Check_Type(e, T_ARRAY);
		if (RARRAY_LEN(e) != 2) {
			rb_raise(rb_eArgError, "A delay network tap filter is [coefficients, state]");
		}
		VALUE co = rb_ary_entry(e, 0);
		VALUE st = rb_ary_entry(e, 1);
		if (CLASS_OF(co) != numo_cDFloat || RNARRAY_NDIM(co) != 1 || !RTEST(nary_check_contiguous(co)) ||
				CLASS_OF(st) != numo_cDFloat || RNARRAY_NDIM(st) != 1 || !RTEST(nary_check_contiguous(st))) {
			rb_raise(rb_eArgError, "Delay network tap filter coefficients and states must be contiguous 1D DFloats");
		}
		long nc = (long)RNARRAY_SHAPE(co)[0];
		if (nc == 0 || nc % 5 != 0 || (long)RNARRAY_SHAPE(st)[0] != nc / 5 * 4) {
			rb_raise(rb_eArgError, "Delay network tap filters need 5 coefficients and 4 states per section");
		}
		nsec[t] = nc / 5;
		fco[t] = (const double *)(nary_get_pointer_for_read(co) + nary_get_offset(co));
		fst[t] = (double *)(nary_get_pointer_for_write(st) + nary_get_offset(st));
		mb_finite_state(fst[t], 4 * (size_t)nsec[t]);
	}

	// Gains: an index into gctl per (line, tap), -1 for none
	int gidx[NETWORK_MAX][NETWORK_MAX];
	struct control_input *gctl = ALLOCA_N(struct control_input, lines * taps);
	VALUE gain_values = rb_ary_new_capa(lines * taps); // (keeps cast gains alive)
	int ng = 0;
	for (long j = 0; j < lines; j++) {
		VALUE row = rb_ary_entry(gains, j);
		Check_Type(row, T_ARRAY);
		if (RARRAY_LEN(row) != taps) {
			rb_raise(rb_eArgError, "Each delay network gain row needs one gain per tap");
		}
		for (long t = 0; t < taps; t++) {
			VALUE g = rb_ary_entry(row, t);
			gidx[j][t] = -1;
			if (!RTEST(g)) {
				continue;
			}
			read_control_input(&g, count, "Gain", &gctl[ng]);
			if (gctl[ng].c || cimag(gctl[ng].scalar) != 0) {
				rb_raise(rb_eArgError, "Delay network gains must be real");
			}
			rb_ary_push(gain_values, g);
			gidx[j][t] = ng++;
		}
	}

	double v[NETWORK_MAX];
	for (size_t i = 0; i < count; i++) {
		for (long j = 0; j < lines; j++) {
			w[j] = wrap_index(off[j] + (long)i, cap[j]);
			buf[j][w[j]] = in[j] ? in[j][i] : 0.0f;
		}

		for (long t = 0; t < taps; t++) {
			long j = line_of[t];
			double d = delay_value(&dctl[t], i, max[t]);
			double rate = delay_rate(d, &prev[t], &have_prev[t], moving[t]);
			_Bool whole = d == floor(d) && m != DELAY_SINC;
			v[t] = whole ? (double)buf[j][wrap_index(w[j] - (long)d, cap[j])] : delay_interp_real(buf[j], cap[j], w[j], d, m, &k, rate);
			if (nsec[t]) {
				v[t] = run_tap_filters(fco[t], fst[t], nsec[t], v[t]);
			}
		}

		for (long j = 0; j < lines; j++) {
			double acc = buf[j][w[j]];
			for (long t = 0; t < taps; t++) {
				int g = gidx[j][t];
				if (g >= 0) {
					acc = acc + creal(control_value(&gctl[g], i)) * v[t];
				}
			}
			// (a bad number in the input would come around again)
			buf[j][w[j]] = fabs(acc) <= bound ? acc : mb_finitef((float)bounded_echo(acc, in[j] ? in[j][i] : 0.0, bound));
		}

		for (long t = 0; t < taps; t++) {
			out[t][i] = v[t];
		}
	}

	VALUE result = rb_ary_new_capa(lines);
	for (long j = 0; j < lines; j++) {
		rb_ary_push(result, LONG2NUM(wrap_index(off[j] + (long)count, cap[j])));
	}
	if (RTEST(states)) {
		for (long t = 0; t < taps; t++) {
			VALUE st = rb_ary_entry(states, t);
			if (RTEST(st) && have_prev[t]) {
				rb_ary_store(st, 0, DBL2NUM(prev[t]));
			}
		}
	}

	RB_GC_GUARD(gain_values);
	RB_GC_GUARD(kernel);
	RB_GC_GUARD(filters);
	for (long j = 0; j < lines; j++) {
		RB_GC_GUARD(in_values[j]);
	}
	for (long t = 0; t < taps; t++) {
		RB_GC_GUARD(delay_values[t]);
	}

	return result;
}

// The data of +v+, which must be a contiguous 1D NArray of class +cls+ with
// at least +least+ values.
static void pitch_shift_array_check(VALUE v, VALUE cls, size_t least, const char *name)
{
	if (CLASS_OF(v) != cls || RNARRAY_NDIM(v) != 1 || !RTEST(nary_check_contiguous(v)) || RNARRAY_SHAPE(v)[0] < least) {
		rb_raise(rb_eArgError, "The pitch shifter's %s must be a contiguous 1D %s of at least %zu values", name, rb_class2name(cls), least);
	}
}
static void *pitch_shift_array(VALUE v, VALUE cls, size_t least, const char *name)
{
	pitch_shift_array_check(v, cls, least, name);
	return nary_get_pointer_for_write(v) + nary_get_offset(v);
}

// The mask of a ring of +length+ samples in all over +channels+ channels.
static long pitch_shift_mask(VALUE ring, long channels, const char *name)
{
	long each = (long)RNARRAY_SIZE(ring) / channels;
	if (each < 2 || (each & (each - 1)) != 0 || each * channels != (long)RNARRAY_SIZE(ring)) {
		rb_raise(rb_eArgError, "The pitch shifter's %s needs a power of two samples per channel", name);
	}
	return each - 1;
}

// The block's outputs and inputs, one SFloat per channel (a nil input is
// silence, a NULL in +ip+); returns the block's length.  Casts go in +values+,
// for the caller to keep from the GC.
static size_t pitch_shift_blocks(VALUE outs, VALUE ins, long channels, float **op, const float **ip, VALUE *values)
{
	size_t count = 0;
	for (long c = 0; c < channels; c++) {
		VALUE o = rb_ary_entry(outs, c);
		if (c == 0 && rb_obj_is_kind_of(o, numo_cNArray)) {
			count = RNARRAY_SIZE(o);
		}
		op[c] = pitch_shift_array(o, numo_cSFloat, count, "output");
		values[c] = rb_ary_entry(ins, c);
		ip[c] = NULL;
		if (RTEST(values[c])) {
			// (an SFloat is read where it is, without a cast's new object)
			if (CLASS_OF(values[c]) != numo_cSFloat || RNARRAY_NDIM(values[c]) != 1 || !RTEST(nary_check_contiguous(values[c]))) {
				ensure_sfloat(&values[c]);
			}
			if ((size_t)RNARRAY_SHAPE(values[c])[0] < count) {
				rb_raise(rb_eArgError, "Pitch shifter inputs must be at least as long as the block");
			}
			ip[c] = (const float *)(nary_get_pointer_for_read(values[c]) + nary_get_offset(values[c]));
		}
	}
	return count;
}

// How many channels +outs+ and +ins+ have.
static long pitch_shift_channels(VALUE outs, VALUE ins)
{
	Check_Type(outs, T_ARRAY);
	Check_Type(ins, T_ARRAY);
	long channels = RARRAY_LEN(outs);
	if (channels < 1 || channels > MB_PS_MAX_CHANNELS || RARRAY_LEN(ins) != channels) {
		rb_raise(rb_eArgError, "A pitch shifter needs 1..%d channels, each with an input and an output", MB_PS_MAX_CHANNELS);
	}
	return channels;
}

// Checks what the attack detector and the reader need of the state, settings,
// and kernel of +s+, and that the ring holds +reach+ samples.
static void pitch_shift_check(const struct mb_ps *s, double reach)
{
	if (!(s->k.half >= 1 && s->k.max_rate >= 1 && 2 * s->k.half * s->k.max_rate + 2 <= MB_PS_TAPS_MAX) || s->k.table_length < 2) {
		rb_raise(rb_eArgError, "The pitch shifter's sinc kernel is too wide");
	}
	for (int i = 0; i < PS_SETTINGS; i++) {
		if (!isfinite(s->set[i]) || s->set[i] < 0 || s->set[i] > 1e7) {
			rb_raise(rb_eArgError, "The pitch shifter's setting %d is out of range", i);
		}
	}
	const double *set = s->set;
	double pulses = (set[PS_DULL] > set[PS_PULSES] ? set[PS_DULL] : set[PS_PULSES]) + set[PS_ALIKE] + 2 * set[PS_WOBBLE] + set[PS_WATCH] + 8;
	if (!(reach <= (double)s->mask) || !(pulses <= (double)s->mask) || set[PS_GRID] < 1 ||
			set[PS_ALIKE] < 8 || set[PS_ALIKE] > 2 * MB_PS_ALIKE_MAX || set[PS_WOBBLE] > MB_PS_WOBBLE_MAX) {
		rb_raise(rb_eArgError, "The pitch shifter's settings don't fit its rings");
	}
	for (int i = 0; i < PS_STATES; i++) {
		if (!isfinite(s->st[i])) {
			rb_raise(rb_eArgError, "The pitch shifter's state is out of range");
		}
	}
	if (!(s->st[PS_N] >= 0 && s->st[PS_N] < 9e15) || !(s->st[PS_WAITING] >= 0 && s->st[PS_WAITING] <= 3)) {
		rb_raise(rb_eArgError, "The pitch shifter's state is out of range");
	}
}

/*
 * Shifts the pitch of +ins+ (an Array of SFloats, one per channel, or nils
 * for silence) into +outs+ (an Array of SFloats of one length, the block's)
 * by +amount+ semitones, mixed with the input by +mix+ (numbers or per-sample
 * NArrays), with the rings, state, settings, and filter of a
 * GraphNode::PitchShifter (see mb_pitch_shift.h).  Returns how many samples
 * of the block hold sound: all of them until the input ended and played out.
 * MB::Sound::FastDelay.pitch_shift; the Ruby version is
 * GraphNode::PitchShifter::RubyKernel.
 */
static VALUE ruby_pitch_shift(VALUE self, VALUE outs, VALUE ins, VALUE amount, VALUE mix, VALUE ring, VALUE copy, VALUE state, VALUE settings, VALUE fir, VALUE kernel)
{
	long channels = pitch_shift_channels(outs, ins);
	struct mb_ps s;
	s.channels = channels;
	s.x = pitch_shift_array(ring, numo_cSFloat, 2, "ring");
	s.d = pitch_shift_array(copy, numo_cSFloat, 2, "search copy");
	s.st = pitch_shift_array(state, numo_cDFloat, PS_STATES, "state");
	s.set = pitch_shift_array(settings, numo_cDFloat, PS_SETTINGS, "settings");
	s.fir = pitch_shift_array(fir, numo_cDFloat, 1, "filter");
	s.fir_length = (long)RNARRAY_SIZE(fir);
	s.mask = pitch_shift_mask(ring, channels, "ring");
	s.dmask = pitch_shift_mask(copy, channels + 1, "search copy");
	s.decimate = (long)s.set[PS_DECIMATE];
	read_sinc_kernel(kernel, &s.k);
	s.last_amount = 0;
	s.ratio = 1;

	double most = s.set[PS_MAX_DELAY];
	pitch_shift_check(&s, most + s.set[PS_FINE] + s.k.half * s.k.max_rate + 2);
	if (s.decimate < 1 || 2 * s.decimate + 1 > MB_PS_FINE_MAX || most < 1 ||
			s.set[PS_LATE] > most || s.set[PS_WINDOW] < 1 || s.set[PS_WINDOW] > most || s.set[PS_NEAR] > most ||
			s.set[PS_MIN_LAG] < 1 || s.set[PS_MIN_LAG] > s.set[PS_WINDOW] || s.set[PS_MIN_FADE] < 1 ||
			s.set[PS_FINE] < 4 || s.set[PS_REST_TIME] < 1 || s.set[PS_TEMPLATE] < 1 || s.set[PS_TEMPLATE] > 1024 ||
			s.set[PS_LOOK] < 1 || s.set[PS_EARLY] > s.set[PS_WINDOW] || !(most / s.decimate + s.set[PS_LONG] + 2 <= (double)s.dmask) ||
			!(most / s.decimate + s.set[PS_TEMPLATE] + 2 <= (double)s.dmask) || s.fir_length > s.mask) {
		rb_raise(rb_eArgError, "The pitch shifter's settings don't fit its rings");
	}
	if (!(s.st[PS_DELAY] >= 0 && s.st[PS_DELAY] <= most) || !(s.st[PS_OLD] >= 0 && s.st[PS_OLD] <= most)) {
		rb_raise(rb_eArgError, "The pitch shifter's state is out of range");
	}

	float *op[MB_PS_MAX_CHANNELS];
	const float *ip[MB_PS_MAX_CHANNELS];
	VALUE in_values[MB_PS_MAX_CHANNELS];
	size_t count = pitch_shift_blocks(outs, ins, channels, op, ip, in_values);
	struct control_input actl, mctl;
	read_control_input(&amount, count, "Shift", &actl);
	read_control_input(&mix, count, "Mix", &mctl);

	double in[MB_PS_MAX_CHANNELS];
	double out[MB_PS_MAX_CHANNELS];
	size_t valid = count;
	for (size_t i = 0; i < count; i++) {
		for (long c = 0; c < channels; c++) {
			in[c] = ip[c] ? ip[c][i] : 0.0;
		}
		_Bool more = mb_ps_step(&s, in, (float)creal(control_value(&actl, i)), creal(control_value(&mctl, i)), out);
		for (long c = 0; c < channels; c++) {
			op[c][i] = (float)out[c];
		}
		if (!more) {
			valid = i;
			break;
		}
	}

	RB_GC_GUARD(amount);
	RB_GC_GUARD(mix);
	RB_GC_GUARD(kernel);
	for (long c = 0; c < channels; c++) {
		RB_GC_GUARD(in_values[c]);
	}
	return SIZET2NUM(valid);
}

/*
 * Shifts the pitch of +ins+ into +outs+ as ruby_pitch_shift does, through
 * spectra (mb_spectral_shift.h), for a GraphNode::PitchShifter's :spectral and
 * :voice modes: +sums+ are the output rings, +state+ and +settings+ the attack
 * detector's, +spectral_state+ and +spectral_settings+ this kernel's own,
 * +turn+ the phases and spectra kept between frames, +tables+ the windows and
 * the transform's cosines and sines, +work+ a struct with this kernel's room.
 * MB::Sound::FastDelay.spectral_shift; the Ruby version is
 * GraphNode::PitchShifter::SpectralKernel.
 */
static VALUE ruby_spectral_shift(int argc, VALUE *argv, VALUE self)
{
	rb_check_arity(argc, 14, 14);
	VALUE outs = argv[0], ins = argv[1], amount = argv[2], mix = argv[3], kernel = argv[13];
	long channels = pitch_shift_channels(outs, ins);

	struct mb_ss s;
	s.ps.channels = channels;
	s.ps.x = pitch_shift_array(argv[4], numo_cSFloat, 2, "ring");
	s.ps.mask = pitch_shift_mask(argv[4], channels, "ring");
	s.sums = pitch_shift_array(argv[5], numo_cDFloat, 2, "output ring");
	s.smask = pitch_shift_mask(argv[5], channels, "output ring");
	s.ps.st = pitch_shift_array(argv[6], numo_cDFloat, PS_STATES, "state");
	s.ps.set = pitch_shift_array(argv[7], numo_cDFloat, PS_SETTINGS, "settings");
	s.st = pitch_shift_array(argv[8], numo_cDFloat, SS_STATES, "spectral state");
	s.set = pitch_shift_array(argv[9], numo_cDFloat, SS_SETTINGS, "spectral settings");
	s.ps.d = NULL;
	s.ps.fir = NULL;
	s.ps.fir_length = s.ps.dmask = 0;
	s.ps.decimate = 1;
	s.ps.last_amount = 0;
	s.ps.ratio = 1;
	read_sinc_kernel(kernel, &s.ps.k);
	for (int i = 0; i < SS_SETTINGS; i++) {
		if (!(s.set[i] >= 0 && s.set[i] <= 1e6)) {
			rb_raise(rb_eArgError, "The pitch shifter's spectral setting %d is out of range", i);
		}
	}
	for (int i = 0; i < SS_STATES; i++) {
		if (!isfinite(s.st[i])) {
			rb_raise(rb_eArgError, "The pitch shifter's spectral state is out of range");
		}
	}
	if (!(s.st[SS_FRAME] >= 0 && s.st[SS_FRAME] < 9e15)) {
		rb_raise(rb_eArgError, "The pitch shifter's spectral state is out of range");
	}
	s.size = (long)s.set[SS_SIZE];
	s.reach = (long)s.set[SS_REACH];
	s.hop = (long)s.set[SS_HOP];
	s.bins = s.size / 2 + 1;
	s.spread = (long)s.set[SS_SPREAD];
	s.late = s.reach + s.spread;
	if (s.size < 16 || (s.size & (s.size - 1)) != 0 || s.reach < 4 || s.reach > s.size || s.hop < 1 || s.reach % s.hop != 0 || s.reach >= s.smask ||
			s.spread < 3 || s.spread % 3 != 0 || s.spread >= s.hop) {
		rb_raise(rb_eArgError, "The pitch shifter's frames don't fit its rings");
	}
	s.overlap = s.reach / s.hop;
	// (how far back the input itself is read: before an attack going up, after
	// one going down, and the frames)
	double back = (double)s.late + 3.0 * s.set[SS_PRE] + s.set[SS_POST] + s.ps.k.half * s.ps.k.max_rate + 2;
	pitch_shift_check(&s.ps, back > (double)(s.size + s.spread) ? back : (double)(s.size + s.spread));
	s.turn = pitch_shift_array(argv[10], numo_cDFloat, mb_ss_turn_size(s.size, channels), "phases");
	pitch_shift_array_check(argv[11], numo_cDFloat, 3 * s.size + s.reach, "tables");
	s.weight = (const double *)(nary_get_pointer_for_read(argv[11]) + nary_get_offset(argv[11]));
	s.play = s.weight + s.size;
	s.cos_table = s.play + s.reach;
	s.sin_table = s.cos_table + s.size;
	// (in a struct: the room is C's own, nothing for check mode to compare)
	Check_Type(argv[12], T_STRUCT);
	s.work = pitch_shift_array(rb_struct_aref(argv[12], INT2FIX(0)), numo_cDFloat, mb_ss_work_size(s.size, channels), "scratch room");
	const double *at = mb_ss_rooms(&s).at;
	if (!(at[SS_START] >= 0 && at[SS_START] <= (double)s.bins) || !(at[SS_PEAK] >= 0 && at[SS_PEAK] <= (double)s.bins)) {
		rb_raise(rb_eArgError, "The pitch shifter's scratch room is out of range");
	}

	float *op[MB_PS_MAX_CHANNELS];
	const float *ip[MB_PS_MAX_CHANNELS];
	VALUE in_values[MB_PS_MAX_CHANNELS];
	size_t count = pitch_shift_blocks(outs, ins, channels, op, ip, in_values);
	struct control_input actl, mctl;
	read_control_input(&amount, count, "Shift", &actl);
	read_control_input(&mix, count, "Mix", &mctl);

	double in[MB_PS_MAX_CHANNELS];
	double out[MB_PS_MAX_CHANNELS];
	size_t valid = count;
	for (size_t i = 0; i < count; i++) {
		for (long c = 0; c < channels; c++) {
			in[c] = ip[c] ? ip[c][i] : 0.0;
		}
		_Bool more = mb_ss_step(&s, in, (float)creal(control_value(&actl, i)), creal(control_value(&mctl, i)), out);
		for (long c = 0; c < channels; c++) {
			op[c][i] = (float)out[c];
		}
		if (!more) {
			valid = i;
			break;
		}
	}

	RB_GC_GUARD(amount);
	RB_GC_GUARD(mix);
	RB_GC_GUARD(kernel);
	for (long c = 0; c < channels; c++) {
		RB_GC_GUARD(in_values[c]);
	}
	return SIZET2NUM(valid);
}

void Init_fast_delay(void)
{
	VALUE mb = rb_define_module("MB");
	VALUE sound = rb_define_module_under(mb, "Sound");
	VALUE fast_delay = rb_define_module_under(sound, "FastDelay");

	rb_define_module_function(fast_delay, "read", ruby_delay_read, 7);
	rb_define_module_function(fast_delay, "network", ruby_delay_network, 13);
	rb_define_module_function(fast_delay, "pitch_shift", ruby_pitch_shift, 10);
	rb_define_module_function(fast_delay, "spectral_shift", ruby_spectral_shift, -1);
}
