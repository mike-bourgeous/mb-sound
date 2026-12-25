/*
 * The spliced pitch shifter of FastDelay.pitch_shift (GraphNode::PitchShifter;
 * see the class for what it does and why).  Ruby mirror, the same double
 * operations in the same order: GraphNode::PitchShifter::RubyKernel.
 *
 * One delay tap reads the input at the speed of the shift.  Where it runs out
 * of input (shifting up) or falls a window behind (down), it jumps by the lag
 * whose waveform matches best and crossfades there.  Just before an attack is
 * due (PS_LATE after it came in, at any shift) it jumps to where the attack
 * then plays on time, and until then it keeps clear of it.  Every channel
 * jumps together.
 *
 * The step takes one sample of every channel at a time, so it gives the same
 * samples at any buffer size (and could run inside a feedback loop).
 */
#ifndef MB_PITCH_SHIFT_H
#define MB_PITCH_SHIFT_H

#include <math.h>
#include <stdint.h>
#include <stdlib.h>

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
#define MB_PS_FINE_MAX 72

// The most input samples one read weighs (the sinc at its widest)
#define MB_PS_TAPS_MAX 104
// How much a different amount of edge counts against a match
#define MB_PS_EDGE 0.3

// How alike the two ends of a jump must be to take it early: when the tap could
// still go on for PS_EARLY, and when it is about to run out; how many looks
// there are in between at most; and how alike the longer stretch before them.
#define MB_PS_TAKE 0.98
#define MB_PS_TAKE_LAST 0.93
#define MB_PS_LOOKS 16.0
#define MB_PS_LONG_ALIKE 0.8

// How much alike (in shape and level) two pulses of one tone are at least
#define MB_PS_SAME 0.75

// How much alike in shape alone a rise and the attack just before it are when
// both are pulses of one note swelling in
#define MB_PS_SWELL 0.65

// The most slopes a pulse is compared over, and the most lags either way
#define MB_PS_ALIKE_MAX 640
#define MB_PS_WOBBLE_MAX 1408

// How many rises the attack detector remembers
#define PS_RISE_COUNT 12

// The state (a DFloat owned by the node): PitchShifter::STATE names these.
enum mb_ps_state {
	PS_N,       // samples taken in
	PS_DELAY,   // the tap's delay in samples
	PS_OLD,     // the tap being faded out
	PS_FADE,    // how far the crossfade is (0..1; 1 when there is none)
	PS_FADE_INC, // its speed, per sample
	PS_RHO,     // how alike the two taps are (0..1)
	PS_EDGE,    // the slope's energy since the last sample of the search's copy
	PS_WIDE,    // the attack detector: the level now (a mean square), then
	PS_WIDE_TOPS, // its highest in this stretch of the grid and in the five before
	PS_HIGH = PS_WIDE_TOPS + 6, // the same for the slope's level, which
	PS_HIGH_TOPS, // hears a hat over a bass drum
	PS_HIGH_HELD = PS_HIGH_TOPS + 6, // the slope's level held, falling away slowly
	PS_SEEN = PS_HIGH_HELD + 1, // a rise being watched (-1: none)
	PS_BEFORE,  // the level before it
	PS_STEEP,   // and whether it is steep enough for an attack: 2 in level, 1 in slope
	PS_LEAPT,   // 1 while the level or the slope is that steep
	PS_RISES, // the last rises' sample numbers, newest first (-1: none)
	PS_ATTACK = PS_RISES + PS_RISE_COUNT, // the last four attacks' (rises that aren't a tone's pulses)
	PS_LIGHT = PS_ATTACK + 4, // 1 for each that hardly moved the level
	PS_WAITING = PS_LIGHT + 4, // how many of them haven't played yet
	PS_PLACED,  // 1 once the next one to play has its place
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
	PS_FALL,      // what is left of the held slope after one stretch of it
	PS_APART,     // the least samples between two rises
	PS_ONE,       // and between two attacks of one shape: a rise sooner is a note swelling in
	PS_WATCH,     // how long a rise is watched before it counts, samples
	PS_PULSES,    // how far back the pulses of a tone are looked for, samples
	PS_DULL,      // and those of a dull one, whose beating may repeat more slowly
	PS_BRIGHT,    // the slope's energy against the level's that makes a bright one
	PS_ALIKE,     // the input samples two pulses are compared over
	PS_WOBBLE,    // and how far from their rises they may lie
	PS_NEAR,      // how far from its time a light attack may play, samples
	PS_PRE,       // samples an attack may have begun before it was seen
	PS_HIT_FADE,  // the crossfade to an attack, samples
	PS_REST_TIME, // samples at 0 before the tap goes home
	PS_REST_MAX,  // samples at 0 after which it goes home whatever matches
	PS_HOME_FADE, // the crossfade going home
	PS_MAX_DELAY, // the longest delay the rings hold
	PS_QUIET,     // the smallest magnitude that isn't silent
	PS_EARLY,     // how long before it must jump the tap takes a good match, in samples of its delay
	PS_SOON,      // and at most this many samples before it, at the shift's speed
	PS_LOOK,      // the least samples between two looks for one
	PS_LONG,      // samples of the search's copy that must agree for it
	PS_SETTINGS
};

