/*
 * FastUI::Light: pictures made of light, for the terminal (MB::Sound::Stage;
 * design/notes/stage.md).
 *
 * A picture is light on a grid of square dots, 2 across and 4 down in each
 * character cell: a contiguous Numo::SFloat [rows * 4, columns * 2, 3], red,
 * green, and blue from 0 (the ground) to 1.  These are the steps that are too
 * slow in Ruby for 30 pictures a second at 200x56 cells, each the exact
 * mirror of a method of MB::Sound::Stage::LightRuby (same light, same cells;
 * spec/ext/mb/sound/fast_ui_light_spec.rb compares them):
 *
 * - cells:   light to characters, half blocks or Braille, into a cell grid
 * - stamp:   a letter's coverage at a fractional place, in a color
 * - trace:   samples as a thick line
 * - fuzz:    seeded loose dots and a glow around what is lit
 * - crumble: what is lit falling to dust
 * - over:    the brighter of two pictures, the second through a color matrix
 *
 * A picture of BIG_PICTURE dots or more is worked on without Ruby's lock, so
 * the render thread never waits for it.  Safe because every buffer is held by
 * the caller for the whole call, and only the painter that owns a picture and
 * its grid writes them.
 */

#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <ruby.h>
#include <ruby/thread.h>
#include "numo/narray.h"
#include "mb_term_grid.h"

// Dots from which the work runs without Ruby's lock (about 45x20 cells; less
// takes well under 0.1 ms, less than letting go of the lock is worth)
#define BIG_PICTURE 8000

// Below this a cell stays empty (what #cells calls dark)
#define DARK 0.03

struct light {
	float *p;
	long w, h; // dots
};

static struct light light_of(VALUE v, int write)
{
	if (CLASS_OF(v) != numo_cSFloat || RNARRAY_NDIM(v) != 3 || RNARRAY_SHAPE(v)[2] != 3 || !RTEST(nary_check_contiguous(v))) {
		rb_raise(rb_eArgError, "A picture's light must be a contiguous Numo::SFloat of [rows * 4, columns * 2, 3]");
	}
	if (write) {
		rb_check_frozen(v);
	}
	struct light l;
	l.h = (long)RNARRAY_SHAPE(v)[0];
	l.w = (long)RNARRAY_SHAPE(v)[1];
	l.p = l.w * l.h == 0 ? NULL : (float *)((write ? nary_get_pointer_for_write(v) : nary_get_pointer_for_read(v)) + nary_get_offset(v));
	return l;
}

static void same_size(const struct light *a, const struct light *b)
{
	if (a->w != b->w || a->h != b->h) {
		rb_raise(rb_eArgError, "Pictures of different sizes (%ldx%ld and %ldx%ld dots)", a->w, a->h, b->w, b->h);
	}
}

static void rgb_of(VALUE v, double *rgb)
{
	Check_Type(v, T_ARRAY);
	if (RARRAY_LEN(v) != 3) {
		rb_raise(rb_eArgError, "A color of light is [red, green, blue], each 0..1");
	}
	for (long i = 0; i < 3; i++) {
		rgb[i] = NUM2DBL(rb_ary_entry(v, i));
	}
}

// Runs +fn+ on +job+, without Ruby's lock when the picture is big
static void run(void *(*fn)(void *), void *job, const struct light *l)
{
	if (l->w * l->h >= BIG_PICTURE) {
		// (no unblock function: each takes a millisecond or two)
		rb_thread_call_without_gvl(fn, job, NULL, NULL);
	} else {
		fn(job);
	}
}

static inline double max2(double a, double b)
{
	return a > b ? a : b;
}

static inline double brightness(const float *p)
{
	return max2(max2((double)p[0], (double)p[1]), (double)p[2]);
}

static inline double unit(double v)
{
	return v > 0.0 ? (v < 1.0 ? v : 1.0) : 0.0; // (NaN: 0)
}

