/*
 * The spliced pitch shifter of FastDelay.pitch_shift (GraphNode::PitchShifter;
 * see the class for what it does and why).  Ruby mirror, the same double
 * operations in the same order: GraphNode::PitchShifter::RubyKernel.
 *
 * One delay tap reads the input at the speed of the shift.  Where it runs out
 * of input (shifting up) or falls a window behind (down), it jumps by the lag
 * whose waveform matches best and crossfades there.  At an attack it jumps so
 * the attack plays MB_PS_LATE after it came in, at any shift.  Every channel
 * jumps together.
 *
 * The step takes one sample of every channel at a time, so it gives the same
 * samples at any buffer size (and could run inside a feedback loop).
 */
#ifndef MB_PITCH_SHIFT_H
#define MB_PITCH_SHIFT_H

#include <math.h>
#include <stdint.h>

#include "mb_delay_interp.h"

#if defined(__clang__)
#define MB_PS_NO_CONTRACT _Pragma("clang fp contract(off)")
#else
#define MB_PS_NO_CONTRACT
#endif

#define MB_PS_MAX_CHANNELS 64

// The most decimated samples a search reads (its window plus its template),
// and the most lags the full-rate refinement compares
#define MB_PS_SEARCH_MAX 2048
#define MB_PS_FINE_MAX 64

// The most input samples one read weighs (the sinc at its widest)
#define MB_PS_TAPS_MAX 104

// The state (a DFloat owned by the node): PitchShifter::STATE names these.
enum mb_ps_state {
	PS_N,       // samples taken in
	PS_DELAY,   // the tap's delay in samples
	PS_OLD,     // the tap being faded out
	PS_FADE,    // how far the crossfade is (0..1; 1 when there is none)
	PS_FADE_INC, // its speed, per sample
	PS_RHO,     // how alike the two taps are (0..1)
	PS_WIDE,    // the attack detector: the level now (a mean square), its
	PS_WIDE_TOP, // highest in this stretch of the detector's grid and in
	PS_WIDE_LAST, // the one before, and what it has been (falling away)
	PS_WIDE_HELD,
	PS_HIGH,    // the same for the slope, which hears a hat over a bass drum
	PS_HIGH_TOP,
	PS_HIGH_LAST,
	PS_HIGH_HELD,
	PS_SINCE,   // samples since the last attack
	PS_PENDING, // 1 while an attack waits for a crossfade to finish
	PS_ATTACK,  // the last attack's sample number (-1: none)
	PS_REST,    // samples the shift has been exactly 0
	PS_LOUD,    // the last sample number that wasn't silent (-1: none)
	PS_END,     // the number of input samples, once the input ended (-1 before)
	PS_JUMPS,   // jumps made (for tests and measurements)
	PS_ATTACKS, // attacks seen
	PS_STATES
};

// The settings (a DFloat from Ruby): PitchShifter::SETTINGS names these.
enum mb_ps_settings {
	PS_WINDOW,    // the longest jump, samples
	PS_LATE,      // how late an attack plays, whole samples
	PS_XFADE,     // the crossfade, samples
	PS_MIN_LAG,   // the shortest jump, samples
	PS_MIN_FADE,  // the shortest crossfade, samples
	PS_DECIMATE,  // input samples per sample of the search's copy
	PS_TEMPLATE,  // samples of that copy a search compares
	PS_FINE,      // input samples the refinement compares
	PS_LEVEL_COEFF, // the attack detector's level, a one-pole coefficient
	PS_GRID,      // its grid, samples
	PS_FALL,      // what is left of a held level after one stretch
	PS_NEAR,      // how far from its time a light attack may play, samples
	PS_HOLDOFF,   // samples between attacks
	PS_PRE,       // samples an attack may have begun before it was seen
	PS_REST_TIME, // samples at 0 before the tap goes home
	PS_REST_MAX,  // samples at 0 after which it goes home whatever matches
	PS_HOME_FADE, // the crossfade going home
	PS_MAX_DELAY, // the longest delay the rings hold
	PS_QUIET,     // the smallest magnitude that isn't silent
	PS_SETTINGS
};