struct mb_ps {
	double *st;
	const double *set;
	float *x;          // input rings, one after another (+channels+ of mask + 1)
	float *d;          // their lowpassed and decimated copies, and after them
	                   // how much edge (the slope's energy) each stretch had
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

	// (close to the newest sample there is no room for the wider sinc of a
	// faster read: a narrower one, so a leap of the shift doesn't move the tap)
	double room = (d - 1.0) / k->half;
	if (rate > room) {
		rate = room;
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
// the two places are, up to +ahead+ samples past the tap (what the crossfade
// is about to play, where it has come in).  First on the decimated copy in whole
// numbers (exact sums, so the mirror picks the same lag), then at the full rate.
static double mb_ps_search(const struct mb_ps *s, double delay, double lo, double hi, int dir, double ahead, double *rho)
{
	MB_PS_NO_CONTRACT
	long now = (long)s->st[PS_N] - 1;
	long dec = s->decimate;
	long pos = now - (long)delay + (long)ahead;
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
	// (a high sine all but vanishes in the copy: then any lag scores the same,
	// and the full rate refines the longest)
	double scale = top > 1e-6f ? 1023.0 / (double)top : 0.0;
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

	// How much edge there is, summed from the newest sample back: the copy
	// can't hear a hat, and a jump back into one would play it again
	double edge[MB_PS_SEARCH_MAX + 1];
	const float *bright = s->d + s->channels * (s->dmask + 1);
	edge[0] = 0;
	for (long i = 0; i < span; i++) {
		edge[i + 1] = edge[i] + (double)bright[(newest - i) & s->dmask];
	}
	long here = dir < 0 ? 0 : l1;
	double h0 = edge[here + m] - edge[here];

	double best = -1e9;
	long lag = l0;
	for (long l = l0; l <= l1; l++) {
		// (a match in level as well as shape, so a silence after a hit isn't
		// filled with the hit's tail; ties go to the longer jump)
		double both = (double)(e0 + energy[l]) + 1.0;
		double apart = fabs((double)(e0 - energy[l]));
		double z = (2.0 * (double)cross[l] - 0.5 * apart) / both + 0.02 * (double)l / (double)l1;
		long there = dir < 0 ? l : l1 - l;
		double hl = edge[there + m] - edge[there];
		double sum = h0 + hl;
		if (sum > 0) {
			z -= MB_PS_EDGE * fabs(h0 - hl) / sum;
		}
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
	long step = s->decimate * (long)ceil(reach / (s->set[PS_NEAR] + 1.0)); // (as many looks at any speed)
	if (step < 1) {
		step = 1;
	}
	for (long q = from; q <= end; q += step) {
		double z = mb_ps_likeness(s, p, now - q);
		if (z > top) {
			top = z;
			best = q;
		}
	}
	long middle = best;
	for (long q = middle - step + 1; q < middle + step; q++) {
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

// Places the tap for the attack at sample number +at+, due in +due+ samples,
// at speed +r+: a jump over +length+ samples to where it plays on time.
static void mb_ps_place(struct mb_ps *s, double at, double due, double r, _Bool light, double length)
{
	double now = s->st[PS_N] - 1.0;
	double dly = s->st[PS_DELAY];
	double to = (now - at) + r * due;
	double least = mb_ps_guard(s, 1);
	double rho = 0;
	if (to < least) {
		to = least;
	}
	if (light && r != 1) {
		// (one over a louder sound, a hat over a bass drum: close by, where
		// the louder sound matches)
		if (fabs(to - dly) <= s->set[PS_NEAR] * r) {
			return;
		}
		to = mb_ps_near(s, dly, to, least, s->set[PS_NEAR] * r, &rho);
	} else {
		rho = mb_ps_likeness(s, (long)now - (long)dly, (long)now - (long)to);
	}
	if (fabs(to - dly) >= 1.0 || (r == 1 && to != dly)) {
		mb_ps_jump(s, to, rho, length);
	}
}

// How long before an attack is due its crossfade starts: time for the
// crossfade and for the attack's first moments, and less where that would play
// some of the attack before it again.
static inline double mb_ps_lead(const struct mb_ps *s, double at, double before, double r, _Bool light)
{
	const double *set = s->set;
	double lead = set[PS_HIT_FADE] + set[PS_PRE] / (r < 1 ? r : 1.0) + (light ? set[PS_NEAR] : 0.0);
	if (before >= 0) {
		double most = 0.6 * (at - before) / r;
		if (most < 1.5 * set[PS_MIN_FADE]) {
			most = 1.5 * set[PS_MIN_FADE];
		}
		lead = lead < most ? lead : most;
	}
	return lead < set[PS_LATE] ? lead : set[PS_LATE];
}

// Whether a tap that must jump within +left+ samples of its delay looks for an
// early jump now, at speed +r+; *take gets how alike the places must be.  Going
// by the first good match, not by where the tap stands when it runs out, it
// comes to a change of note with room to ride through it.
static inline _Bool mb_ps_look(const struct mb_ps *s, double left, double r, double *take)
{
	double early = s->set[PS_SOON] * fabs(r - 1.0); // (a vibrato turns back before it gets there)
	early = early < s->set[PS_EARLY] ? early : s->set[PS_EARLY];
	if (!(left < early)) {
		return 0;
	}
	double every = floor(early / (fabs(r - 1.0) * MB_PS_LOOKS));
	every = every > s->set[PS_LOOK] ? every : s->set[PS_LOOK];
	*take = MB_PS_TAKE_LAST + (MB_PS_TAKE - MB_PS_TAKE_LAST) * left / early;
	return fmod(s->st[PS_N] - 1.0, every) == 0;
}

// Whether the search's copy is alike before sample numbers +p+ and +q+ over
// PS_LONG, long enough for two pulses of a low tone: between its pulses any two
// places match.
static _Bool mb_ps_long(const struct mb_ps *s, double p, double q)
{
	MB_PS_NO_CONTRACT
	long n = (long)s->set[PS_LONG];
	long a = (long)p / s->decimate;
	long b = (long)q / s->decimate;
	double cross[4] = { 0, 0, 0, 0 }, energy[4] = { 0, 0, 0, 0 };
	for (long c = 0; c < s->channels; c++) {
		const float *d = s->d + c * (s->dmask + 1);
		for (long i = 0; i + 4 <= n; i += 4) {
			for (long j = 0; j < 4; j++) {
				double u = d[(a - i - j) & s->dmask];
				double v = d[(b - i - j) & s->dmask];
				cross[j] += u * v;
				energy[j] += u * u + v * v;
			}
		}
	}
	return 2.0 * (cross[0] + cross[1] + cross[2] + cross[3]) >= MB_PS_LONG_ALIKE * (energy[0] + energy[1] + energy[2] + energy[3]);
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
	double pos = now - dly;
	double late = set[PS_LATE];
	_Bool ended = st[PS_END] >= 0;
	double rho = 0;

	long waiting = (long)st[PS_WAITING];
	double next = waiting > 0 ? st[PS_ATTACK + waiting - 1] : -1.0;
	double played = st[PS_ATTACK + waiting];
	double free = 1e9; // samples until the next attack needs the tap
	if (waiting > 0) {
		if (st[PS_PLACED] != 0) {
			return;
		}
		_Bool light = st[PS_LIGHT + waiting - 1] != 0;
		double due = next + late - now;
		double lead = mb_ps_lead(s, next, played, r, light);
		free = due - lead;
		if (free <= 0) {
			st[PS_PLACED] = 1;
			mb_ps_place(s, next, due, r, light, set[PS_HIT_FADE] < 0.7 * due ? set[PS_HIT_FADE] : 0.7 * due);
			return;
		}
		double room = next - set[PS_PRE] - pos;
		double clear = free + set[PS_HIT_FADE]; // (until the old tap is out of that crossfade)
		if (room < r * clear && dly != late) {
			// The tap would play it too soon.  To its place now, unless that
			// is before the last attack: then back into what came since.
			double to = (now - next) + r * due;
			double back = pos - played - set[PS_PRE];
			if (played < 0 || now - to >= played + set[PS_PRE]) {
				mb_ps_place(s, next, due, r, light, set[PS_XFADE] < free ? set[PS_XFADE] : free);
				return;
			}
			double least = r * clear - room;
			if (least > back) {
				least = back;
			}
			if (least < set[PS_MIN_LAG]) {
				least = set[PS_MIN_LAG];
			}
			if (free > set[PS_MIN_FADE] && back >= least) {
				double lag = mb_ps_search(s, dly, least, back, -1, 0, &rho);
				double length = mb_ps_fade_length(s, r);
				mb_ps_jump(s, dly + lag, rho, length < 0.5 * free ? length : 0.5 * free);
			}
			return;
		}
	}

	if (st[PS_REST] > 0) {
		// Resting at 0: home, where the output is the input +late+ later
		if (dly != late && st[PS_REST] >= set[PS_REST_TIME] && !ended) {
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

	if (free < set[PS_MIN_FADE]) {
		return;
	}
	if (r > 1 && !ended) {
		double length = mb_ps_fade_length(s, r);
		double near = mb_ps_guard(s, r) + (r - 1.0) * length;
		double watch = r * (set[PS_WATCH] + set[PS_MIN_FADE]); // (never into a rise still being watched)
		double left = dly - (near > watch ? near : watch);
		double take = -1;
		if (left <= 0 || mb_ps_look(s, left, r, &take)) {
			// Back, but never to before an attack that has played
			double hi = left > 0 ? set[PS_WINDOW] - left : set[PS_WINDOW];
			if (played >= 0 && pos > played && pos - played - set[PS_PRE] < hi) {
				hi = pos - played - set[PS_PRE];
			}
			if (hi < set[PS_MIN_LAG]) {
				hi = set[PS_MIN_LAG];
			}
			double ahead = 0.5 * r * length < dly - 1.0 ? 0.5 * r * length : dly - 1.0;
			double lag = mb_ps_search(s, dly, set[PS_MIN_LAG], hi, -1, ahead, &rho);
			if (left > 0 && (rho < take || !mb_ps_long(s, pos, pos - lag))) {
				return;
			}
			double most = 0.7 * lag / (r - 1.0);
			length = length < most ? length : most;
			mb_ps_jump(s, dly + lag, rho, length < free ? length : free);
		}
	} else if (r < 1) {
		double left = set[PS_WINDOW] + mb_ps_guard(s, r) - dly;
		double take = -1;
		if (left > 0 && !mb_ps_look(s, left, r, &take)) {
			return;
		}
		// On, but not so near that an attack couldn't still play +late+, nor
		// past one that hasn't played, or the end
		double hi = dly - (r * late > mb_ps_guard(s, 1) ? r * late : mb_ps_guard(s, 1));
		if (hi > set[PS_WINDOW]) {
			hi = set[PS_WINDOW];
		}
		if (waiting > 0 && next - pos - set[PS_PRE] < hi) {
			hi = next - pos - set[PS_PRE];
		}
		if (ended && st[PS_END] - late - pos < hi) {
			hi = st[PS_END] - late - pos; // (the last of it plays out in one piece)
		}
		if (hi >= set[PS_MIN_LAG]) {
			double ahead = 0.5 * r * set[PS_XFADE] < dly - hi - 1.0 ? 0.5 * r * set[PS_XFADE] : dly - hi - 1.0;
			double lag = mb_ps_search(s, dly, set[PS_MIN_LAG], hi, 1, ahead > 0 ? ahead : 0, &rho);
			if (left > 0 && (rho < take || !mb_ps_long(s, pos, pos + lag))) {
				return;
			}
			mb_ps_jump(s, dly - lag, rho, set[PS_XFADE] < free ? set[PS_XFADE] : free);
		}
	}
}

// What a level of the attack detector was at its highest, from 2 ms ago back
// over +stretches+ of the grid (2 ms each).
static inline double mb_ps_was(const double *l, int stretches)
{
	double was = l[3];
	for (int i = 4; i < 3 + stretches; i++) {
		was = l[i] > was ? l[i] : was;
	}
	return was;
}

// Follows one level of the attack detector (+l+: the level, then its highest
// in this stretch of the grid and the five before) with +e+: 0, or while it is
// over four times (6 dB) what it was 2 to 6 ms ago 1, 2 to 10 ms ago 2.
static inline int mb_ps_rising(double *l, double e, double coeff)
{
	l[0] += (e - l[0]) * coeff;
	if (l[0] < 1e-30) {
		l[0] = 0;
	}
	if (l[0] > l[1]) {
		l[1] = l[0];
	}
	if (!(l[0] > 4.0 * mb_ps_was(l, 2) + 1e-7)) {
		return 0;
	}
	return l[0] > 4.0 * mb_ps_was(l, 4) + 1e-7 ? 2 : 1;
}

// The start of a new stretch of the grid.
static inline void mb_ps_turn(double *l)
{
	for (int i = 6; i > 1; i--) {
		l[i] = l[i - 1];
	}
	l[1] = 0;
}

// The slope of +x+ at sample +i+, over eight samples, so that two edges look
// alike wherever they fall between samples (and every other one is enough).
static inline double mb_ps_slope(const float *x, long mask, long i)
{
	double sum = 0;
	for (long j = 0; j < 4; j++) {
		sum += (double)x[(i - j) & mask] - (double)x[(i - 4 - j) & mask];
	}
	return sum;
}

// The slope's energy over the +length+ samples before sample +n+.
static double mb_ps_edge(const struct mb_ps *s, long n, long length)
{
	MB_PS_NO_CONTRACT
	double sum = 0;
	for (long c = 0; c < s->channels; c++) {
		const float *x = s->x + c * (s->mask + 1);
		for (long i = 0; i < length; i++) {
			double h = (double)x[(n - i) & s->mask] - (double)x[(n - i - 1) & s->mask];
			sum += h * h;
		}
	}
	return sum;
}

// True if the slope just before sample +n+ was the same in shape and level, or
// with +swell+ in shape alone, over PS_ALIKE samples, at sample +at+ or within
// PS_WOBBLE of it.
static _Bool mb_ps_same(const struct mb_ps *s, long n, long at, _Bool swell)
{
	MB_PS_NO_CONTRACT
	long half = (long)s->set[PS_ALIKE] / 2;
	long lags = 2 * (long)s->set[PS_WOBBLE] + 1;
	long from = at + (long)s->set[PS_WOBBLE]; // (the newest one compared)
	double now[MB_PS_ALIKE_MAX];
	double then[2 * MB_PS_ALIKE_MAX + 2 * MB_PS_WOBBLE_MAX + 1];
	double cross[2 * MB_PS_WOBBLE_MAX + 1], energy[2 * MB_PS_WOBBLE_MAX + 1];
	double own = 0;
	for (long l = 0; l < lags; l++) {
		cross[l] = energy[l] = 0;
	}
	for (long c = 0; c < s->channels; c++) {
		const float *x = s->x + c * (s->mask + 1);
		for (long i = 0; i < half; i++) {
			now[i] = mb_ps_slope(x, s->mask, n - 2 * i);
		}
		for (long i = 0; i < 2 * half + lags - 1; i++) {
			then[i] = from - i <= n ? mb_ps_slope(x, s->mask, from - i) : 0.0;
		}
		for (long i = 0; i < half; i++) {
			own += now[i] * now[i];
		}
		for (long l = 0; l < lags; l++) {
			double a[4] = { 0, 0, 0, 0 }, b[4] = { 0, 0, 0, 0 };
			for (long i = 0; i + 4 <= half; i += 4) {
				for (long j = 0; j < 4; j++) {
					double u = now[i + j], v = then[l + 2 * (i + j)];
					a[j] += u * v;
					b[j] += v * v;
				}
			}
			cross[l] += a[0] + a[1] + a[2] + a[3];
			energy[l] += b[0] + b[1] + b[2] + b[3];
		}
	}
	for (long l = 0; l < lags; l++) {
		if (swell ? cross[l] > MB_PS_SWELL * sqrt(own * energy[l]) : 2.0 * cross[l] > MB_PS_SAME * (own + energy[l])) {
			return 1;
		}
	}
	return 0;
}

// True if the rise seen PS_WATCH samples before sample +n+ is a pulse of a
// tone: the slope was the same at two of the rises before it, within PS_PULSES.
// (A pulse has two edges and either may be the one seen, so a match may lie a
// little off; and it is watched for a moment first, since chance makes the
// first few samples of two hits alike.)  A low saw's pulses are one sound; the
// hits of a roll differ, or come further apart, and a hat over a low note
// wasn't there a period ago.  Copies of one sample that close are a tone too: a
// bass that kept its old pitch would be worse than a roll that smears.  A dull
// sound gets longer, PS_DULL: a low fifth's beating leaps in level like hits,
// and repeats at half its lower note.
static _Bool mb_ps_pulse(const struct mb_ps *s, long n)
{
	double back = s->st[PS_HIGH] > s->set[PS_BRIGHT] * s->st[PS_WIDE] ? s->set[PS_PULSES] : s->set[PS_DULL];
	long watch = (long)s->set[PS_WATCH];
	long length = (long)s->set[PS_ALIKE];
	long wobble = (long)s->set[PS_WOBBLE];
	double now = mb_ps_edge(s, n, length);
	double newest = s->st[PS_RISES];
	long last = n;
	int same = 0;
	for (int k = 0; k < PS_RISE_COUNT; k++) {
		double rise = s->st[PS_RISES + k];
		if (rise < 0 || (double)(n - watch) - rise > back) {
			break;
		}
		// At that rise, or as far from it as this is from the newest one (what
		// is noted of a pulse isn't always the same swing), and clear of now
		// and of the place that matched
		for (int way = 0; way < 2; way++) {
			long at = way == 0 ? (long)rise + watch : n - (long)(newest - rise);
			if (at < 0 || (double)(n - at) > back || (double)(last - at) < s->set[PS_APART]) {
				continue;
			}
			// (much more edge than anywhere near then is something new, though
			// the smoothed slopes match: a hat over a bass note's edge)
			double then = mb_ps_edge(s, at + wobble, length + 2 * wobble);
			if (now <= 3.0 * then && mb_ps_same(s, n, at, 0)) {
				if (++same == 2) {
					return 1;
				}
				last = at;
				break;
			}
		}
	}
	return 0;
}

// True if the rise seen PS_WATCH samples before sample +n+ belongs to the last
// attack: soon after it and of its shape, whatever its level, a note swelling
// in.  A flam's strokes differ, and a kick is no hat.
static _Bool mb_ps_swell(const struct mb_ps *s, long n)
{
	double last = s->st[PS_ATTACK];
	return last >= 0 && s->st[PS_SEEN] - last < s->set[PS_ONE] && s->st[PS_LIGHT] == 0 && mb_ps_same(s, n, (long)(last + s->set[PS_WATCH]), 1);
}

// Puts +v+ in front of a list of +count+ values.
static inline void mb_ps_push(double *list, int count, double v)
{
	for (int i = count - 1; i > 0; i--) {
		list[i] = list[i - 1];
	}
	list[0] = v;
}

// The ratio of a shift by +amount+ semitones (-24 to 24).
static inline double mb_ps_ratio(struct mb_ps *s, double amount)
{
	if (amount != s->last_amount) {
		s->last_amount = amount;
		double a = isnan(amount) ? 0.0 : (amount > 24.0 ? 24.0 : (amount < -24.0 ? -24.0 : amount));
		s->ratio = a == 0 ? 1.0 : pow(2.0, a / 12.0);
	}
	return s->ratio;
}

// Takes one sample of every channel, +in+, into the rings (without a decimated
// copy if +copy+ is false, for a kernel that doesn't search), and listens for
// an attack: a new one goes in front of PS_ATTACK, and PS_WAITING and
// PS_ATTACKS grow.  Returns its sample number.
static inline long mb_ps_hear(struct mb_ps *s, const double *in, _Bool copy)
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
	if (!copy) {
		// (nothing to search)
	} else if (n % s->decimate == 0) {
		for (long c = 0; c < s->channels; c++) {
			const float *x = s->x + c * (s->mask + 1);
			double sum = 0;
			for (long j = 0; j < s->fir_length; j++) {
				sum += s->fir[j] * (double)x[(n - j) & s->mask];
			}
			s->d[c * (s->dmask + 1) + ((n / s->decimate) & s->dmask)] = (float)sum;
		}
		s->d[s->channels * (s->dmask + 1) + ((n / s->decimate) & s->dmask)] = (float)(st[PS_EDGE] + eh);
		st[PS_EDGE] = 0;
	} else {
		st[PS_EDGE] += eh;
	}
	if (loud) {
		st[PS_LOUD] = (double)n;
	}
	st[PS_N] = (double)(n + 1);

	// An attack
	int wide = mb_ps_rising(st + PS_WIDE, e, set[PS_LEVEL_COEFF]);
	int high = mb_ps_rising(st + PS_HIGH, eh, set[PS_LEVEL_COEFF]);
	double seen = st[PS_SEEN];
	int steep = wide == 2 ? 2 : (high == 2 && st[PS_HIGH] > 4.0 * st[PS_HIGH_HELD] ? 1 : 0);
	double since = st[PS_RISES] < 0 ? 1e9 : (double)n - st[PS_RISES];
	double hit = st[PS_ATTACK] < 0 ? 1e9 : (double)n - st[PS_ATTACK];
	if ((wide || high) && !ended && seen < 0 && (since >= set[PS_APART] || (steep && st[PS_LEAPT] == 0 && hit >= set[PS_APART]))) {
		// (every rise is noted, so a tone's pulses are known; few are attacks.
		// One steep enough counts whatever a bass note's edges are doing.)
		st[PS_SEEN] = seen = (double)n;
		st[PS_BEFORE] = mb_ps_was(st + PS_WIDE, 4);
		st[PS_STEEP] = 0;
	}
	if (seen >= 0 && (double)steep > st[PS_STEEP]) {
		if (st[PS_STEEP] == 0) {
			// (a hat on the heels of a bass note's edge; or a slow burst growing
			// steep, whose next one may be seen at either moment: both are noted)
			if (seen < (double)n) {
				mb_ps_push(st + PS_RISES, PS_RISE_COUNT, seen);
			}
			st[PS_SEEN] = seen = (double)n;
		}
		st[PS_STEEP] = steep;
	}
	st[PS_LEAPT] = steep ? 1 : 0;
	if (seen >= 0 && (double)n >= seen + set[PS_WATCH]) {
		// (looked at a moment later: what it is shows only then)
		_Bool attack = st[PS_STEEP] != 0 && st[PS_WAITING] < 3 && !mb_ps_swell(s, n) && !mb_ps_pulse(s, n);
		st[PS_SEEN] = -1;
		mb_ps_push(st + PS_RISES, PS_RISE_COUNT, seen);
		if (attack) {
			mb_ps_push(st + PS_ATTACK, 4, seen);
			mb_ps_push(st + PS_LIGHT, 4, st[PS_WIDE_TOPS] <= 2.0 * st[PS_BEFORE] && st[PS_WIDE_TOPS + 1] <= 2.0 * st[PS_BEFORE] ? 1.0 : 0.0);
			st[PS_WAITING] += 1.0;
			st[PS_ATTACKS] += 1.0;
		}
	}
	if (n % (long)set[PS_GRID] == 0) {
		mb_ps_turn(st + PS_WIDE);
		mb_ps_turn(st + PS_HIGH);
		// (under a sound that goes on, a low chord or a reese, the slope's
		// pulses count only where they beat the last 40 ms)
		double held = st[PS_HIGH_HELD] * set[PS_FALL];
		st[PS_HIGH_HELD] = st[PS_HIGH_TOPS + 2] > held ? st[PS_HIGH_TOPS + 2] : held;
		if (st[PS_HIGH_HELD] < 1e-30) {
			st[PS_HIGH_HELD] = 0;
		}
	}
	return n;
}

// One sample of every channel: +in+ (one value per channel; ignored once the
// input ended), the shift in semitones, and the mix; +out+ gets one value per
// channel.  Returns false once everything that came in has played.
static inline _Bool mb_ps_step(struct mb_ps *s, const double *in, double amount, double mix, double *out)
{
	MB_PS_NO_CONTRACT
	double *st = s->st;
	const double *set = s->set;
	_Bool ended = st[PS_END] >= 0;
	double r = mb_ps_ratio(s, amount);
	long n = mb_ps_hear(s, in, 1);
	st[PS_REST] = r == 1 ? st[PS_REST] + 1.0 : 0.0;

	long waiting = (long)st[PS_WAITING];
	if (waiting > 0 && (double)n >= st[PS_ATTACK + waiting - 1] + set[PS_LATE]) {
		waiting--; // (it plays now)
		st[PS_WAITING] = (double)waiting;
		st[PS_PLACED] = 0;
	}

	// The taps move, and jump
	double guard = mb_ps_guard(s, 1);
	double step = r - 1.0;
	st[PS_DELAY] -= step;
	if (st[PS_FADE] < 1) {
		st[PS_OLD] -= step;
	} else {
		mb_ps_decide(s, r);
	}
	if (st[PS_DELAY] < guard) {
		st[PS_DELAY] = guard;
	}
	if (st[PS_DELAY] > set[PS_MAX_DELAY]) {
		st[PS_DELAY] = set[PS_MAX_DELAY];
	}

	double a = 0, b = 1;
	_Bool fading = st[PS_FADE] < 1;
	if (fading) {
		if (st[PS_OLD] < guard) {
			st[PS_OLD] = guard;
		}
		if (st[PS_OLD] > set[PS_MAX_DELAY]) {
			st[PS_OLD] = set[PS_MAX_DELAY];
		}
		// Faster if the old tap would run out of input first, or reach an
		// attack only the new one should play
		double left = 1.0 - st[PS_FADE];
		double fastest = 1.0 / set[PS_MIN_FADE];
		double inc = st[PS_FADE_INC];
		if (r > 1) {
			double room = st[PS_OLD] - mb_ps_guard(s, r);
			if (inc * room < left * step) {
				inc = room > 0 ? left * step / room : fastest;
			}
		}
		if (st[PS_SEEN] >= 0 && (double)n - st[PS_OLD] > st[PS_SEEN] - set[PS_PRE] - r * set[PS_MIN_FADE]) {
			inc = fastest; // (what is rising now isn't the old tap's to play)
		}
		if (waiting > 0) {
			double next = st[PS_ATTACK + waiting - 1];
			double before = next - set[PS_PRE] - ((double)n - st[PS_OLD]);
			if (before > -set[PS_PRE] && inc * before < left * r) {
				inc = before > 0 ? left * r / before : fastest;
			}
			// (an attack needs a place now, or the new tap would play it too soon)
			double free = next + set[PS_LATE] - (double)n - mb_ps_lead(s, next, st[PS_ATTACK + waiting], r, st[PS_LIGHT + waiting - 1] != 0);
			if (st[PS_PLACED] == 0 && (free <= 0 || next - set[PS_PRE] - ((double)n - st[PS_DELAY]) < r * (free + set[PS_HIT_FADE]) - 1.0)) {
				inc = fastest;
			}
		}
		if (inc > fastest) {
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
		return (double)n - far < st[PS_END] + (r == 1 ? 0.0 : mb_ps_guard(s, r));
	}
	return 1;
}

#endif