static inline void brighten(float *p, double r, double g, double b)
{
	if (r > (double)p[0]) {
		p[0] = (float)r;
	}
	if (g > (double)p[1]) {
		p[1] = (float)g;
	}
	if (b > (double)p[2]) {
		p[2] = (float)b;
	}
}

static inline uint32_t mix32(uint32_t h)
{
	h ^= h >> 16;
	h *= 0x85ebca6bu;
	h ^= h >> 13;
	h *= 0xc2b2ae35u;
	h ^= h >> 16;
	return h;
}

// A number from the seed, the dot, and a count: the same wherever and in
// whatever order it is asked for
static inline uint32_t draw(uint32_t seed, uint32_t dot, uint32_t count)
{
	return mix32(mix32(mix32(seed + 0x9e3779b1u) ^ dot) ^ (count * 0x9e3779b1u));
}

static inline double draw01(uint32_t seed, uint32_t dot, uint32_t count)
{
	return (double)draw(seed, dot, count) / 4294967296.0;
}

/* ---- cells ---- */

struct cells_job {
	struct light l;
	struct mb_term_grid *g;
	long x, y;
	double ground[3];
	int step;
};

// Light +c+ over ground +g+ as 0..255, in steps of +step+ (fewer different
// colors: fewer cells to send)
static inline int32_t level(double c, double g, int step)
{
	double v = g + (255.0 - g) * unit(c);
	int32_t q = (int32_t)floor(v / (double)step + 0.5) * step;
	return q > 255 ? 255 : q;
}

static inline int32_t pack(const double *c, const struct cells_job *j)
{
	return (level(c[0], j->ground[0], j->step) << 16) | (level(c[1], j->ground[1], j->step) << 8) | level(c[2], j->ground[2], j->step);
}

static const uint8_t braille_bits[8] = { 0x01, 0x08, 0x02, 0x10, 0x04, 0x20, 0x40, 0x80 };

static void *cells_run(void *arg)
{
	const struct cells_job *j = arg;
	struct mb_term_grid *g = j->g;
	long cols = j->l.w / 2, rows = j->l.h / 4;
	for (long cy = 0; cy < rows; cy++) {
		long gy = j->y + cy;
		if (gy < 0 || gy >= g->height) {
			continue;
		}
		for (long cx = 0; cx < cols; cx++) {
			long gx = j->x + cx;
			if (gx < 0 || gx >= g->width) {
				continue;
			}
			long at = gy * g->width + gx;
			double v[8][3], b[8];
			double top = 0.0;
			for (int k = 0; k < 8; k++) {
				const float *p = j->l.p + ((cy * 4 + k / 2) * j->l.w + cx * 2 + k % 2) * 3;
				for (int c = 0; c < 3; c++) {
					v[k][c] = unit((double)p[c]);
				}
				b[k] = max2(max2(v[k][0], v[k][1]), v[k][2]);
				top = max2(top, b[k]);
			}
			g->attr[at] = 0;
			if (top < DARK) {
				g->cp[at] = ' ';
				g->fg[at] = -1;
				g->bg[at] = -1;
				continue;
			}

			// As two halves, each its dots' mean
			double half[2][3];
			double half_loss = 0.0;
			for (int t = 0; t < 2; t++) {
				for (int c = 0; c < 3; c++) {
					double m = (v[t * 4][c] + v[t * 4 + 1][c] + v[t * 4 + 2][c] + v[t * 4 + 3][c]) / 4.0;
					half[t][c] = m;
					for (int k = 0; k < 4; k++) {
						double d = v[t * 4 + k][c] - m;
						half_loss += d * d;
					}
				}
			}

			// As Braille: the dots at least half as bright as the brightest in
			// their mean color, over the others' mean
			double on[3] = { 0.0, 0.0, 0.0 }, off[3] = { 0.0, 0.0, 0.0 };
			int lit = 0;
			uint32_t code = 0;
			for (int k = 0; k < 8; k++) {
				int is = b[k] > top * 0.5;
				if (is) {
					lit++;
					code |= braille_bits[k];
				}
				for (int c = 0; c < 3; c++) {
					if (is) {
						on[c] += v[k][c];
					} else {
						off[c] += v[k][c];
					}
				}
			}
			for (int c = 0; c < 3; c++) {
				on[c] /= (double)lit;
				off[c] = lit < 8 ? off[c] / (double)(8 - lit) : 0.0;
			}
			double dot_loss = 0.0;
			for (int k = 0; k < 8; k++) {
				const double *m = (code & braille_bits[k]) ? on : off;
				for (int c = 0; c < 3; c++) {
					double d = v[k][c] - m[c];
					dot_loss += d * d;
				}
			}

			// (Braille's dots leave gaps, so it must be clearly nearer: letters
			// stay solid)
			if (dot_loss < half_loss * 0.6) {
				g->cp[at] = 0x2800 + code;
				g->fg[at] = pack(on, j);
				g->bg[at] = max2(max2(off[0], off[1]), off[2]) < DARK ? -1 : pack(off, j);
				continue;
			}
			// (a dark half shows the terminal's own ground)
			int up = max2(max2(half[0][0], half[0][1]), half[0][2]) >= DARK;
			int down = max2(max2(half[1][0], half[1][1]), half[1][2]) >= DARK;
			int32_t a = pack(half[0], j), z = pack(half[1], j);
			g->bg[at] = -1;
			if (up && down) {
				g->cp[at] = a == z ? 0x2588 : 0x2580;
				g->fg[at] = a;
				if (a != z) {
					g->bg[at] = z;
				}
			} else if (up || down) {
				g->cp[at] = up ? 0x2580 : 0x2584;
				g->fg[at] = up ? a : z;
			} else {
				g->cp[at] = ' ';
				g->fg[at] = -1;
			}
		}
	}
	return NULL;
}