struct mb_ps {
	double *st;
	const double *set;
	float *x;          // input rings, one after another (+channels+ of mask + 1)
	float *d;          // their lowpassed and decimated copies
	const double *fir; // the decimator's lowpass
	long fir_length;
	long mask, dmask;
	long channels;
	long decimate;
	struct sinc_kernel k;
	double last_amount, ratio; // (2^(amount / 12) is only worked out when it changes)
};

// The input ring +x+ at +d+ samples before sample number +base+, read at
// +rate+ times the speed: mb_delay_interp.h's windowed sinc (the same table
// and weights), without a division per tap (this ring is a power of two).
static inline double mb_ps_read(const float *x, long mask, long base, double d, double rate, const struct sinc_kernel *k)
{
	MB_PS_NO_CONTRACT
	double dmin = floor(d);
	if (d == dmin && rate <= 1) {
		return x[(base - (long)dmin) & mask];
	}

	double fc = rate > 1 ? 1.0 / (rate < k->max_rate ? rate : k->max_rate) : 1.0;
	double support = k->half / fc;
	long kmin = (long)ceil(d - support);
	long kmax = (long)floor(d + support);
	long taps = kmax - kmin + 1;
	if (taps > MB_PS_TAPS_MAX) {
		taps = MB_PS_TAPS_MAX;
	}

	// (loops of one thing each, which compilers make vectors of)
	double u[MB_PS_TAPS_MAX + 3], lo[MB_PS_TAPS_MAX + 3], hi[MB_PS_TAPS_MAX + 3], v[MB_PS_TAPS_MAX + 3];
	int32_t j[MB_PS_TAPS_MAX + 3];
	double scale = fc * k->resolution;
	double first = (double)kmin - d;
	for (int32_t i = 0; i < taps; i++) {
		u[i] = fabs((double)i + first) * scale;
		j[i] = (int32_t)u[i];
		u[i] -= (double)j[i];
	}
	int32_t last = (int32_t)k->table_length - 2;
	const double *table = k->table;
	for (long i = 0; i < taps; i++) {
		int32_t at = j[i] < last ? j[i] : last;
		lo[i] = table[at];
		hi[i] = table[at + 1];
	}
	long newest = base - kmin;
	for (long i = 0; i < taps; i++) {
		long at = newest - i;
		v[i] = x[(at < base ? at : base) & mask];
	}
	for (long i = taps; i & 3; i++) {
		u[i] = lo[i] = hi[i] = v[i] = 0;
	}

	// Four interleaved sums (the mirror adds in the same order)
	double sum[4] = { 0, 0, 0, 0 };
	double wsum[4] = { 0, 0, 0, 0 };
	for (long i = 0; i < taps; i += 4) {
		for (long q = 0; q < 4; q++) {
			double w = lo[i + q] + (hi[i + q] - lo[i + q]) * u[i + q];
			sum[q] += w * v[i + q];
			wsum[q] += w;
		}
	}
	double total = wsum[0] + wsum[1] + wsum[2] + wsum[3];
	return total != 0 ? (sum[0] + sum[1] + sum[2] + sum[3]) / total : 0;
}

// The least delay a tap reading at +rate+ can have without needing samples
// that haven't come in.
static inline double mb_ps_guard(const struct mb_ps *s, double rate)
{
	return ceil(s->k.half * (rate > 1 ? rate : 1.0)) + 1.0;
}

// The crossfade's length at +rate+: shorter for big shifts up, so it never
// needs more than half a crossfade of input in hand.
static inline double mb_ps_fade_length(const struct mb_ps *s, double rate)
{
	double over = 2.0 * (rate - 1.0);
	return over > 1.0 ? s->set[PS_XFADE] / over : s->set[PS_XFADE];
}

// How alike the input is just before sample numbers +p+ and +q+, over the
// refinement's length and every channel: 1 the same, 0 unrelated.  Four
// interleaved sums each (vectors, and the same order in the mirror).
static double mb_ps_likeness(const struct mb_ps *s, long p, long q)
{
	MB_PS_NO_CONTRACT
	long n = (long)s->set[PS_FINE];
	double cross = 0, ep = 0, eq = 0;
	for (long c = 0; c < s->channels; c++) {
		const float *x = s->x + c * (s->mask + 1);
		double a[4] = { 0, 0, 0, 0 }, b[4] = { 0, 0, 0, 0 }, g[4] = { 0, 0, 0, 0 };
		for (long i = 0; i + 4 <= n; i += 4) {
			for (long j = 0; j < 4; j++) {
				double u = x[(p - i - j) & s->mask];
				double v = x[(q - i - j) & s->mask];
				a[j] += u * v;
				b[j] += u * u;
				g[j] += v * v;
			}
		}
		cross += a[0] + a[1] + a[2] + a[3];
		ep += b[0] + b[1] + b[2] + b[3];
		eq += g[0] + g[1] + g[2] + g[3];
	}
	double e = ep * eq;
	return e > 0 ? cross / sqrt(e) : 0;
}

