/*
 * The single-sideband frequency shifter of FastFilter.freq_shift
 * (GraphNode::FrequencyShifter; see the description in fast_filter.c),
 * shared by fast_filter.c and fast_loop.c (the shifter inside feedback
 * loops, freq-shift-2) so both run the same operations.  Its network,
 * mb_hilbert_step, is the envelope follower's too (FastDynamics.follower,
 * detector: :hilbert).  Ruby mirror:
 * MB::Sound::GraphNode::FrequencyShifter.process_ruby.  Built with
 * -ffp-contract=off in every extension.
 *
 * Two chains of first-order allpasses (Filter::HilbertIIR's network) give
 * I and Q, 90 degrees apart; the output is (1 - mix) x + mix (I cos - Q sin)
 * at the oscillator's phase, which then advances by sign * hz / rate and
 * wraps to 0...1.
 *
 * State (a DFloat of 4 M + 2 values owned by the node): each section's last
 * input and output, cosine chain first ([I x1 (M), I y1 (M), Q x1 (M),
 * Q y1 (M)]), then the phase in cycles and the samples since the last flush
 * grid point (MB_FLUSH_GRID in mb_svf.h).
 */
#ifndef MB_FREQ_SHIFT_H
#define MB_FREQ_SHIFT_H

#include <math.h>

#include "mb_svf.h"

// Most allpass sections per chain
#define MB_FREQ_SHIFT_MAX_SECTIONS 16

// One sample +xi+ through the phase difference network: +bc+ and +bs+ are
// the cosine and sine chains' coefficients (+sections+ each), +st+ their
// 4 * +sections+ states (see above).  Gives I and Q in +re+ and +im+.
static inline void mb_hilbert_step(const double *bc, const double *bs, double *st, long sections, double xi, double *re, double *im)
{
	double *cx = st;
	double *cy = st + sections;
	double *sx = st + 2 * sections;
	double *sy = st + 3 * sections;

	double u = xi;
	for (long j = 0; j < sections; j++) {
		double y = bc[j] * (cy[j] - u) + cx[j];
		cx[j] = u;
		cy[j] = y;
		u = y;
	}
	*re = u;

	u = xi;
	for (long j = 0; j < sections; j++) {
		double y = bs[j] * (sy[j] - u) + sx[j];
		sx[j] = u;
		sy[j] = y;
		u = y;
	}
	*im = u;
}

struct mb_freq_shift {
	const double *bc, *bs; // the cosine and sine chains' coefficients
	double *st;            // the state (see above), read and written in place
	long sections;
	double phase, step;
	long fk;
};

// Opens shifter state +state+ (4 * +sections+ + 2 doubles) with
// coefficients +coeffs+ (2 * +sections+: the cosine chain's, then the sine
// chain's), direction +sign+ (1 or -1), and sample rate +rate+.
static inline void mb_freq_shift_open(struct mb_freq_shift *s, const double *coeffs, double *state, long sections, double sign, double rate)
{
	s->bc = coeffs;
	s->bs = coeffs + sections;
	s->st = state;
	s->sections = sections;

	double phase = state[4 * sections];
	if (!(phase >= 0.0 && phase < 1.0)) {
		phase = 0.0;
	}
	s->phase = phase;

	long fk = 0;
	double fkd = state[4 * sections + 1];
	if (fkd >= 0 && fkd < MB_FLUSH_GRID) {
		fk = (long)fkd;
	}
	s->fk = fk;
	s->step = sign / rate;
}

// One sample: input +xi+, shift +f+ Hz (NaN reads as 0), mix +m+.  Returns
// the output in double (callers round it to float).
static inline double mb_freq_shift_step(struct mb_freq_shift *s, double xi, double f, double m)
{
	long sections = s->sections;
	double re, im;
	mb_hilbert_step(s->bc, s->bs, s->st, sections, xi, &re, &im);

	double two_pi = 2.0 * M_PI;
	double angle = two_pi * s->phase;
	double w = re * cos(angle) - im * sin(angle);
	double out = (1.0 - m) * xi + m * w;

	if (isnan(f)) {
		f = 0.0;
	}
	double phase = s->phase + f * s->step;
	phase = phase - floor(phase);
	if (!(phase >= 0.0 && phase < 1.0)) {
		// (phase - floor(phase) rounds to 1.0 just below an integer; an
		// infinite frequency gives NaN)
		phase = 0.0;
	}
	s->phase = phase;

	if (++s->fk >= MB_FLUSH_GRID) {
		s->fk = 0;
		for (long j = 0; j < 4 * sections; j++) {
			mb_flush_value(&s->st[j]);
		}
	}

	return out;
}

// Stores the phase and flush count back into the state.
static inline void mb_freq_shift_close(struct mb_freq_shift *s)
{
	s->st[4 * s->sections] = s->phase;
	s->st[4 * s->sections + 1] = (double)s->fk;
}

#endif