/*
 * cells(grid, light, x, y, ground, step) -> nil
 *
 * Writes the picture into +grid+ with its corner at cell (+x+, +y+), every
 * cell of it, clipped to the grid (MB::Term's #frame then sends those that
 * changed).  Each cell is drawn the way that loses less: two half blocks of
 * any two colors, or Braille dots of one color over another.  +ground+
 * (0xRRGGBB) is what 0 light is mixed from; +step+ (1..64) rounds colors.
 */
static VALUE light_cells(VALUE self, VALUE grid, VALUE light, VALUE x, VALUE y, VALUE ground, VALUE step)
{
	struct cells_job j;
	j.g = mb_term_grid_get(grid);
	j.l = light_of(light, 0);
	if (j.l.w % 2 != 0 || j.l.h % 4 != 0) {
		rb_raise(rb_eArgError, "A picture is a whole number of cells, 2 dots by 4 (got %ldx%ld dots)", j.l.w, j.l.h);
	}
	j.x = NUM2LONG(x);
	j.y = NUM2LONG(y);
	int32_t gr = NUM2INT(ground);
	j.ground[0] = (double)((gr >> 16) & 255);
	j.ground[1] = (double)((gr >> 8) & 255);
	j.ground[2] = (double)(gr & 255);
	j.step = NUM2INT(step);
	if (j.step < 1 || j.step > 64) {
		rb_raise(rb_eArgError, "The color step is 1..64 (got %d)", j.step);
	}
	run(cells_run, &j, &j.l);
	RB_GC_GUARD(grid);
	RB_GC_GUARD(light);
	return Qnil;
}

/* ---- stamp ---- */

/*
 * stamp(light, cover, x, y, rgb) -> nil
 *
 * Puts +cover+ (a contiguous 2D SFloat, 0..1 a dot) into the picture in the
 * color +rgb+, its corner at the dot (+x+, +y+), which may be fractional (it
 * is then blended between dots) or outside.  Where the picture is brighter it
 * stays.
 */