// The jump from the tap at delay +delay+ to the best match between +lo+ and
// +hi+ samples back (+dir+ -1) or on (1), in samples; *rho gets how alike
// the two places are.  First on the decimated copy in whole numbers (exact
// sums, so the mirror picks the same lag), then at the full rate.
static double mb_ps_search(const struct mb_ps *s, double delay, double lo, double hi, int dir, double *rho)
{
	MB_PS_NO_CONTRACT
	long now = (long)s->st[PS_N] - 1;
	long dec = s->decimate;
	long pos = now - (long)delay;
	long c = pos / dec;
	long m = (long)s->set[PS_TEMPLATE];
	long l0 = (long)ceil(lo / (double)dec);
	long l1 = (long)floor(hi / (double)dec);
	if (l1 < l0) {
		l1 = l0;
	}
	if (m + l1 > MB_PS_SEARCH_MAX) {
		l1 = MB_PS_SEARCH_MAX - m;
	}
	long span = m + l1; // samples from the newest to the oldest one read
	long newest = dir < 0 ? c : c + l1;

	float top = 0;
	for (long ch = 0; ch < s->channels; ch++) {
		const float *d = s->d + ch * (s->dmask + 1);
		for (long i = 0; i < span; i++) {
			float v = fabsf(d[(newest - i) & s->dmask]);
			top = v > top ? v : top;
		}
	}
	if (!(top > 1e-6f)) {
		*rho = 1;
		return (double)(l1 * dec);
	}

	double scale = 1023.0 / (double)top;
	int64_t cross[MB_PS_SEARCH_MAX];
	int64_t energy[MB_PS_SEARCH_MAX];
	for (long l = l0; l <= l1; l++) {
		cross[l] = 0;
		energy[l] = 0;
	}
	int64_t e0 = 0;
	for (long ch = 0; ch < s->channels; ch++) {
		const float *d = s->d + ch * (s->dmask + 1);
		int16_t v[MB_PS_SEARCH_MAX]; // newest first
		for (long i = 0; i < span; i++) {
			v[i] = (int16_t)floor((double)d[(newest - i) & s->dmask] * scale + 0.5);
		}
		const int16_t *t = v + (dir < 0 ? 0 : l1);
		int32_t et = 0;
		for (long i = 0; i < m; i++) {
			et += (int32_t)t[i] * t[i];
		}
		e0 += et;
		for (long l = l0; l <= l1; l++) {
			const int16_t *w = v + (dir < 0 ? l : l1 - l);
			int32_t cc = 0, ee = 0;
			for (long i = 0; i < m; i++) {
				cc += (int32_t)t[i] * w[i];
				ee += (int32_t)w[i] * w[i];
			}
			cross[l] += cc;
			energy[l] += ee;
		}
	}

	double best = -1e9;
	long lag = l0;
	for (long l = l0; l <= l1; l++) {
		// (a match in level as well as shape, so a silence after a hit isn't
		// filled with the hit's tail; ties go to the longer jump)
		double both = (double)(e0 + energy[l]) + 1.0;
		double apart = fabs((double)(e0 - energy[l]));
		double z = (2.0 * (double)cross[l] - 0.5 * apart) / both + 0.02 * (double)l / (double)l1;
		if (z > best) {
			best = z;
			lag = l;
		}
	}

	double at = (double)(lag * dec);
	long from = lag * dec - dec;
	if (from < 1) {
		from = 1;
	}
	long to = lag * dec + dec;
	double z[MB_PS_FINE_MAX] = { 0 };
	long count = to - from + 1;
	if (count > MB_PS_FINE_MAX) {
		count = MB_PS_FINE_MAX;
	}
	long bi = 0;
	for (long i = 0; i < count; i++) {
		long q = pos + dir * (from + i);
		z[i] = q <= now ? mb_ps_likeness(s, pos, q) : -1.0;
		if (z[i] > z[bi]) {
			bi = i;
		}
	}
	at = (double)(from + bi);
	*rho = z[bi];
	if (bi > 0 && bi < count - 1) {
		double den = z[bi - 1] - 2.0 * z[bi] + z[bi + 1];
		if (den < -1e-12) {
			double part = 0.5 * (z[bi - 1] - z[bi + 1]) / den;
			if (fabs(part) < 1.0) {
				at += part;
			}
		}
	}
	return at;
}

