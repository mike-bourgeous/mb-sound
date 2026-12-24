/*
 * The spectral pitch shifter of FastDelay.spectral_shift (GraphNode::
 * PitchShifter's modes :spectral and :voice; see the class for what they do and
 * why).  Ruby mirror, within a tolerance: PitchShifter::SpectralKernel.
 *
 * Every SS_HOP samples the last SS_SIZE are weighed and transformed.  The
 * spectrum is cut into regions, each a peak and what lies around it, and each
 * region moves as a whole to the peak's new frequency, turned by a phase that
 * runs on from the frame before (Laroche & Dolson 1999).  Only the newest
 * SS_REACH samples of a frame are played, so the sound is about that much late,
 * not the whole window.  Every channel's regions move and turn together.
 *
 * A frame's work is done in four parts, a quarter of a hop apart, so that
 * several shifters whose frames fall together don't fill one small buffer; that
 * is SS_SPREAD more samples of latency.
 *
 * Around an attack the frames' phases can't keep it sharp, so there the input
 * itself plays, read at the shift's speed so that the attack is on time; the
 * regions' phases start again from that moment, and it fades back into them.
 *
 * The attack detector and the reader are mb_pitch_shift.h's.
 */
#ifndef MB_SPECTRAL_SHIFT_H
#define MB_SPECTRAL_SHIFT_H

#include "mb_fft.h"
#include "mb_pitch_shift.h"

#define SS_HIT_COUNT 8

// The most a bin is raised or lowered to keep an envelope (12 dB, as a natural
// log): more would raise what leaks out of a partial, or lose a lone one
#define MB_SS_MOST 1.3816
// and the most the whole frame is raised for it, a gain
#define MB_SS_RAISE 4.0

// The state besides the detector's (a DFloat): PitchShifter::SPECTRAL_STATE.
enum mb_ss_state {
	SS_STILL,   // frames in a row that were the input unchanged
	SS_LAST,    // the last frame's ratio
	SS_KNOWN,   // 1 if the last frame's spectrum was kept
	SS_FAR,     // the largest phase a region is turned by
	SS_HEARD,   // attacks taken from the detector
	SS_BEGUN,   // the last attack the phases started again from (-1: none)
	SS_KIND,    // the frame being worked on: 0 none, 1 the input as it is, 2 shifted
	SS_FRAME,   // its newest sample
	SS_RATIO,   // its ratio, and the one before
	SS_BEFORE,
	SS_HIT,     // the attack its phases start again from (-1: none)
	SS_HITS,    // the last attacks that raised the level, newest first (-1: none)
	SS_PLACES = SS_HITS + SS_HIT_COUNT, // where the input's own reader is for each
	SS_LEFT = SS_PLACES + SS_HIT_COUNT, // and how much of it is left
	SS_PRES = SS_LEFT + SS_HIT_COUNT, // how long before it that reader began (0: not yet)
	SS_EVEN = SS_PRES + SS_HIT_COUNT, // 1 if it began at rest, where it reads what plays
	SS_STATES = SS_EVEN + SS_HIT_COUNT
};

// How far the work on a frame has come: the last values of +work+, which only C
// uses (the mirror does a frame at once, at the end).
enum mb_ss_progress {
	SS_LOUDEST, // its strongest bin's power
	SS_START,   // the next region's first bin
	SS_PEAK,    // and its peak
	SS_WIDEST,  // the largest phase in it so far
	SS_KEPT,    // the power of the bins whose new place is in range
	SS_PROGRESS
};

// The settings (a DFloat): PitchShifter::SPECTRAL_SETTINGS.
enum mb_ss_settings {
	SS_SIZE,    // samples in a frame, a power of two
	SS_REACH,   // the newest of them that are played
	SS_SPREAD,  // samples from a frame's first part to its last: the latency is this and SS_REACH
	SS_HOP,     // samples from one frame to the next
	SS_KEEP,    // bins either way the envelope is taken over, to keep the formants; 0 lets them move
	SS_PRE,     // samples before an attack the input itself fades in from
	SS_POST,    // samples after it by which it has faded out (sooner if it must)
	SS_SETTINGS
};