static VALUE light_stamp(VALUE self, VALUE light, VALUE cover, VALUE xv, VALUE yv, VALUE rgb_v)
{
	struct light l = light_of(light, 1);
	if (CLASS_OF(cover) != numo_cSFloat || RNARRAY_NDIM(cover) != 2 || !RTEST(nary_check_contiguous(cover))) {
		rb_raise(rb_eArgError, "The cover must be a contiguous 2D Numo::SFloat");
	}
	long ch = (long)RNARRAY_SHAPE(cover)[0], cw = (long)RNARRAY_SHAPE(cover)[1];
	double x = NUM2DBL(xv), y = NUM2DBL(yv);
	double rgb[3];
	rgb_of(rgb_v, rgb);
	if (!isfinite(x) || !isfinite(y) || fabs(x) > 1e6 || fabs(y) > 1e6 || cw == 0 || ch == 0 || l.p == NULL) {
		return Qnil;
	}
	const float *cp = (const float *)(nary_get_pointer_for_read(cover) + nary_get_offset(cover));
	long x0 = (long)floor(x), y0 = (long)floor(y);
	double fx = x - (double)x0, fy = y - (double)y0;
	for (long r = 0; r <= ch; r++) {
		long py = y0 + r;
		if (py < 0 || py >= l.h) {
			continue;
		}
		for (long c = 0; c <= cw; c++) {
			long px = x0 + c;
			if (px < 0 || px >= l.w) {
				continue;
			}
			double a = r < ch && c < cw ? (double)cp[r * cw + c] : 0.0;
			double left = r < ch && c > 0 ? (double)cp[r * cw + c - 1] : 0.0;
			double up = r > 0 && c < cw ? (double)cp[(r - 1) * cw + c] : 0.0;
			double both = r > 0 && c > 0 ? (double)cp[(r - 1) * cw + c - 1] : 0.0;
			double v = (a * (1.0 - fx) + left * fx) * (1.0 - fy) + (up * (1.0 - fx) + both * fx) * fy;
			if (v > 0.0) {
				brighten(l.p + (py * l.w + px) * 3, v * rgb[0], v * rgb[1], v * rgb[2]);
			}
		}
	}
	RB_GC_GUARD(light);
	RB_GC_GUARD(cover);
	return Qnil;
}

/* ---- trace ---- */

struct trace_job {
	struct light l;
	const float *d;
	long n, x, y, w, h;
	double lo, hi, pen, rgb[3];
};

static void *trace_run(void *arg)
{
	const struct trace_job *j = arg;
	double half = j->pen / 2.0;
	for (long c = 0; c < j->w; c++) {
		long px = j->x + c;
		if (px < 0 || px >= j->l.w) {
			continue;
		}
		// The samples under the pen, and the next, so that the line has no gaps
		long i0 = (long)floor(((double)c + 0.5 - half) * (double)j->n / (double)j->w);
		long i1 = (long)floor(((double)c + 0.5 + half) * (double)j->n / (double)j->w) + 1;
		if (i0 < 0) {
			i0 = 0;
		}
		if (i1 > j->n - 1) {
			i1 = j->n - 1;
		}
		int seen = 0;
		double mn = 0.0, mx = 0.0;
		for (long i = i0; i <= i1; i++) {
			double v = (double)j->d[i];
			if (isnan(v)) {
				continue;
			}
			if (!seen || v < mn) {
				mn = v;
			}
			if (!seen || v > mx) {
				mx = v;
			}
			seen = 1;
		}
		if (!seen) {
			continue;
		}
		double span = (double)j->h - j->pen;
		double top = unit((j->hi - mx) / (j->hi - j->lo)) * span;
		double bot = unit((j->hi - mn) / (j->hi - j->lo)) * span + j->pen;
		for (long r = (long)floor(top); r < j->h && (double)r < bot; r++) {
			long py = j->y + r;
			if (py < 0 || py >= j->l.h) {
				continue;
			}
			// How much of the dot the pen covers
			double a = max2((double)r, top);
			double b = (double)(r + 1) < bot ? (double)(r + 1) : bot;
			double v = b - a;
			if (v > 0.0) {
				brighten(j->l.p + (py * j->l.w + px) * 3, v * j->rgb[0], v * j->rgb[1], v * j->rgb[2]);
			}
		}
	}
	return NULL;
}