// The delay within +reach+ samples of +to+ (at least +least+) where the input
// is most like it is at delay +delay+; *rho gets how alike.
static double mb_ps_near(const struct mb_ps *s, double delay, double to, double least, double reach, double *rho)
{
	long now = (long)s->st[PS_N] - 1;
	long p = now - (long)delay;
	double part = delay - floor(delay);
	long from = (long)ceil(to - reach > least ? to - reach : least);
	long end = (long)floor(to + reach);
	long best = (long)to;
	double top = -2;
	for (long q = from; q <= end; q += s->decimate) {
		double z = mb_ps_likeness(s, p, now - q);
		if (z > top) {
			top = z;
			best = q;
		}
	}
	long middle = best;
	for (long q = middle - s->decimate + 1; q < middle + s->decimate; q++) {
		if (q < from || q > end) {
			continue;
		}
		double z = mb_ps_likeness(s, p, now - q);
		if (z > top) {
			top = z;
			best = q;
		}
	}
	*rho = top;
	return (double)best + part;
}

// Starts a crossfade over +length+ samples from the tap to one at +delay+.
static inline void mb_ps_jump(struct mb_ps *s, double delay, double rho, double length)
{
	double *st = s->st;
	st[PS_OLD] = st[PS_DELAY];
	st[PS_DELAY] = delay;
	st[PS_RHO] = rho < 0 ? 0 : (rho > 1 ? 1 : rho);
	st[PS_FADE] = 0;
	st[PS_FADE_INC] = 1.0 / (length > s->set[PS_MIN_FADE] ? length : s->set[PS_MIN_FADE]);
	st[PS_JUMPS] += 1;
}

// Decides whether the tap jumps before this sample is read (no crossfade is
// running), at speed +r+.
static void mb_ps_decide(struct mb_ps *s, double r)
{
	MB_PS_NO_CONTRACT
	double *st = s->st;
	const double *set = s->set;
	double now = st[PS_N] - 1.0;
	double dly = st[PS_DELAY];
	double late = set[PS_LATE];
	double rho = 0;

	if (st[PS_PENDING] != 0) {
		st[PS_PENDING] = 0;
		double gone = now - st[PS_ATTACK];
		if (gone < late) {
			// The attack plays +late+ after it came in
			double to = gone + r * (late - gone);
			double guard = mb_ps_guard(s, r);
			if (to < guard) {
				to = guard;
			}
			if (st[PS_WIDE] <= 2.0 * st[PS_WIDE_HELD] && r != 1) {
				// (a light one over a louder sound, a hat over a bass drum:
				// close by, where the louder sound matches)
				to = mb_ps_near(s, dly, to, guard, set[PS_NEAR] * r, &rho);
			} else {
				rho = mb_ps_likeness(s, (long)now - (long)dly, (long)now - (long)to);
			}
			if (fabs(to - dly) >= 1.0 || (r == 1 && to != dly)) {
				mb_ps_jump(s, to, rho, set[PS_XFADE]);
			}
			return;
		}
	}

	if (st[PS_REST] > 0) {
		// Resting at 0: home, where the output is the input +late+ later
		if (dly != late && st[PS_REST] >= set[PS_REST_TIME]) {
			_Bool must = st[PS_REST] >= set[PS_REST_MAX];
			if (must || fmod(st[PS_REST], set[PS_REST_TIME]) == 0) {
				rho = mb_ps_likeness(s, (long)now - (long)dly, (long)now - (long)late);
				if (must || rho > 0.5) {
					mb_ps_jump(s, late, rho, set[PS_HOME_FADE]);
				}
			}
		}
		return;
	}

	double attack = st[PS_ATTACK];
	double pos = now - dly;
	if (r > 1) {
		double length = mb_ps_fade_length(s, r);
		if (dly <= mb_ps_guard(s, r) + (r - 1.0) * length) {
			// Back, but never to before an attack that has played
			double hi = set[PS_WINDOW];
			if (attack >= 0 && pos > attack && pos - attack - set[PS_PRE] < hi) {
				hi = pos - attack - set[PS_PRE];
			}
			if (hi < set[PS_MIN_LAG]) {
				hi = set[PS_MIN_LAG];
			}
			double lag = mb_ps_search(s, dly, set[PS_MIN_LAG], hi, -1, &rho);
			double most = 0.7 * lag / (r - 1.0);
			mb_ps_jump(s, dly + lag, rho, length < most ? length : most);
		}
	} else if (r < 1 && dly >= set[PS_WINDOW] + mb_ps_guard(s, r)) {
		// On, but never past an attack that hasn't played
		double hi = dly - mb_ps_guard(s, r);
		if (hi > set[PS_WINDOW]) {
			hi = set[PS_WINDOW];
		}
		if (attack > pos && attack - pos - set[PS_PRE] < hi) {
			hi = attack - pos - set[PS_PRE];
		}
		if (hi >= set[PS_MIN_LAG]) {
			double lag = mb_ps_search(s, dly, set[PS_MIN_LAG], hi, 1, &rho);
			mb_ps_jump(s, dly - lag, rho, set[PS_XFADE]);
		}
	}
}