struct mb_ss {
	struct mb_ps ps;   // the input ring and the attack detector
	double *st;
	const double *set;
	double *sums;      // output rings, one after another (+channels+ of smask + 1)
	long smask;
	double *turn;      // the phase each bin is turned by, then each channel's last spectrum
	const double *weight; // the analysis window, the same times the synthesis window's SS_REACH, and
	const double *play;   // the synthesis window, then cos and sin of 2 pi k / size
	const double *cos_table;
	const double *sin_table;
	double *work;
	long size, reach, spread, late, hop, overlap, bins; // (bins: size / 2 + 1; late: the latency)
};

// The doubles +turn+ and +work+ hold.
static inline long mb_ss_turn_size(long size, long channels)
{
	return (size / 2 + 1) * (1 + 2 * channels);
}
static inline long mb_ss_work_size(long size, long channels)
{
	return (size / 2 + 1) * (4 * channels + 5) + 3 * size + SS_PROGRESS;
}

// True if bin +k+ of the powers +p+ stands above its two neighbors either way
// (two bins are half the window's main lobe).
static inline _Bool mb_ss_peak(const double *p, long k, long last)
{
	return k >= 2 && k + 2 <= last && p[k] > p[k - 1] && p[k] >= p[k + 1] && p[k] > p[k - 2] && p[k] >= p[k + 2];
}

// The spectrum's envelope in +env+ (natural log of the magnitude): the highest
// bin within +reach+ either way, smoothed over as much.  +top+ and +queue+ are
// scratch.
static void mb_ss_envelope(const double *p, double *env, double *top, double *queue, long last, long reach, double floor_power)
{
	long head = 0, tail = 0, in = 0;
	for (long k = 0; k <= last; k++) {
		for (; in <= last && in <= k + reach; in++) {
			while (tail > head && p[(long)queue[tail - 1]] <= p[in]) {
				tail--;
			}
			queue[tail++] = (double)in;
		}
		while ((long)queue[head] < k - reach) {
			head++;
		}
		top[k] = 0.5 * log(p[(long)queue[head]] + floor_power);
	}
	double sum = 0;
	long from = 0, to = 0;
	for (long k = 0; k <= last; k++) {
		for (; to <= last && to <= k + reach; to++) {
			sum += top[to];
		}
		for (; from < k - reach; from++) {
			sum -= top[from];
		}
		env[k] = sum / (double)(to - from);
	}
}

// Where the parts of a frame's work are kept between them.
struct mb_ss_room {
	double *xr, *xi, *yr, *yi; // the spectra in and out, channel after channel
	double *p, *turned, *env, *top, *queue; // a value for each bin
	double *wave, *scratch;    // one and two frames of samples
	double *at;                // mb_ss_progress
};
static inline struct mb_ss_room mb_ss_rooms(const struct mb_ss *s)
{
	long all = s->ps.channels * s->bins;
	struct mb_ss_room w;
	w.xr = s->work;
	w.xi = w.xr + all;
	w.yr = w.xi + all;
	w.yi = w.yr + all;
	w.p = w.yi + all;
	w.turned = w.p + s->bins;
	w.env = w.turned + s->bins;
	w.top = w.env + s->bins;
	w.queue = w.top + s->bins;
	w.wave = w.queue + s->bins;
	w.scratch = w.wave + s->size;
	w.at = w.scratch + 2 * s->size;
	return w;
}

// The next peak of the powers +p+ from bin +k+ on (past the last bin if none).
static inline long mb_ss_next_peak(const double *p, long k, long last)
{
	while (k <= last && !mb_ss_peak(p, k, last)) {
		k++;
	}
	return k;
}

