/*
 * A small real FFT in double precision, for kernels that transform inside a
 * step (a call back to Ruby's Pocketfft would split them).  Sizes are powers of
 * two from 8.  Tables come from the caller: +c+ and +s+ hold cos and sin of
 * 2 pi k / n for k in 0...n.
 */
#ifndef MB_FFT_H
#define MB_FFT_H

#include <string.h>

// The forward complex FFT of +n+ points (a power of two) in +xr+, +xi+, whose
// result is left there; +yr+, +yi+ are scratch.  Stockham's: every pass reads
// one pair of arrays and writes the other in order, radix 4 with a last pass of
// radix 2.  The tables' points are +every+ apart for this size.  (For the
// inverse, unscaled, swap the real and imaginary arrays.)
static void mb_fft_complex(double *restrict xr, double *restrict xi, double *restrict yr, double *restrict yi, long n, const double *restrict c, const double *restrict s, long every)
{
	double *ar = xr, *ai = xi, *br = yr, *bi = yi;
	long stride = 1;
	for (long left = n; left > 1; left /= left >= 4 ? 4 : 2) {
		if (left == 2) {
			for (long q = 0; q < stride; q++) {
				double r0 = ar[q], i0 = ai[q], r1 = ar[q + stride], i1 = ai[q + stride];
				br[q] = r0 + r1;
				bi[q] = i0 + i1;
				br[q + stride] = r0 - r1;
				bi[q + stride] = i0 - i1;
			}
			stride *= 2;
		} else {
			long m = left / 4;
			for (long p = 0; p < m; p++) {
				long t = p * stride * every;
				double c1 = c[t], s1 = s[t], c2 = c[2 * t], s2 = s[2 * t], c3 = c[3 * t], s3 = s[3 * t];
				const double *restrict r0 = ar + stride * p, *restrict i0 = ai + stride * p;
				const double *restrict r1 = r0 + stride * m, *restrict i1 = i0 + stride * m;
				const double *restrict r2 = r1 + stride * m, *restrict i2 = i1 + stride * m;
				const double *restrict r3 = r2 + stride * m, *restrict i3 = i2 + stride * m;
				double *restrict wr = br + stride * 4 * p, *restrict wi = bi + stride * 4 * p;
				for (long q = 0; q < stride; q++) {
					double apr = r0[q] + r2[q], api = i0[q] + i2[q], amr = r0[q] - r2[q], ami = i0[q] - i2[q];
					double bpr = r1[q] + r3[q], bpi = i1[q] + i3[q], bmr = r1[q] - r3[q], bmi = i1[q] - i3[q];
					// (each times e^(-i t), 2 t, 3 t; j (b - d) is (-bmi, bmr))
					double ur = amr + bmi, ui = ami - bmr;
					double vr = apr - bpr, vi = api - bpi;
					double zr = amr - bmi, zi = ami + bmr;
					wr[q] = apr + bpr;
					wi[q] = api + bpi;
					wr[q + stride] = ur * c1 + ui * s1;
					wi[q + stride] = ui * c1 - ur * s1;
					wr[q + 2 * stride] = vr * c2 + vi * s2;
					wi[q + 2 * stride] = vi * c2 - vr * s2;
					wr[q + 3 * stride] = zr * c3 + zi * s3;
					wi[q + 3 * stride] = zi * c3 - zr * s3;
				}
			}
			stride *= 4;
		}
		double *t = ar;
		ar = br;
		br = t;
		t = ai;
		ai = bi;
		bi = t;
	}
	if (ar != xr) {
		memcpy(xr, ar, sizeof(double) * (size_t)n);
		memcpy(xi, ai, sizeof(double) * (size_t)n);
	}
}

// The spectrum of the +n+ real samples +x+: n / 2 + 1 values in +re+, +im+.
// +work+ has room for 2 n values.
static void mb_fft_real(const double *restrict x, double *restrict re, double *restrict im, long n, const double *restrict c, const double *restrict s, double *restrict work)
{
	long h = n / 2;
	double *zr = work, *zi = work + h;
	for (long i = 0; i < h; i++) {
		zr[i] = x[2 * i];
		zi[i] = x[2 * i + 1];
	}
	mb_fft_complex(zr, zi, work + n, work + n + h, h, c, s, 2);
	re[0] = zr[0] + zi[0];
	im[0] = 0;
	re[h] = zr[0] - zi[0];
	im[h] = 0;
	for (long k = 1; k < h; k++) {
		double er = 0.5 * (zr[k] + zr[h - k]), ei = 0.5 * (zi[k] - zi[h - k]);
		double or = 0.5 * (zi[k] + zi[h - k]), oi = -0.5 * (zr[k] - zr[h - k]);
		re[k] = er + or * c[k] + oi * s[k];
		im[k] = ei + oi * c[k] - or * s[k];
	}
}

// The +n+ real samples of the spectrum +re+, +im+ (n / 2 + 1 values; the
// imaginary parts of the first and last are taken as 0) into +x+, scaled so
// that it undoes mb_fft_real.  +work+ has room for 2 n values.
static void mb_fft_real_inverse(const double *restrict re, const double *restrict im, double *restrict x, long n, const double *restrict c, const double *restrict s, double *restrict work)
{
	long h = n / 2;
	double *zr = work, *zi = work + h;
	double scale = 1.0 / (double)n;
	zr[0] = (re[0] + re[h]) * scale;
	zi[0] = (re[0] - re[h]) * scale;
	for (long k = 1; k < h; k++) {
		double er = re[k] + re[h - k], ei = im[k] - im[h - k];
		double dr = re[k] - re[h - k], di = im[k] + im[h - k];
		// (the odd half times e^(i t), then times i)
		double or = dr * c[k] - di * s[k], oi = dr * s[k] + di * c[k];
		zr[k] = (er - oi) * scale;
		zi[k] = (ei + or) * scale;
	}
	mb_fft_complex(zi, zr, work + n, work + n + h, h, c, s, 2);
	for (long i = 0; i < h; i++) {
		x[2 * i] = zr[i];
		x[2 * i + 1] = zi[i];
	}
}

#endif