/*
 * trace(light, data, x, y, w, h, lo, hi, pen, rgb) -> nil
 *
 * Draws +data+ (a contiguous 1D SFloat) as a line +pen+ dots thick in the
 * +w+ x +h+ dots from (+x+, +y+), +hi+ at the top and +lo+ at the bottom,
 * values outside held at the edge, NaN left out.
 */
static VALUE light_trace(int argc, VALUE *argv, VALUE self)
{
	if (argc != 10) {
		rb_raise(rb_eArgError, "trace takes 10 arguments, not %d", argc);
	}
	struct trace_job j;
	j.l = light_of(argv[0], 1);
	VALUE data = argv[1];
	if (CLASS_OF(data) != numo_cSFloat || RNARRAY_NDIM(data) != 1 || !RTEST(nary_check_contiguous(data))) {
		rb_raise(rb_eArgError, "The data must be a contiguous 1D Numo::SFloat");
	}
	j.n = (long)RNARRAY_SIZE(data);
	j.x = NUM2LONG(argv[2]);
	j.y = NUM2LONG(argv[3]);
	j.w = NUM2LONG(argv[4]);
	j.h = NUM2LONG(argv[5]);
	j.lo = NUM2DBL(argv[6]);
	j.hi = NUM2DBL(argv[7]);
	j.pen = NUM2DBL(argv[8]);
	rgb_of(argv[9], j.rgb);
	if (!(j.pen > 0.0)) {
		rb_raise(rb_eArgError, "The pen is a positive number of dots");
	}
	if (j.pen > (double)j.h) {
		j.pen = (double)j.h;
	}
	if (j.n == 0 || j.w <= 0 || j.h <= 0 || !(j.hi > j.lo) || j.l.p == NULL) {
		return Qnil;
	}
	j.d = (const float *)(nary_get_pointer_for_read(data) + nary_get_offset(data));
	run(trace_run, &j, &j.l);
	RB_GC_GUARD(argv[0]);
	RB_GC_GUARD(data);
	return Qnil;
}

/* ---- fuzz ---- */

struct fuzz_job {
	struct light out, l;
	float *d;
	double amount, reach, rgb[3];
	uint32_t seed;
	int64_t step;
};

static inline float least(float a, float b)
{
	return b < a ? b : a;
}

// How far each dot is from the nearest lit one (a chamfer distance: 1 to the
// side, 1.5 to the corner, so that floats add up exactly)
static void distances(float *d, const struct light *l)
{
	long w = l->w, h = l->h;
	for (long i = 0; i < w * h; i++) {
		d[i] = brightness(l->p + i * 3) > 0.4 ? 0.0f : 10000.0f;
	}
	for (long y = 0; y < h; y++) {
		for (long x = 0; x < w; x++) {
			float *p = d + y * w + x;
			float m = *p;
			if (x > 0) {
				m = least(m, p[-1] + 1.0f);
			}
			if (y > 0) {
				m = least(m, p[-w] + 1.0f);
				if (x > 0) {
					m = least(m, p[-w - 1] + 1.5f);
				}
				if (x < w - 1) {
					m = least(m, p[-w + 1] + 1.5f);
				}
			}
			*p = m;
		}
	}
	for (long y = h - 1; y >= 0; y--) {
		for (long x = w - 1; x >= 0; x--) {
			float *p = d + y * w + x;
			float m = *p;
			if (x < w - 1) {
				m = least(m, p[1] + 1.0f);
			}
			if (y < h - 1) {
				m = least(m, p[w] + 1.0f);
				if (x < w - 1) {
					m = least(m, p[w + 1] + 1.5f);
				}
				if (x > 0) {
					m = least(m, p[w - 1] + 1.5f);
				}
			}
			*p = m;
		}
	}
}