// The first part of the frame ending at sample +n+, at ratio +r+: its spectra.
static void mb_ss_begin(struct mb_ss *s, long n, double r)
{
	double *st = s->st;
	long size = s->size, bins = s->bins, last = bins - 1;
	long channels = s->ps.channels;
	double before = st[SS_LAST];
	// The newest attack at least half a hop before the middle of what this frame
	// plays: only from there on do the phases start again.  The frames before and
	// after don't agree, and there the attack covers it.
	double hit = -1;
	for (int h = 0; h < SS_HIT_COUNT; h++) {
		if (st[SS_HITS + h] >= 0 && st[SS_HITS + h] <= (double)(n - s->reach / 2 - s->hop / 2)) {
			hit = st[SS_HITS + h] > st[SS_BEGUN] ? st[SS_HITS + h] : -1.0;
			break;
		}
	}
	st[SS_LAST] = r;
	if (hit >= 0) {
		st[SS_BEGUN] = hit;
	}
	st[SS_FRAME] = (double)n;
	st[SS_RATIO] = r;
	st[SS_BEFORE] = before;
	st[SS_HIT] = hit;
	if (r == 1 && before == 1 && (st[SS_STILL] > 0 || hit >= 0 || st[SS_FAR] < 0.02)) {
		st[SS_KIND] = 1; // at rest at 0
		return;
	}
	st[SS_KIND] = 2;

	struct mb_ss_room w = mb_ss_rooms(s);
	double loudest = 0;
	for (long k = 0; k < bins; k++) {
		w.p[k] = 0;
	}
	for (long c = 0; c < channels; c++) {
		const float *x = s->ps.x + c * (s->ps.mask + 1);
		for (long i = 0; i < size; i++) {
			w.wave[i] = (double)x[(n - size + 1 + i) & s->ps.mask] * s->weight[i];
		}
		double *re = w.xr + c * bins, *im = w.xi + c * bins;
		mb_fft_real(w.wave, re, im, size, s->cos_table, s->sin_table, w.scratch);
		for (long k = 0; k < bins; k++) {
			w.p[k] += re[k] * re[k] + im[k] * im[k];
		}
	}
	for (long k = 0; k < bins; k++) {
		loudest = w.p[k] > loudest ? w.p[k] : loudest;
	}
	w.at[SS_LOUDEST] = loudest;
	if (!(loudest > 1e-24)) {
		return; // (silence)
	}
	if (s->set[SS_KEEP] > 0 && r != 1) {
		mb_ss_envelope(w.p, w.env, w.top, w.queue, last, (long)s->set[SS_KEEP], 1e-14 * loudest);
	}
	for (long k = 0; k < channels * bins; k++) {
		w.yr[k] = w.yi[k] = 0;
	}
	w.at[SS_START] = 0;
	w.at[SS_PEAK] = (double)mb_ss_next_peak(w.p, 2, last);
	w.at[SS_WIDEST] = w.at[SS_KEPT] = 0;
}

