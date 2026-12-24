/*
 * Dither for the quantizers (FastLofi.crush, FastClip.shape_dither): random
 * numbers added before rounding.  The sound and the settings are described
 * in GraphNode::Dither (lib/mb/sound/graph_node/dither.rb), which also has
 * the Ruby mirrors.
 *
 * The noise is triangular (the sum of two uniform numbers) and peaks at
 * +amount+ (0..1) steps of the quantizer.  It is indexed by time: every
 * sample moves the splitmix64 counter on by one, whether its number is used
 * or not, so the buffer size never matters and a voice that slept can skip
 * ahead by adding.
 *
 * The noise stops with the sound: after MB_DITHER_HOLD seconds below the
 * floor it fades over MB_DITHER_FADE seconds, and it is back at once with the
 * next louder sample.
 *
 * Contraction is off (clang) because the Ruby mirrors give exactly the same
 * samples.
 */
#ifndef MB_DITHER_H
#define MB_DITHER_H

#include <stdint.h>
#include <math.h>

#if defined(__clang__)
#define MB_DITHER_NO_CONTRACT _Pragma("clang fp contract(off)")
#else
#define MB_DITHER_NO_CONTRACT
#endif

// The length of a dither's state: [noise in use (in steps), samples since
// the last one above the floor].
#define MB_DITHER_STATE_LENGTH 2

// GraphNode::Dither::HOLD, FADE, QUIET (MB::Sound::QuietRun::QUIET), and
// DEPTH: the floor is -90 dB, or 1/64 of a step (-36 dB) if that is lower.
#define MB_DITHER_HOLD 0.02
#define MB_DITHER_FADE 0.05
#define MB_DITHER_QUIET 3.1622776601683795e-05
#define MB_DITHER_DEPTH 0.015625

// The splitmix64 counter's increment.
#define MB_DITHER_GAMMA 0x9E3779B97F4A7C15ULL

struct mb_dither {
	uint64_t counter;
	double noise;
	double since;
	double hold, fade; // samples
};

static inline void mb_dither_open(struct mb_dither *dp, const double *state, uint64_t counter, double fs)
{
	dp->counter = counter;
	dp->noise = state[0];
	dp->since = state[1];
	dp->hold = MB_DITHER_HOLD * fs;
	dp->fade = MB_DITHER_FADE * fs;
}

static inline void mb_dither_close(const struct mb_dither *dp, double *state, uint64_t *counter)
{
	state[0] = dp->noise;
	state[1] = dp->since;
	*counter = dp->counter;
}

// Moves on by one sample whose input's magnitude is +level+, for a quantizer
// step of +step+ (0 or more).
static inline void mb_dither_tick(struct mb_dither *dp, double level, double step)
{
	MB_DITHER_NO_CONTRACT
	double floor_level = step * MB_DITHER_DEPTH;
	if (!(floor_level < MB_DITHER_QUIET)) {
		floor_level = MB_DITHER_QUIET;
	}
	dp->counter += MB_DITHER_GAMMA;
	dp->since = level > floor_level ? 0.0 : dp->since + 1.0;
}

// Takes this sample's random number as the noise in use, at +amount+ (0..1;
// limited to it, NaN is 0) and the gate's level.
static inline void mb_dither_draw(struct mb_dither *dp, double amount)
{
	MB_DITHER_NO_CONTRACT
	double a = (float)amount;
	double past = dp->since - dp->hold;
	if (a > 1.0) {
		a = 1.0;
	}
	if (!(a > 0) || past >= dp->fade) {
		dp->noise = 0;
		return;
	}
	if (past > 0) {
		a *= 1.0 - past / dp->fade;
	}

	uint64_t z = dp->counter;
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
	z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
	z ^= z >> 31;
	double u = (double)(z >> 32) * 0x1.0p-32;
	double v = (double)(z & 0xFFFFFFFFULL) * 0x1.0p-32;
	dp->noise = (u + v - 1.0) * a;
}

// Rounds +x+ with +noise+ (in steps) to a multiple of +step+ (0 or more), in
// the float operations GraphNode::Quantize and Crusher do without dither (so
// a noise of 0 gives their samples); a step of 0, Infinity, or NaN leaves +x+
// as it is.
static inline float mb_dither_round(float x, double noise, float step)
{
	MB_DITHER_NO_CONTRACT
	if (!(step > 0) || isinf(step)) {
		return x;
	}
	if (noise != 0) {
		double sum = (double)x + noise * (double)step;
		x = (float)sum;
	}
	float ratio = x / step;
	return roundf(ratio) * step;
}

#endif