static void *fuzz_run(void *arg)
{
	const struct fuzz_job *j = arg;
	long n = j->l.w * j->l.h;
	memcpy(j->out.p, j->l.p, sizeof(float) * 3 * (size_t)n);
	distances(j->d, &j->l);
	double far = j->reach * 7.0; // (e^-7: nothing to see)
	for (long i = 0; i < n; i++) {
		double d = (double)j->d[i];
		if (d <= 0.0 || d > far) {
			continue;
		}
		double near = exp(-d / j->reach);
		double part = near * j->amount;
		double v = part * part * 0.28; // (the glow)
		if (d > 2.0) {
			// Each dot draws again every ten steps, a tenth of them at a time
			int64_t phase = (int64_t)(draw(j->seed, (uint32_t)i, 0xffffffffu) % 10u);
			int64_t s = j->step + phase;
			int64_t turn = s >= 0 ? s / 10 : -((-s + 9) / 10);
			if (draw01(j->seed, (uint32_t)i, (uint32_t)turn) < part * 0.9) {
				v = max2(v, 0.35 + 0.65 * unit(part * 1.4));
			}
		}
		brighten(j->out.p + i * 3, v * j->rgb[0], v * j->rgb[1], v * j->rgb[2]);
	}
	return NULL;
}

/*
 * fuzz(out, light, amount, reach, seed, step, rgb) -> nil
 *
 * +light+ with loose dots and a glow in +rgb+ around what is lit, into +out+
 * (another picture of the same size).  +amount+ 0..1 is how much, +reach+ in
 * dots how far out.  A tenth of the dots draw new places at each +step+ (an
 * Integer), from +seed+: the same step gives the same dots.
 */
static VALUE light_fuzz(VALUE self, VALUE out, VALUE light, VALUE amount, VALUE reach, VALUE seed, VALUE step, VALUE rgb)
{
	struct fuzz_job j;
	j.out = light_of(out, 1);
	j.l = light_of(light, 0);
	same_size(&j.out, &j.l);
	j.amount = NUM2DBL(amount);
	j.reach = NUM2DBL(reach);
	j.seed = (uint32_t)NUM2ULL(seed);
	j.step = NUM2LL(step);
	rgb_of(rgb, j.rgb);
	if (!(j.reach > 0.0)) {
		rb_raise(rb_eArgError, "The reach is a positive number of dots");
	}
	if (j.l.p == NULL) {
		return Qnil;
	}
	if (j.out.p == j.l.p) {
		rb_raise(rb_eArgError, "The result needs a picture of its own");
	}
	VALUE hold;
	j.d = ALLOCV_N(float, hold, (size_t)(j.l.w * j.l.h));
	run(fuzz_run, &j, &j.l);
	ALLOCV_END(hold);
	RB_GC_GUARD(out);
	RB_GC_GUARD(light);
	return Qnil;
}

/* ---- crumble ---- */

struct crumble_job {
	struct light out, l;
	double gone;
	uint32_t seed;
};

static void *crumble_run(void *arg)
{
	const struct crumble_job *j = arg;
	long w = j->l.w, h = j->l.h;
	memset(j->out.p, 0, sizeof(float) * 3 * (size_t)(w * h));
	double keep = 1.0 - 0.72 * j->gone;
	for (long i = 0; i < w * h; i++) {
		const float *p = j->l.p + i * 3;
		if (brightness(p) < DARK || draw01(j->seed, (uint32_t)i, 0) > keep) {
			continue;
		}
		double go = j->gone * j->gone * (6.0 + 44.0 * draw01(j->seed, (uint32_t)i, 1));
		double way = draw01(j->seed, (uint32_t)i, 2) * 2.0 * M_PI;
		long x = i % w + (long)floor(cos(way) * go + 0.5);
		long y = i / w + (long)floor(sin(way) * go * 0.6 + 0.5);
		if (x >= 0 && x < w && y >= 0 && y < h) {
			brighten(j->out.p + (y * w + x) * 3, (double)p[0], (double)p[1], (double)p[2]);
		}
	}
	return NULL;
}