// The second and third part: moves the regions whose peaks are below bin
// +until+.
static void mb_ss_move(struct mb_ss *s, long until)
{
	double *st = s->st;
	struct mb_ss_room w = mb_ss_rooms(s);
	if (st[SS_KIND] != 2 || !(w.at[SS_LOUDEST] > 1e-24)) {
		return;
	}
	long size = s->size, bins = s->bins, last = bins - 1;
	long channels = s->ps.channels;
	const double *p = w.p, *env = w.env;
	const double *old = s->turn + bins;
	double r = st[SS_RATIO], before = st[SS_BEFORE], hit = st[SS_HIT], loudest = w.at[SS_LOUDEST];
	double keep = s->set[SS_KEEP];
	double bin = 2.0 * M_PI / (double)size;
	double center = (double)(size - s->reach / 2);
	double since = st[SS_FRAME] - (double)size + 1.0 + center - hit;
	double mean = 0.5 * (r + before) - 1.0;
	double far = w.at[SS_WIDEST];
	_Bool known = st[SS_KNOWN] != 0;
	long start = (long)w.at[SS_START], k = (long)w.at[SS_PEAK];
	while (k <= last && k < until) {
		// The region ends at the lowest bin before the next peak
		long end = k + 1, next = k + 2;
		for (long q = k + 1; q < next && q <= last; q++) {
			if (p[q] < p[end]) {
				end = q;
			}
		}
		while (next <= last && !mb_ss_peak(p, next, last)) {
			if (p[next] < p[end]) {
				end = next;
			}
			next++;
		}
		if (next > last) {
			end = bins;
		}

		// The peak's frequency in bins: from how far its phase went since the last
		// frame, where that is near where the peak stands
		double tiny = 1e-24 * loudest;
		double la = 0.5 * log(p[k - 1] + tiny), lb = 0.5 * log(p[k] + tiny), lc = 0.5 * log(p[k + 1] + tiny);
		double den = la - 2.0 * lb + lc;
		double f = (double)k + (den < -1e-9 ? 0.5 * (la - lc) / den : 0.0);
		if (known) {
			double cr = 0, ci = 0;
			for (long c = 0; c < channels; c++) {
				double ar = w.xr[c * bins + k], ai = w.xi[c * bins + k];
				double br = old[2 * c * bins + k], bi = old[(2 * c + 1) * bins + k];
				cr += ar * br + ai * bi;
				ci += ai * br - ar * bi;
			}
			double went = atan2(ci, cr) - bin * (double)((k * s->hop) % size);
			went -= 2.0 * M_PI * rint(went / (2.0 * M_PI));
			double g = (double)k + went / (bin * (double)s->hop);
			if (fabs(g - f) < 1.0) {
				f = g;
			}
		}

		long by = lround((r - 1.0) * f);
		double phase;
		if (hit >= 0) {
			phase = bin * (r - 1.0) * f * since;
		} else {
			phase = s->turn[k] + bin * mean * f * (double)s->hop;
			if (r == 1 && before == 1) {
				phase *= 0.88; // (at 0 again: back to the input's own phases, slowly)
			}
		}
		phase -= 2.0 * M_PI * rint(phase / (2.0 * M_PI));
		far = fabs(phase) > far ? fabs(phase) : far;
		double angle = phase - bin * (double)by * center;
		double cs = cos(angle), sn = sin(angle);
		long a = start + by < 1 ? 1 - by : start;
		long b = end + by > last ? last - by : end;
		for (long q = start; q < end; q++) {
			w.turned[q] = phase;
		}
		for (long q = a; q < b; q++) {
			w.at[SS_KEPT] += p[q];
		}
		for (long c = 0; c < channels; c++) {
			const double *re = w.xr + c * bins, *im = w.xi + c * bins;
			double *or = w.yr + c * bins + by, *oi = w.yi + c * bins + by;
			if (keep > 0 && by != 0) {
				for (long q = a; q < b; q++) {
					double up = env[q + by] - env[q];
					double g = exp(up < MB_SS_MOST ? (up > -MB_SS_MOST ? up : -MB_SS_MOST) : MB_SS_MOST);
					or[q] += g * (re[q] * cs - im[q] * sn);
					oi[q] += g * (re[q] * sn + im[q] * cs);
				}
			} else {
				for (long q = a; q < b; q++) {
					or[q] += re[q] * cs - im[q] * sn;
					oi[q] += re[q] * sn + im[q] * cs;
				}
			}
		}
		start = end;
		k = next;
	}
	w.at[SS_START] = (double)start;
	w.at[SS_PEAK] = (double)k;
	w.at[SS_WIDEST] = far;
}