// Follows one level of the attack detector (+l+: the level, its highest in
// this stretch, in the last one, and the held level) with +e+; true where it
// is an attack.
static inline _Bool mb_ps_rise(double *l, double e, double coeff)
{
	l[0] += (e - l[0]) * coeff;
	if (l[0] < 1e-30) {
		l[0] = 0;
	}
	if (l[0] > l[1]) {
		l[1] = l[0];
	}
	return l[0] > 4.0 * l[3] + 1e-7;
}

// The start of a new stretch: what the level was falls by +fall+.
static inline void mb_ps_hold(double *l, double fall)
{
	double held = l[3] * fall;
	l[3] = l[2] > held ? l[2] : held;
	if (l[3] < 1e-30) {
		l[3] = 0;
	}
	l[2] = l[1];
	l[1] = 0;
}

// One sample of every channel: +in+ (one value per channel; ignored once the
// input ended), the shift in semitones, and the mix; +out+ gets one value per
// channel.  Returns false once everything that came in has played.
static inline _Bool mb_ps_step(struct mb_ps *s, const double *in, double amount, double mix, double *out)
{
	MB_PS_NO_CONTRACT
	double *st = s->st;
	const double *set = s->set;
	long n = (long)st[PS_N];
	_Bool ended = st[PS_END] >= 0;
	double e = 0, eh = 0;
	_Bool loud = 0;
	for (long c = 0; c < s->channels; c++) {
		double v = ended ? 0.0 : in[c];
		if (!isfinite(v)) {
			v = 0;
		}
		float *x = s->x + c * (s->mask + 1);
		double h = v - (double)x[(n - 1) & s->mask];
		x[n & s->mask] = (float)v;
		e += v * v;
		eh += h * h;
		loud = loud || fabs(v) >= set[PS_QUIET];
	}
	if (n % s->decimate == 0) {
		for (long c = 0; c < s->channels; c++) {
			const float *x = s->x + c * (s->mask + 1);
			double sum = 0;
			for (long j = 0; j < s->fir_length; j++) {
				sum += s->fir[j] * (double)x[(n - j) & s->mask];
			}
			s->d[c * (s->dmask + 1) + ((n / s->decimate) & s->dmask)] = (float)sum;
		}
	}
	if (loud) {
		st[PS_LOUD] = (double)n;
	}
	st[PS_N] = (double)(n + 1);

	if (amount != s->last_amount) {
		s->last_amount = amount;
		double a = isnan(amount) ? 0.0 : (amount > 24.0 ? 24.0 : (amount < -24.0 ? -24.0 : amount));
		s->ratio = a == 0 ? 1.0 : pow(2.0, a / 12.0);
	}
	double r = s->ratio;
	st[PS_REST] = r == 1 ? st[PS_REST] + 1.0 : 0.0;

	// An attack: the level, or the slope's, over four times (6 dB) what it
	// was a grid stretch ago or more.  What it was is held and falls away, so
	// the pulses of a low saw are one sound and the hits of a roll are many.
	_Bool wide = mb_ps_rise(st + PS_WIDE, e, set[PS_LEVEL_COEFF]);
	_Bool high = mb_ps_rise(st + PS_HIGH, eh, set[PS_LEVEL_COEFF]);
	if (n % (long)set[PS_GRID] == 0) {
		mb_ps_hold(st + PS_WIDE, set[PS_FALL]);
		mb_ps_hold(st + PS_HIGH, set[PS_FALL]);
	}
	st[PS_SINCE] += 1.0;
	if ((wide || high) && st[PS_SINCE] >= set[PS_HOLDOFF]) {
		st[PS_SINCE] = 0;
		st[PS_PENDING] = 1;
		st[PS_ATTACK] = (double)n;
		st[PS_ATTACKS] += 1.0;
	}

	// The taps move, and jump
	double guard = mb_ps_guard(s, r);
	double step = r - 1.0;
	st[PS_DELAY] -= step;
	if (st[PS_FADE] < 1) {
		st[PS_OLD] -= step;
	} else if (!ended) {
		mb_ps_decide(s, r);
	}
	if (r > 1 && st[PS_DELAY] < guard) {
		st[PS_DELAY] = guard;
	}
	if (st[PS_DELAY] > set[PS_MAX_DELAY]) {
		st[PS_DELAY] = set[PS_MAX_DELAY];
	}

	double a = 0, b = 1;
	_Bool fading = st[PS_FADE] < 1;
	if (fading) {
		if (r > 1 && st[PS_OLD] < guard) {
			st[PS_OLD] = guard;
		}
		if (st[PS_OLD] > set[PS_MAX_DELAY]) {
			st[PS_OLD] = set[PS_MAX_DELAY];
		}
		// Faster if the old tap would run out of input first, or reach an
		// attack only the new one should play, or an attack waits
		double left = 1.0 - st[PS_FADE];
		double fastest = 1.0 / set[PS_MIN_FADE];
		double inc = st[PS_FADE_INC];
		if (r > 1) {
			double room = st[PS_OLD] - guard;
			if (inc * room < left * step) {
				inc = room > 0 ? left * step / room : fastest;
			}
		}
		double before = st[PS_ATTACK] - set[PS_PRE] - ((double)n - st[PS_OLD]);
		if (before > -set[PS_PRE] && st[PS_ATTACK] >= 0 && inc * before < left * r) {
			inc = before > 0 ? left * r / before : fastest;
		}
		if (inc > fastest || st[PS_PENDING] != 0) {
			inc = fastest;
		}
		double t = st[PS_FADE] + inc;
		st[PS_FADE] = t < 1 ? t : 1.0;
		t = st[PS_FADE];
		b = t * t * (3.0 - 2.0 * t);
		a = 1.0 - b;
		double g = 1.0 / sqrt(a * a + b * b + 2.0 * st[PS_RHO] * a * b);
		a *= g;
		b *= g;
	}

	double m = mix >= 0 ? (mix <= 1 ? mix : 1.0) : 0.0;
	for (long c = 0; c < s->channels; c++) {
		const float *x = s->x + c * (s->mask + 1);
		double v = mb_ps_read(x, s->mask, n, st[PS_DELAY], r, &s->k);
		if (fading) {
			v = b * v + a * mb_ps_read(x, s->mask, n, st[PS_OLD], r, &s->k);
		}
		if (m < 1) {
			v = (1.0 - m) * (double)x[(n - (long)set[PS_LATE]) & s->mask] + m * v;
		}
		out[c] = v;
	}

	if (ended) {
		double far = st[PS_DELAY] > set[PS_LATE] ? st[PS_DELAY] : set[PS_LATE];
		if (fading && st[PS_OLD] > far) {
			far = st[PS_OLD];
		}
		// (a shifted tap's sinc still reads the end a few samples on)
		return (double)n - far < st[PS_END] + (r == 1 ? 0.0 : guard);
	}
	return 1;
}

#endif