/*
 * crumble(out, light, gone, seed) -> nil
 *
 * +light+ falling apart, into +out+: at +gone+ 0 whole, at 1 dust.  Dots go
 * out one by one and those left drift, each its own way from +seed+.
 */
static VALUE light_crumble(VALUE self, VALUE out, VALUE light, VALUE gone, VALUE seed)
{
	struct crumble_job j;
	j.out = light_of(out, 1);
	j.l = light_of(light, 0);
	same_size(&j.out, &j.l);
	j.gone = unit(NUM2DBL(gone));
	j.seed = (uint32_t)NUM2ULL(seed);
	if (j.l.p == NULL) {
		return Qnil;
	}
	if (j.out.p == j.l.p) {
		rb_raise(rb_eArgError, "The result needs a picture of its own");
	}
	run(crumble_run, &j, &j.l);
	RB_GC_GUARD(out);
	RB_GC_GUARD(light);
	return Qnil;
}

/* ---- over ---- */

struct over_job {
	struct light out, a, b;
	double m[9];
};

static void *over_run(void *arg)
{
	const struct over_job *j = arg;
	long n = j->a.w * j->a.h;
	const double *m = j->m;
	for (long i = 0; i < n; i++) {
		const float *a = j->a.p + i * 3, *b = j->b.p + i * 3;
		double r = (double)b[0], g = (double)b[1], u = (double)b[2];
		double x = m[0] * r + m[1] * g + m[2] * u;
		double y = m[3] * r + m[4] * g + m[5] * u;
		double z = m[6] * r + m[7] * g + m[8] * u;
		float *o = j->out.p + i * 3;
		o[0] = (float)max2((double)a[0], x);
		o[1] = (float)max2((double)a[1], y);
		o[2] = (float)max2((double)a[2], z);
	}
	return NULL;
}

/*
 * over(out, a, b, matrix) -> nil
 *
 * The brighter of +a+ and +b+ in each color, into +out+ (which may be one of
 * them), +b+ first through +matrix+ (9 numbers, row by row: red, green, and
 * blue out of red, green, and blue).
 */
static VALUE light_over(VALUE self, VALUE out, VALUE a, VALUE b, VALUE matrix)
{
	struct over_job j;
	j.out = light_of(out, 1);
	j.a = light_of(a, 0);
	j.b = light_of(b, 0);
	same_size(&j.out, &j.a);
	same_size(&j.out, &j.b);
	Check_Type(matrix, T_ARRAY);
	if (RARRAY_LEN(matrix) != 9) {
		rb_raise(rb_eArgError, "A color matrix is 9 numbers");
	}
	for (long i = 0; i < 9; i++) {
		j.m[i] = NUM2DBL(rb_ary_entry(matrix, i));
	}
	if (j.a.p == NULL) {
		return Qnil;
	}
	run(over_run, &j, &j.a);
	RB_GC_GUARD(out);
	RB_GC_GUARD(a);
	RB_GC_GUARD(b);
	return Qnil;
}

void mb_fast_ui_init_light(VALUE mFastUI)
{
	VALUE m = rb_define_module_under(mFastUI, "Light");
	rb_define_module_function(m, "cells", light_cells, 6);
	rb_define_module_function(m, "stamp", light_stamp, 5);
	rb_define_module_function(m, "trace", light_trace, -1);
	rb_define_module_function(m, "fuzz", light_fuzz, 7);
	rb_define_module_function(m, "crumble", light_crumble, 4);
	rb_define_module_function(m, "over", light_over, 4);
}