// The last part, at sample +n+: the frame joins the output from the next sample
// on.
static void mb_ss_finish(struct mb_ss *s, long n)
{
	double *st = s->st;
	long size = s->size, reach = s->reach, bins = s->bins;
	long channels = s->ps.channels;
	if (st[SS_KIND] == 0) {
		return;
	}
	if (st[SS_KIND] == 1) {
		// The input as it came
		if (st[SS_STILL] == 0) {
			memset(s->turn, 0, sizeof(double) * (size_t)bins);
		}
		st[SS_STILL] += 1.0;
		st[SS_FAR] = 0;
		st[SS_KNOWN] = 0;
		const double *w = s->weight + size - reach;
		long from = (long)st[SS_FRAME] - reach + 1;
		for (long c = 0; c < channels; c++) {
			const float *x = s->ps.x + c * (s->ps.mask + 1);
			double *y = s->sums + c * (s->smask + 1);
			for (long i = 0; i < reach; i++) {
				y[(n + 1 + i) & s->smask] += (double)x[(from + i) & s->ps.mask] * w[i] * s->play[i];
			}
		}
		return;
	}
	st[SS_STILL] = 0;
	struct mb_ss_room w = mb_ss_rooms(s);
	if (!(w.at[SS_LOUDEST] > 1e-24)) {
		st[SS_KNOWN] = 0;
		return;
	}

	for (long q = (long)w.at[SS_START]; q < bins; q++) {
		w.turned[q] = 0;
	}
	memcpy(s->turn, w.turned, sizeof(double) * (size_t)bins);
	double *old = s->turn + bins;
	for (long c = 0; c < channels; c++) {
		memcpy(old + 2 * c * bins, w.xr + c * bins, sizeof(double) * (size_t)bins);
		memcpy(old + (2 * c + 1) * bins, w.xi + c * bins, sizeof(double) * (size_t)bins);
	}
	st[SS_KNOWN] = 1;
	st[SS_FAR] = w.at[SS_WIDEST];

	// A vowel's formants kept, a partial moves along the envelope and changes in
	// level; the frame as a whole keeps its own (or a flute, nearly a sine, would
	// all but vanish where the note above had nothing)
	double level = 1;
	if (s->set[SS_KEEP] > 0 && st[SS_RATIO] != 1) {
		double was = w.at[SS_KEPT], is = 0;
		for (long q = 0; q < channels * bins; q++) {
			is += w.yr[q] * w.yr[q] + w.yi[q] * w.yi[q];
		}
		level = is > 0 ? sqrt(was / is) : 1.0;
		level = level < MB_SS_RAISE ? level : MB_SS_RAISE;
	}
	for (long c = 0; c < channels; c++) {
		mb_fft_real_inverse(w.yr + c * bins, w.yi + c * bins, w.wave, size, s->cos_table, s->sin_table, w.scratch);
		double *y = s->sums + c * (s->smask + 1);
		const double *v = w.wave + size - reach;
		for (long i = 0; i < reach; i++) {
			y[(n + 1 + i) & s->smask] += level * v[i] * s->play[i];
		}
	}
}

// Moves the input's own reader for attack +h+ (0 is the newest) on by a sample,
// at speed +r+; +now+ is the input sample playing.  Returns how much of it plays
// and leaves in *rest what remains of what it covers, in *delay where it reads,
// and in *speed how fast.  Up to the attack it goes at the speed that has it
// there on time, whatever the shift does meanwhile.  It comes in at equal power,
// since the two don't match (at rest they do), and leaves linearly, since they do.
static double mb_ss_cover(struct mb_ss *s, int h, double now, double r, double *delay, double *speed, double *rest)
{
	double *st = s->st;
	double hit = st[SS_HITS + h];
	double u = now - hit;
	double *place = st + SS_PLACES + h;
	_Bool begun = st[SS_PRES + h] > 0;
	double pre = begun ? st[SS_PRES + h] : s->set[SS_PRE];
	if (!begun && h + 1 < SS_HIT_COUNT && st[SS_HITS + h + 1] >= 0) {
		// (never back into the attack before)
		double half = 0.5 * (hit - st[SS_HITS + h + 1]) / (r > 1 ? r : 1.0);
		pre = half < pre ? half : pre;
	}
	if (hit < 0 || u <= -pre || st[SS_LEFT + h] <= 0) {
		return 0;
	}
	*speed = r;
	if (!begun) {
		*place = hit + r * u;
		st[SS_PRES + h] = pre;
		st[SS_EVEN + h] = st[SS_STILL] > 0 ? 1 : 0;
	} else {
		if (u <= 0) {
			*speed = (hit - *place) / (1.0 - u);
		}
		*place += *speed;
	}
	double n = now + (double)s->late;
	double room = n - *place - mb_ps_guard(&s->ps, r) - s->ps.set[PS_WATCH];
	*delay = n - *place;
	if (*delay < mb_ps_guard(&s->ps, 1)) {
		*delay = mb_ps_guard(&s->ps, 1);
	}

	double t;
	if (u < 0) {
		t = 1.25 * (u + pre) / pre;
		t = t > 1 ? 1 : t;
	} else {
		// Out from two fifths of the way on, and sooner where the reader comes to
		// the next attack, which isn't its to play, or to the newest input
		double left = r > 1 ? room / (r - 1.0) : 1e9;
		if (h > 0) {
			double next = (st[SS_HITS + h - 1] - *place) / r - s->ps.set[PS_PRE];
			left = next < left ? next : left;
		}
		double fade = 0.6 * s->set[SS_POST];
		double most = 1.0 / s->ps.set[PS_MIN_FADE];
		if (u >= 0.4 * s->set[SS_POST] || left < fade) {
			double by = left > 1 ? st[SS_LEFT + h] / left : most;
			by = by > 1.0 / fade ? by : 1.0 / fade;
			st[SS_LEFT + h] -= by < most ? by : most;
			if (st[SS_LEFT + h] < 0) {
				st[SS_LEFT + h] = 0;
			}
		}
		t = st[SS_LEFT + h];
	}
	t = t * t * (3.0 - 2.0 * t);
	if (u < 0 && st[SS_EVEN + h] == 0) {
		*rest = cos(0.5 * M_PI * t);
		return sin(0.5 * M_PI * t);
	}
	*rest = 1.0 - t;
	return t;
}

