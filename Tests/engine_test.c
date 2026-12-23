// Offline checks of the real-time engine: cc -O2 Tests/engine_test.c Sources/Engine/engine.c -framework Accelerate -framework CoreAudio
#include "../Sources/Engine/engine.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
static int fails; static void check(const char *n, int ok, double v) { printf("%s  %-44s %.6g\n", ok ? "ok  " : "FAIL", n, v); fails += !ok; }
static HJParams flat(void) { return (HJParams){.width = 1, .hall = 1.4f, .gainA = 1, .gainB = 1, .trimB = 1, .ceiling = 0.98f, .targetLUFS = -18}; }
enum { N = 48000 * 4, B = 480 };
static float in[N * 2], A[N * 2], O[N * 2];
static double go(HJEngine *e, int n) { clock_t t = clock(); for (int i = 0; i + B <= n; i += B) hj_process(e, in + i * 2, in + i * 2 + 1, 2, A + i * 2, 2, O + i * 2, 2, B); return (double)(clock() - t) / CLOCKS_PER_SEC / (n / 48000.0); }
static uint32_t r = 7; static float rnd(void) { r ^= r << 13; r ^= r >> 17; r ^= r << 5; return (int32_t)r / 2147483648.f; }
int main(void) {
    const int L = hj_latency(); HJParams p = flat();
    { HJEngine *e = hj_new(48000); hj_set(e, &p); for (int i = 0; i < N * 2; i++) in[i] = 0.3f * rnd(); go(e, N); double m = 0, d = 0; for (int i = 48000; i < N - 2000; i++) { m = fmax(m, fabs(A[2 * i] - in[2 * (i - L)])); d = fmax(d, fabs(A[2 * i + 1] - O[2 * i + 1])); }
      check("flat chain is transparent", m < 2e-6, m); check("both speakers get identical samples", d == 0, d); hj_free(e); }
    { HJEngine *e = hj_new(48000); p = flat(); p.delayA = 5400; hj_set(e, &p); go(e, N); double m = 0; for (int i = 60000; i < N - 2000; i++) m = fmax(m, fabs(A[2 * i] - O[2 * (i - 5400)])); check("delay line is sample exact", m == 0, m);
      for (int i = 0; i < 400; i++) { p.delayA = 5400 + i % 7; hj_set(e, &p); hj_process(e, in, in + 1, 2, A, 2, O, 2, B); } check("rapid parameter changes stay finite", isfinite(A[0]), A[0]); hj_free(e); }
    { HJEngine *e = hj_new(48000); p = flat(); hj_set(e, &p); float *h = calloc(HJ_FIR, 4), *g = calloc(HJ_FIR, 4); for (int i = 0; i < HJ_FIR; i++) h[i] = 0.02f * rnd() * expf(-i / 900.f); g[0] = 0.5f; hj_set_fir(e, h, g); go(e, N); double m = 0; for (int i = 60000; i < 60300; i++) { double s = 0; for (int k = 0; k < HJ_FIR; k++) s += h[k] * in[2 * (i - L - k)]; m = fmax(m, fabs(s - A[2 * i])); } check("FIR equals direct convolution", m < 1e-5, m); m = 0; for (int i = 60000; i < 90000; i++) m = fmax(m, fabs(O[2 * i] - 0.5 * in[2 * (i - L)])); check("speakers have independent filters", m < 2e-6, m);
      for (int i = 0; i < 60; i++) { hj_set_fir(e, i & 1 ? h : g, g); hj_process(e, in, in + 1, 2, A, 2, O, 2, B); } check("rapid filter swaps", isfinite(A[1]), A[1]); hj_free(e); }
    { HJEngine *e = hj_new(48000); p = flat(); p.ceiling = 0.89f; hj_set(e, &p); for (int i = 0; i < N; i++) in[2 * i] = in[2 * i + 1] = 2.2f * sinf(2 * M_PI * 12000.0 * i / 48000 + 0.785398f) * (i % 9000 < 3000); go(e, N); double s = 0, tp = 0; for (int i = 10; i < N - 10; i++) { s = fmax(s, fabs(A[2 * i])); for (int q = 1; q < 8; q++) { double v = 0; for (int k = -9; k <= 9; k++) { double x = k - q / 8.0; v += A[2 * (i + k)] * sin(M_PI * x) / (M_PI * x) * (0.5 + 0.5 * cos(M_PI * x / 10)); } tp = fmax(tp, fabs(v)); } } check("limiter holds sample peak", s <= 0.8901, s); check("limiter holds true peak within 0.5 dB", 20 * log10(tp / 0.89) < 0.5, 20 * log10(tp / 0.89)); hj_free(e); }
    { HJEngine *e = hj_new(48000); p = flat(); for (int i = 0; i < N * 2; i++) in[i] = 0.2f * rnd(); float *h = calloc(HJ_FIR, 4); h[0] = 0.4f; hj_set_fir(e, h, h); p.bypass = 1; hj_set(e, &p); go(e, N); go(e, N); double a = 0, b = 0; for (int i = N / 2; i < N; i++) { a += A[2 * i] * A[2 * i]; b += 0.16 * in[2 * i] * in[2 * i]; } check("A/B original is loudness matched (dB)", fabs(10 * log10(a / b)) < 0.3, 10 * log10(a / b)); hj_free(e); }
    { HJEngine *e = hj_new(48000); p = flat(); p.dialogue = p.night = p.warmth = p.bass = p.vinyl = p.rain = p.space = p.stage = 1; p.width = 1.8f; p.autoLevel = 1; p.hall = 2.4f; hj_set(e, &p); for (int i = 0; i < N * 2; i++) in[i] = 0.5f * rnd() * (i % 50000 < 30000); double c = go(e, N); double mx = 0; int bad = 0; for (int i = 0; i < N * 2 - 2 * B; i++) { bad += !isfinite(A[i]) || !isfinite(O[i]); mx = fmax(mx, fmax(fabs(A[i]), fabs(O[i]))); } check("everything on: finite", !bad, bad); check("everything on: under the ceiling", mx <= 0.981, mx); check("everything on: CPU share of one core", c < 0.10, c);
      memset(in, 0, sizeof in); p = flat(); hj_set(e, &p); for (int k = 0; k < 4; k++) c = go(e, N); HJMeters m; hj_meters(e, &m); check("silence goes idle", m.idle == 1, c); hj_free(e); }
    { HJEngine *e = hj_new(48000); p = flat(); p.space = 1; p.hall = 2; hj_set(e, &p); memset(in, 0, sizeof in); in[96000] = 0.5f; go(e, N); double e1 = 0, e2 = 0; for (int i = 0; i < 9600; i++) { e1 += pow(O[2 * (60000 + i)], 2); e2 += pow(O[2 * (108000 + i)], 2); } double rt = 60 / (10 * log10(e1 / e2)); check("hall decay time near 2 s", rt > 1.0 && rt < 2.3, rt); hj_free(e); }
    printf(fails ? "%d FAILED\n" : "all passed\n", fails); return fails;
}