// One sample of every channel, as mb_ps_step.
static inline _Bool mb_ss_step(struct mb_ss *s, const double *in, double amount, double mix, double *out)
{
	double *st = s->st;
	double r = mb_ps_ratio(&s->ps, amount);
	long n = mb_ps_hear(&s->ps, in, 0);
	double *heard = s->ps.st;
	heard[PS_WAITING] = 0; // (they are kept here)
	if (heard[PS_ATTACKS] > st[SS_HEARD]) {
		st[SS_HEARD] = heard[PS_ATTACKS];
		if (heard[PS_LIGHT] == 0) {
			double hit = heard[PS_ATTACK] - 0.5 * s->ps.set[PS_PRE];
			mb_ps_push(st + SS_HITS, SS_HIT_COUNT, hit > 0 ? hit : 0);
			mb_ps_push(st + SS_PLACES, SS_HIT_COUNT, 0);
			mb_ps_push(st + SS_LEFT, SS_HIT_COUNT, 1);
			mb_ps_push(st + SS_PRES, SS_HIT_COUNT, 0);
			mb_ps_push(st + SS_EVEN, SS_HIT_COUNT, 0);
		}
	}

	double m = mix >= 0 ? (mix <= 1 ? mix : 1.0) : 0.0;
	double now = (double)(n - s->late); // the input sample playing now
	_Bool still = st[SS_STILL] >= (double)s->overlap;
	for (long c = 0; c < s->ps.channels; c++) {
		double *y = s->sums + c * (s->smask + 1) + (n & s->smask);
		double dry = s->ps.x[c * (s->ps.mask + 1) + ((n - s->late) & s->ps.mask)];
		out[c] = still ? dry : *y;
		*y = 0;
	}
	if (s->set[SS_PRE] > 0) {
		for (int h = SS_HIT_COUNT - 1; h >= 0; h--) {
			double delay = 0, speed = r, rest = 1;
			double tap = mb_ss_cover(s, h, now, r, &delay, &speed, &rest);
			if (tap == 0 || (still && delay == (double)s->late)) {
				continue; // (at rest it reads what plays anyway)
			}
			for (long c = 0; c < s->ps.channels; c++) {
				out[c] = rest * out[c] + tap * mb_ps_read(s->ps.x + c * (s->ps.mask + 1), s->ps.mask, n, delay, speed, &s->ps.k);
			}
		}
	}
	if (m < 1) {
		for (long c = 0; c < s->ps.channels; c++) {
			double dry = s->ps.x[c * (s->ps.mask + 1) + ((n - s->late) & s->ps.mask)];
			out[c] = (1.0 - m) * dry + m * out[c];
		}
	}

	// (the frame's parts, the last of them just before its first sample plays)
	long at = (n + 1) % s->hop;
	if (at == 0) {
		mb_ss_begin(s, n, r);
	} else if (3 * at == s->spread) {
		mb_ss_move(s, s->bins / 2);
	} else if (3 * at == 2 * s->spread) {
		mb_ss_move(s, s->bins);
	} else if (at == s->spread) {
		mb_ss_finish(s, n);
	}
	return heard[PS_END] < 0 || now < heard[PS_END];
}

#endif
