#include "engine.h"
#include <Accelerate/Accelerate.h>
#include <fenv.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define RING (1 << 17)
#define PARTS (HJ_FIR / HJ_PART)
#define LA 64                 // limiter look-ahead
#define TPD 6                 // true-peak interpolator delay
#define HALL 8

// MARK: small blocks
typedef struct { double b0, b1, b2, a1, a2; } BQ;
typedef struct { double z1, z2; } BZ;
static inline double run(const BQ *b, BZ *z, double x) { double y = b->b0 * x + z->z1; z->z1 = b->b1 * x - b->a1 * y + z->z2; z->z2 = b->b2 * x - b->a2 * y; return y; }
static BQ norm(double b0, double b1, double b2, double a0, double a1, double a2) { return (BQ){b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0}; }
static BQ lp(double f, double q, double fs) { double w = 2 * M_PI * f / fs, c = cos(w), a = sin(w) / (2 * q); return norm((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + a, -2 * c, 1 - a); }
static BQ hp(double f, double q, double fs) { double w = 2 * M_PI * f / fs, c = cos(w), a = sin(w) / (2 * q); return norm((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + a, -2 * c, 1 - a); }
static BQ pk(double f, double q, double g, double fs) { double A = pow(10, g / 40), w = 2 * M_PI * f / fs, c = cos(w), a = sin(w) / (2 * q); return norm(1 + a * A, -2 * c, 1 - a * A, 1 + a / A, -2 * c, 1 - a / A); }
static inline float smooth(float *v, float target, float k) { float d = target - *v; return *v = fabsf(d) < 1e-4f ? target : *v + d * k; } // snaps, so it really arrives

// MARK: convolver
typedef struct { float re[2][PARTS][HJ_PART], im[2][PARTS][HJ_PART]; } Filter; // [speaker][partition][bin]
typedef struct { float hist[2 * HJ_PART], out[HJ_PART]; float re[PARTS][HJ_PART], im[PARTS][HJ_PART]; } Conv;

// MARK: limiter
typedef struct { float hist[2][16]; float dl[2][LA + TPD]; int dp; float minv[LA]; int mini[LA], head, count; float box[LA]; double boxSum; int bp; float env; long long t; } Limiter;
static float tpCoef[3][12];
static void tpInit(void) { // 4x interpolation at 1/4, 2/4, 3/4 sample; windowed sinc, 12 taps
    for (int p = 1; p < 4; p++) { double s = 0; for (int k = 0; k < 12; k++) { double x = (k - 5) - p / 4.0, w = 0.5 + 0.5 * cos(M_PI * x / 6.5); double v = fabs(x) < 1e-9 ? 1 : sin(M_PI * x) / (M_PI * x); tpCoef[p - 1][k] = (float)(v * w); s += v * w; } for (int k = 0; k < 12; k++) tpCoef[p - 1][k] /= (float)s; }
}

struct HJEngine {
    double fs;
    HJParams slot[2], p; _Atomic int cur; int seen;
    // convolution
    FFTSetup fft; Filter *fir; _Atomic(Filter *) pending, retired; Conv cv[4]; int fdl, fill;
    float inq[4][HJ_PART];
    float dryq[2][HJ_PART];
    // tone blocks
    BZ zDiaPk[1], zDiaLo[1], zSideHP[1]; BQ bDiaPk, bDiaLo, bSideHP;
    BQ xl1, xh1, xl2, xh2; BZ zx[2][12]; float envN[3], mixN;
    float wPrev[2], wIn[2], mixW; BZ zDC[2], zWarm[2]; BQ bDC, bWarm;
    BQ gLP; BZ zg[2]; double gS[2][2], gA1, gA2, gA3, gM1, gM2, gTan; float gEnv, gDB, bassB; int gHold, gTick; // deep-bass guard
    BQ vLP, vHP, vLP2; BZ zv[4]; float vEnv, mixV;
    BQ rHP, rLP; BZ zr[2][2]; float *rl[2]; int rd, rp; float sStage;
    // hall
    float *hl[HALL]; int hn[HALL], hp_[HALL]; float hz[HALL], hg[HALL], hallSet; float *pre[2]; int pn, pp; BQ hHP; BZ zh[2]; float sSpace;
    // noise
    uint32_t rnd; float pink[3], rainLP[2], rainMod, rainT; struct { float a, d, ph, w, pan; } drop[24]; BQ popBP; BZ zpop[2]; float sVinyl, sRain;
    // loudness
    BQ k1, k2; BZ zk[6][2]; double eIn, eOut; float autoDB; double kFast;
    float sWidth, sDia, sBy, sMatch, gA, gB, tB;
    Limiter lim[2];
    float *ring[2]; unsigned w; int dly[2], old[2], fade;
    // probe
    float *pa, *pb; int pn_, pp_, prMute; _Atomic int prb;
    // meters
    _Atomic float mPeak[2], mGR, mIn, mOut, mAuto, mMatch; _Atomic long long frames; _Atomic int idle;
    long long quiet;
    float viz[5][HJ_VIZ]; _Atomic unsigned vw;
};
int hj_latency(void) { return HJ_PART + LA - 1 + TPD; }

HJEngine *hj_new(double fs) {
    HJEngine *e = calloc(1, sizeof *e); e->fs = fs; e->seen = -1; tpInit();
    e->fft = vDSP_create_fftsetup(11, kFFTRadix2);
    e->fir = calloc(1, sizeof(Filter));
    for (int s = 0; s < 2; s++) for (int k = 0; k < HJ_PART; k++) { e->fir->re[s][0][k] = 1; e->fir->im[s][0][k] = k ? 0 : 1; } // unity (bin 0 packs DC, Nyquist)
    const double B = M_SQRT1_2;
    e->bSideHP = hp(200, B, fs); e->bDiaPk = pk(2600, 0.7, 0, fs); e->bDiaLo = pk(250, 0.7, 0, fs);
    e->xl1 = lp(200, B, fs); e->xh1 = hp(200, B, fs); e->xl2 = lp(2500, B, fs); e->xh2 = hp(2500, B, fs);
    e->bDC = hp(12, B, fs); e->bWarm = hp(300, B, fs); e->gLP = lp(90, B, fs); e->gTan = tan(M_PI * 125 / fs); e->vLP = lp(110, B, fs); e->vHP = hp(110, B, fs); e->vLP2 = lp(480, B, fs);
    e->rHP = hp(250, 0.5, fs); e->rLP = lp(5500, 0.5, fs); e->rd = (int)lround(fs * 138e-6); if (e->rd < 1) e->rd = 1; for (int c = 0; c < 2; c++) e->rl[c] = calloc(64, 4);
    static const int L[HALL] = {1433, 1601, 1867, 2053, 2251, 2399, 2617, 2797};
    for (int i = 0; i < HALL; i++) { e->hn[i] = (int)(L[i] * fs / 48000 * 1.35); e->hl[i] = calloc(e->hn[i], 4); }
    e->pn = (int)(0.018 * fs); for (int c = 0; c < 2; c++) e->pre[c] = calloc(e->pn, 4); e->hHP = hp(160, B, fs);
    e->rnd = 0x1234567; e->popBP = pk(3200, 1.2, 12, fs);
    // ITU-R BS.1770 K weighting for any rate
    { double f0 = 1681.974450955533, G = 3.999843853973347, Q = 0.7071752369554196, K = tan(M_PI * f0 / fs), Vh = pow(10, G / 20), Vb = pow(Vh, 0.4996667741545416), a0 = 1 + K / Q + K * K;
      e->k1 = (BQ){(Vh + Vb * K / Q + K * K) / a0, 2 * (K * K - Vh) / a0, (Vh - Vb * K / Q + K * K) / a0, 2 * (K * K - 1) / a0, (1 - K / Q + K * K) / a0};
      f0 = 38.13547087602444; Q = 0.5003270373238773; K = tan(M_PI * f0 / fs); a0 = 1 + K / Q + K * K; e->k2 = (BQ){1, -2, 1, 2 * (K * K - 1) / a0, (1 - K / Q + K * K) / a0}; }
    e->kFast = 1 - exp(-1 / (3.0 * fs)); e->sWidth = 1;
    for (int i = 0; i < 2; i++) { e->ring[i] = calloc(RING * 2, 4); Limiter *l = &e->lim[i]; l->env = 1; for (int k = 0; k < LA; k++) l->box[k] = 1; l->boxSum = LA; }
    HJParams d = {.width = 1, .hall = 1, .gainA = 1, .gainB = 1, .trimB = 1, .ceiling = 0.89f, .targetLUFS = -18}; hj_set(e, &d);
    return e;
}
void hj_free(HJEngine *e) {
    vDSP_destroy_fftsetup(e->fft); free(e->fir); free(atomic_load(&e->pending)); free(atomic_load(&e->retired));
    for (int i = 0; i < 2; i++) { free(e->rl[i]); free(e->pre[i]); free(e->ring[i]); } for (int i = 0; i < HALL; i++) free(e->hl[i]);
    free(e->pa); free(e->pb); free(e);
}
void hj_set(HJEngine *e, const HJParams *p) { int c = atomic_load(&e->cur), n = 1 - (c & 1); e->slot[n] = *p; atomic_store(&e->cur, (((c >> 1) + 1) & 0x3fffffff) << 1 | n); }
void hj_set_fir(HJEngine *e, const float *a, const float *b) {
    Filter *f = calloc(1, sizeof *f); const float *src[2] = {a, b}; float t[2 * HJ_PART];
    for (int s = 0; s < 2; s++) for (int k = 0; k < PARTS; k++) {
        memset(t, 0, sizeof t); memcpy(t, src[s] + k * HJ_PART, HJ_PART * 4);
        DSPSplitComplex z = {f->re[s][k], f->im[s][k]}; vDSP_ctoz((DSPComplex *)t, 2, &z, 1, HJ_PART); vDSP_fft_zrip(e->fft, &z, 1, 10, FFT_FORWARD);
        float g = 0.5f; vDSP_vsmul(z.realp, 1, &g, z.realp, 1, HJ_PART); vDSP_vsmul(z.imagp, 1, &g, z.imagp, 1, HJ_PART); }
    free(atomic_exchange(&e->pending, f)); free(atomic_exchange(&e->retired, NULL));
}
void hj_probe(HJEngine *e, const float *a, const float *b, int n, int aligned, int mute) {
    if (atomic_load(&e->prb)) return;
    free(e->pa); free(e->pb); e->pa = malloc(n * 4); e->pb = malloc(n * 4); memcpy(e->pa, a, n * 4); memcpy(e->pb, b, n * 4); e->pn_ = n; e->pp_ = 0; e->prMute = mute; atomic_store(&e->prb, aligned ? 2 : 1);
}
int hj_probe_active(HJEngine *e) { return atomic_load(&e->prb) != 0; }
void hj_meters(HJEngine *e, HJMeters *m) {
    m->peakA = atomic_exchange(&e->mPeak[0], 0); m->peakB = atomic_exchange(&e->mPeak[1], 0); m->reductionDB = atomic_exchange(&e->mGR, 0);
    m->lufsIn = atomic_load(&e->mIn); m->lufsOut = atomic_load(&e->mOut); m->autoGainDB = atomic_load(&e->mAuto); m->matchDB = atomic_load(&e->mMatch); m->frames = atomic_load(&e->frames); m->idle = atomic_load(&e->idle);
}
void hj_meters_peek(HJEngine *e, HJMeters *m) {
    m->peakA = atomic_load(&e->mPeak[0]); m->peakB = atomic_load(&e->mPeak[1]); m->reductionDB = atomic_load(&e->mGR);
    m->lufsIn = atomic_load(&e->mIn); m->lufsOut = atomic_load(&e->mOut); m->autoGainDB = atomic_load(&e->mAuto); m->matchDB = atomic_load(&e->mMatch); m->frames = atomic_load(&e->frames); m->idle = atomic_load(&e->idle);
}
void hj_viz(HJEngine *e, int n, float *in, float *a, float *b, float *l, float *r) {
    unsigned w = atomic_load(&e->vw); float *o[5] = {in, a, b, l, r};
    for (int c = 0; c < 5; c++) for (int i = 0; i < n; i++) o[c][i] = e->viz[c][(w - n + i) & (HJ_VIZ - 1)];
}

static inline float rnd(HJEngine *e) { e->rnd ^= e->rnd << 13; e->rnd ^= e->rnd >> 17; e->rnd ^= e->rnd << 5; return (float)(int32_t)e->rnd / 2147483648.f; }
static inline double lncosh(double x) { x = fabs(x); return x + log1p(exp(-2 * x)) - M_LN2; }

static void convBlock(HJEngine *e, Filter *next) {
    e->fdl = (e->fdl + PARTS - 1) % PARTS; const float inv = 1.f / (4 * HJ_PART); // vDSP round trip = 2N
    for (int c = 0; c < 4; c++) {
        Conv *v = &e->cv[c]; memmove(v->hist, v->hist + HJ_PART, HJ_PART * 4); memcpy(v->hist + HJ_PART, e->inq[c], HJ_PART * 4);
        DSPSplitComplex X = {v->re[e->fdl], v->im[e->fdl]}; vDSP_ctoz((DSPComplex *)v->hist, 2, &X, 1, HJ_PART); vDSP_fft_zrip(e->fft, &X, 1, 10, FFT_FORWARD);
        float res[2][2 * HJ_PART];
        for (int pass = 0; pass < (next ? 2 : 1); pass++) {
            Filter *f = pass ? next : e->fir; int s = c >> 1; float ar[HJ_PART] = {0}, ai[HJ_PART] = {0}, dc = 0, ny = 0; DSPSplitComplex acc = {ar, ai};
            for (int k = 0; k < PARTS; k++) { int i = (e->fdl + k) % PARTS; DSPSplitComplex x = {v->re[i], v->im[i]}, h = {f->re[s][k], f->im[s][k]}; dc += x.realp[0] * h.realp[0]; ny += x.imagp[0] * h.imagp[0]; vDSP_zvma(&x, 1, &h, 1, &acc, 1, &acc, 1, HJ_PART); }
            ar[0] = dc; ai[0] = ny; vDSP_fft_zrip(e->fft, &acc, 1, 10, FFT_INVERSE); vDSP_ztoc(&acc, 1, (DSPComplex *)res[pass], 2, HJ_PART);
        }
        float *y = res[0] + HJ_PART;
        if (next) { float *z = res[1] + HJ_PART; for (int i = 0; i < HJ_PART; i++) { float t = (i + 1.f) / HJ_PART; y[i] = y[i] * (1 - t) + z[i] * t; } }
        vDSP_vsmul(y, 1, &inv, v->out, 1, HJ_PART);
    }
}

static inline float limit(Limiter *l, float x[2], float ceiling, float rel) { // stereo-linked, look-ahead, true peak
    float pkv = 0;
    for (int c = 0; c < 2; c++) {
        memmove(l->hist[c], l->hist[c] + 1, 11 * 4); l->hist[c][11] = x[c];
        float a = fabsf(l->hist[c][5]); if (a > pkv) pkv = a;
        for (int p = 0; p < 3; p++) { float s = 0; for (int k = 0; k < 12; k++) s += l->hist[c][k] * tpCoef[p][k]; s = fabsf(s); if (s > pkv) pkv = s; }
    }
    float need = pkv > ceiling ? ceiling / pkv : 1; int t = (int)(l->t & 0x3fffffff); l->t++;
    while (l->count && ((t - l->mini[l->head]) & 0x3fffffff) >= LA) { l->head = (l->head + 1) % LA; l->count--; }
    while (l->count && l->minv[(l->head + l->count - 1) % LA] >= need) l->count--;
    l->minv[(l->head + l->count) % LA] = need; l->mini[(l->head + l->count) % LA] = t; l->count++;
    float m = l->minv[l->head]; float up = l->env + (1 - l->env) * rel; l->env = m < up ? m : up;
    l->boxSum += l->env - l->box[l->bp]; l->box[l->bp] = l->env; if (++l->bp == LA) { l->bp = 0; double s = 0; for (int i = 0; i < LA; i++) s += l->box[i]; l->boxSum = s; }
    float g = (float)(l->boxSum / LA); const int D = LA - 1 + TPD;
    for (int c = 0; c < 2; c++) { float y = l->dl[c][l->dp]; l->dl[c][l->dp] = x[c]; y *= g; x[c] = y > ceiling ? ceiling : y < -ceiling ? -ceiling : y; }
    if (++l->dp == D) l->dp = 0;
    return g;
}

// a low shelf that turns down only while deep notes are louder than the speaker can play cleanly; an exact wire otherwise
static inline void guard(HJEngine *e, float x[2], float limit) {
    const float fs = (float)e->fs; float a = (float)fmax(fabs(run(&e->gLP, &e->zg[0], x[0])), fabs(run(&e->gLP, &e->zg[1], x[1])));
    if (a >= e->gEnv) { e->gEnv = a; e->gHold = (int)(0.025f * fs); } else if (e->gHold) e->gHold--; else e->gEnv *= 1 - 1 / (0.25f * fs);
    float want = limit > 0 && e->gEnv > limit ? fmaxf(-24, 20 * log10f(limit / e->gEnv)) : 0; e->gDB += (want - e->gDB) * (want < e->gDB ? 1 / (0.003f * fs) : 1 / (0.05f * fs)); if (want == 0 && e->gDB > -1e-3f) e->gDB = 0;
    if (e->gTick++ % 16 == 0) { double A = pow(10, e->gDB / 40), g = e->gTan / sqrt(A), q = M_SQRT2; e->gA1 = 1 / (1 + g * (g + q)); e->gA2 = g * e->gA1; e->gA3 = g * e->gA2; e->gM1 = q * (A - 1); e->gM2 = A * A - 1; }
    for (int c = 0; c < 2; c++) { double *s = e->gS[c], v3 = x[c] - s[1], v1 = e->gA1 * s[0] + e->gA2 * v3, v2 = s[1] + e->gA2 * s[0] + e->gA3 * v3; s[0] = 2 * v1 - s[0]; s[1] = 2 * v2 - s[1]; x[c] = (float)(x[c] + e->gM1 * v1 + e->gM2 * v2); }
}

static void params(HJEngine *e) {
    int c = atomic_load(&e->cur); if (c == e->seen) return;
    e->seen = c; e->p = e->slot[c & 1]; HJParams *p = &e->p;
    if (p->delayA != e->dly[0] || p->delayB != e->dly[1]) { if (!e->fade) { e->old[0] = e->dly[0]; e->old[1] = e->dly[1]; e->dly[0] = p->delayA; e->dly[1] = p->delayB; e->fade = 1024; } else e->seen = -1; }
    e->bDiaPk = pk(2600, 0.7, 6 * p->dialogue, e->fs); e->bDiaLo = pk(250, 0.7, -4 * p->dialogue, e->fs);
    if (p->hall != e->hallSet) { e->hallSet = p->hall; for (int i = 0; i < HALL; i++) e->hg[i] = (float)pow(10, -3.0 * e->hn[i] / (e->fs * fmax(0.2, p->hall))); }
}

void hj_process(HJEngine *e, const float *inL, const float *inR, int st, float *oA, int chA, float *oB, int chB, int n) {
    params(e); const HJParams *p = &e->p; const float fs = (float)e->fs, k = 1 - expf(-1 / (0.02f * fs)), rel = 1 - expf(-1 / (0.12f * fs));
    int prb = atomic_load(&e->prb); unsigned vw = atomic_load(&e->vw); float pkA = 0, pkB = 0, gr = 1;
    float in = 0; if (inL) { for (int f = 0; f < n; f++) { float a = fabsf(inL[f * st]), b = fabsf(inR[f * st]); if (a > in) in = a; if (b > in) in = b; } }
    e->quiet = in > 1e-6f || p->rain > 0 || p->vinyl > 0 || prb ? 0 : e->quiet + n;
    if (e->quiet > (long long)(8 * fs)) { // nothing to do: let the CPU sleep
        memset(oA, 0, n * chA * 4); memset(oB, 0, n * chB * 4); for (int i = 0; i < n; i++) { for (int c = 0; c < 5; c++) e->viz[c][vw & (HJ_VIZ - 1)] = 0; vw++; }
        atomic_store(&e->vw, vw); atomic_store(&e->idle, 1); atomic_fetch_add(&e->frames, n); return; }
    atomic_store(&e->idle, 0);
    for (int f = 0; f < n; f++) {
        float dry[2] = {inL ? inL[f * st] : 0, inL ? inR[f * st] : 0}; double x[2] = {dry[0], dry[1]};
        // loudness of the source, automatic level
        double ks = 0; for (int c = 0; c < 2; c++) { double y = run(&e->k2, &e->zk[c][1], run(&e->k1, &e->zk[c][0], dry[c])); ks += y * y; }
        e->eIn += (ks - e->eIn) * e->kFast;
        double g = pow(10, e->autoDB / 20); x[0] *= g; x[1] *= g;
        // mid/side: dialogue + width
        smooth(&e->sDia, p->dialogue, k); smooth(&e->sWidth, p->width, k);
        double M = 0.5 * (x[0] + x[1]), S = 0.5 * (x[0] - x[1]);
        M = run(&e->bDiaLo, e->zDiaLo, run(&e->bDiaPk, e->zDiaPk, M)); S = S * (1 - 0.4 * e->sDia) + (e->sWidth - 1) * run(&e->bSideHP, e->zSideHP, S);
        // psychoacoustic bass: harmonics of the bottom octave let small drivers imply notes they cannot play
        smooth(&e->mixV, p->bass, k); double lo = run(&e->vLP, &e->zv[1], run(&e->vLP, &e->zv[0], M)); float al = fabsf((float)lo); e->vEnv = al > e->vEnv ? al : e->vEnv * (1 - 12 / fs);
        if (e->mixV > 1e-4f) { double u = lo / (e->vEnv + 1e-5), h = e->vEnv * (0.9 * u * fabs(u) + 0.8 * (2 * u * u - 0.7) + 0.6 * u * u * u); h = run(&e->vLP2, &e->zv[3], run(&e->vHP, &e->zv[2], h)); M += 0.9 * e->mixV * h; }
        x[0] = M + S; x[1] = M - S;
        // tube warmth, anti-aliased with an antiderivative. Only the overtones are added, and only from 300 Hz up: a bass note driven through the curve would make every voice above it rattle
        smooth(&e->mixW, p->warmth, k);
        if (e->mixW > 1e-4f) for (int c = 0; c < 2; c++) { double h = run(&e->bWarm, &e->zWarm[c], x[c]), d = 1 + 1.6 * e->mixW, b = 0.18 * e->mixW, u = d * h + b, v = e->wPrev[c]; e->wPrev[c] = (float)u;
            double y = fabs(u - v) > 1e-4 ? (lncosh(u) - lncosh(v)) / (u - v) : tanh(0.5 * (u + v)), clean = 0.5 * (h + e->wIn[c]); e->wIn[c] = (float)h; x[c] += (run(&e->bDC, &e->zDC[c], y / d) - clean) * fmin(1, 4 * e->mixW); }
        // night: three-band compression with phase-compensated crossovers
        smooth(&e->mixN, p->night, k);
        if (e->mixN > 1e-4f) { double b[3][2];
            for (int c = 0; c < 2; c++) { BZ *z = e->zx[c]; double l = run(&e->xl1, z + 1, run(&e->xl1, z, x[c])), r = run(&e->xh1, z + 3, run(&e->xh1, z + 2, x[c])); // the 4th-order pairs sum to an all-pass
                b[0][c] = run(&e->xl2, z + 5, run(&e->xl2, z + 4, l)) + run(&e->xh2, z + 7, run(&e->xh2, z + 6, l)); b[1][c] = run(&e->xl2, z + 9, run(&e->xl2, z + 8, r)); b[2][c] = run(&e->xh2, z + 11, run(&e->xh2, z + 10, r)); }
            static const float th[3] = {-34, -34, -40}, mk[3] = {5, 9, 9}; double s[2] = {0, 0};
            for (int q = 0; q < 3; q++) { float a = (float)fmax(fabs(b[q][0]), fabs(b[q][1])); e->envN[q] += (a - e->envN[q]) * (a > e->envN[q] ? 1 - expf(-1 / (0.004f * fs)) : 1 - expf(-1 / (0.18f * fs)));
                float over = 20 * log10f(e->envN[q] + 1e-6f) - th[q], dB = (over > 0 ? -over * 0.7f : 0) + mk[q]; double gg = pow(10, dB * e->mixN / 20); s[0] += b[q][0] * gg; s[1] += b[q][1] * gg; }
            float m = fminf(1, 8 * e->mixN); x[0] += (s[0] - x[0]) * m; x[1] += (s[1] - x[1]) * m; }
        // record surface
        smooth(&e->sVinyl, p->vinyl, k);
        if (e->sVinyl > 1e-4f) for (int c = 0; c < 2; c++) { float r = rnd(e), pop = rnd(e) > 1 - 9.f / fs ? r * r * r * 0.5f : 0; x[c] += e->sVinyl * (run(&e->popBP, &e->zpop[c], pop) * 0.35 + 0.0016 * r); }
        // hall: eight-line feedback network
        smooth(&e->sSpace, p->space, k); float wet[2] = {0, 0};
        if (e->sSpace > 1e-4f) {
            float pi[2]; for (int c = 0; c < 2; c++) { pi[c] = e->pre[c][e->pp]; e->pre[c][e->pp] = (float)run(&e->hHP, &e->zh[c], x[c]); } if (++e->pp == e->pn) e->pp = 0;
            float v[HALL]; for (int i = 0; i < HALL; i++) { float y = e->hl[i][e->hp_[i]] * e->hg[i]; e->hz[i] += (y - e->hz[i]) * 0.55f; v[i] = e->hz[i]; }
            wet[0] = v[0] - v[2] + v[4] - v[6]; wet[1] = v[1] - v[3] + v[5] - v[7];
            for (int s = 1; s < HALL; s <<= 1) for (int i = 0; i < HALL; i += 2 * s) for (int j = i; j < i + s; j++) { float a = v[j], b = v[j + s]; v[j] = a + b; v[j + s] = a - b; }
            for (int i = 0; i < HALL; i++) { e->hl[i][e->hp_[i]] = v[i] * 0.35355339f + pi[i & 1] * 0.5f; if (++e->hp_[i] == e->hn[i]) e->hp_[i] = 0; }
        }
        float A[2], B2[2]; for (int c = 0; c < 2; c++) { A[c] = (float)x[c] + 0.22f * e->sSpace * wet[c]; B2[c] = (float)x[c] * (1 - 0.45f * e->sSpace) + 0.8f * e->sSpace * wet[c]; }
        // rain outside the window: only the speaker behind the screen
        smooth(&e->sRain, p->rain, k);
        if (e->sRain > 1e-4f) { e->rainMod += (rnd(e) - e->rainMod) * 0.00004f; float base = 0.05f * (1 + 3 * e->rainMod);
            for (int c = 0; c < 2; c++) { e->rainLP[c] += (rnd(e) - e->rainLP[c]) * 0.33f; B2[c] += e->sRain * base * e->rainLP[c]; }
            if (rnd(e) > 1 - 90.f / fs) for (int i = 0; i < 24; i++) if (e->drop[i].a < 1e-4f) { float r = 0.5f + 0.5f * rnd(e); e->drop[i].a = 0.012f + 0.05f * r * r * r; e->drop[i].d = 1 - 1 / ((0.002f + 0.006f * r) * fs); e->drop[i].ph = 0; e->drop[i].w = 6.2831853f * (900 + 3800 * (0.5f + 0.5f * rnd(e))) / fs; e->drop[i].pan = 0.5f + 0.5f * rnd(e); break; }
            for (int i = 0; i < 24; i++) if (e->drop[i].a >= 1e-4f) { float s = e->drop[i].a * sinf(e->drop[i].ph) * e->sRain; e->drop[i].ph += e->drop[i].w; e->drop[i].a *= e->drop[i].d; B2[0] += s * (1 - e->drop[i].pan); B2[1] += s * e->drop[i].pan; } }
        // crosstalk cancellation for the built-in pair (recursive, 250 Hz – 5.5 kHz)
        smooth(&e->sStage, p->stage, k);
        if (e->sStage > 1e-4f) { float bnd[2], y[2]; for (int c = 0; c < 2; c++) bnd[c] = (float)run(&e->rLP, &e->zr[c][1], run(&e->rHP, &e->zr[c][0], A[c]));
            float g2 = 0.72f * e->sStage; int rdp = (e->rp - e->rd) & 63; for (int c = 0; c < 2; c++) y[c] = bnd[c] - g2 * e->rl[1 - c][rdp]; e->rl[0][e->rp] = y[0]; e->rl[1][e->rp] = y[1]; e->rp = (e->rp + 1) & 63; for (int c = 0; c < 2; c++) A[c] += y[c] - bnd[c]; }
        // correction filters
        int q = e->fill; float o[4], dl[2]; for (int c = 0; c < 2; c++) { o[c] = e->cv[c].out[q]; o[2 + c] = e->cv[2 + c].out[q]; dl[c] = e->dryq[c][q]; e->dryq[c][q] = dry[c]; e->inq[c][q] = A[c]; e->inq[2 + c][q] = B2[c]; }
        if (++e->fill == HJ_PART) { e->fill = 0; Filter *nx = NULL; if (!atomic_load(&e->retired)) nx = atomic_exchange(&e->pending, NULL); convBlock(e, nx); if (nx) { atomic_store(&e->retired, e->fir); e->fir = nx; } }
        // loudness after processing → level-matched A/B
        ks = 0; for (int c = 0; c < 4; c++) { double y = run(&e->k2, &e->zk[2 + c][1], run(&e->k1, &e->zk[2 + c][0], o[c])); ks += 0.5 * y * y; } e->eOut += (ks - e->eOut) * e->kFast;
        smooth(&e->sBy, p->bypass ? 1 : 0, k); smooth(&e->gA, p->gainA, k); smooth(&e->gB, p->gainB, k); smooth(&e->tB, p->trimB, k);
        if (e->sBy > 1e-4f) for (int c = 0; c < 2; c++) { float d = dl[c] * e->sMatch; o[c] += (d - o[c]) * e->sBy; o[2 + c] += (d - o[2 + c]) * e->sBy; }
        float a[2] = {o[0] * e->gA, o[1] * e->gA}, b[2] = {o[2] * e->gB, o[3] * e->gB}; smooth(&e->bassB, p->bassB, k); guard(e, b, e->bassB);
        float g1 = limit(&e->lim[0], a, p->ceiling, rel), g2 = limit(&e->lim[1], b, p->ceiling, rel); if (g1 < gr) gr = g1; if (g2 < gr) gr = g2; b[0] *= e->tB; b[1] *= e->tB;
        // probe + alignment
        float qa = 0, qb = 0; if (prb) { if (e->pp_ < e->pn_) { qa = e->pa[e->pp_]; qb = e->pb[e->pp_]; e->pp_++; } else { prb = 0; atomic_store(&e->prb, 0); } if (e->prMute) a[0] = a[1] = b[0] = b[1] = 0; }
        for (int c = 0; c < 2; c++) { unsigned w = e->w & (RING - 1); e->ring[0][w * 2 + c] = a[c] + (prb == 2 ? qa : 0); e->ring[1][w * 2 + c] = b[c] + (prb == 2 ? qb : 0);
            for (int s = 0; s < 2; s++) { float y = e->ring[s][((e->w - e->dly[s]) & (RING - 1)) * 2 + c]; if (e->fade) { float t = e->fade / 1024.f; y = y * (1 - t) + t * e->ring[s][((e->w - e->old[s]) & (RING - 1)) * 2 + c]; } if (s) b[c] = y; else a[c] = y; }
            if (prb == 1) { a[c] += qa; b[c] += qb; } }
        e->w++; if (e->fade) e->fade--;
        for (int c = 0; c < chA; c++) oA[f * chA + c] = c < 2 ? a[c] : 0; for (int c = 0; c < chB; c++) oB[f * chB + c] = c < 2 ? b[c] : 0;
        float pa = fmaxf(fabsf(a[0]), fabsf(a[1])), pb = fmaxf(fabsf(b[0]), fabsf(b[1])); if (pa > pkA) pkA = pa; if (pb > pkB) pkB = pb;
        unsigned vi = vw++ & (HJ_VIZ - 1); e->viz[0][vi] = 0.5f * (dry[0] + dry[1]); e->viz[1][vi] = 0.5f * (o[0] + o[1]); e->viz[2][vi] = 0.5f * (o[2] + o[3]); e->viz[3][vi] = dry[0]; e->viz[4][vi] = dry[1];
    }
    float li = (float)(-0.691 + 10 * log10(e->eIn + 1e-12)), lo = (float)(-0.691 + 10 * log10(e->eOut + 1e-12)), dt = n / fs;
    if (p->autoLevel) { if (li > -50) { float want = p->targetLUFS - li; want = want > 9 ? 9 : want < -12 ? -12 : want; e->autoDB += (want - e->autoDB) * (1 - expf(-dt / 4)); } } else e->autoDB += (0 - e->autoDB) * (1 - expf(-dt / 0.3f));
    if (li > -55 && lo > -70) { float m = lo - li; m = m > 18 ? 18 : m < -18 ? -18 : m; float md = 20 * log10f(e->sMatch + 1e-6f); if (md < -60) md = m; md += (m - md) * (1 - expf(-dt / 0.8f)); e->sMatch = powf(10, md / 20); atomic_store(&e->mMatch, md); } else if (e->sMatch == 0) e->sMatch = 1;
    atomic_store(&e->mIn, li); atomic_store(&e->mOut, lo); atomic_store(&e->mAuto, e->autoDB);
    if (pkA > atomic_load(&e->mPeak[0])) atomic_store(&e->mPeak[0], pkA); if (pkB > atomic_load(&e->mPeak[1])) atomic_store(&e->mPeak[1], pkB);
    float gd = -20 * log10f(gr); if (gd > atomic_load(&e->mGR)) atomic_store(&e->mGR, gd);
    atomic_store(&e->vw, vw); atomic_fetch_add(&e->frames, n);
}
OSStatus hj_ioproc(AudioObjectID d, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *u) {
    HJEngine *e = u; if (out->mNumberBuffers < 2) return 0;       // aggregate order: external speaker, built-in; the tap is the last input
    fenv_t env; fegetenv(&env); fesetenv(FE_DFL_DISABLE_DENORMS_ENV);
    AudioBuffer *b = &out->mBuffers[0], *a = &out->mBuffers[out->mNumberBuffers - 1]; int ca = a->mNumberChannels, cb = b->mNumberChannels, n = a->mDataByteSize / 4 / ca, nb = b->mDataByteSize / 4 / cb; if (nb < n) n = nb;
    const float *L = NULL, *R = NULL; int st = 0;
    if (in && in->mNumberBuffers) { const AudioBuffer *i = &in->mBuffers[in->mNumberBuffers - 1]; st = i->mNumberChannels; if (st && i->mData && (int)(i->mDataByteSize / 4 / st) >= n) { L = i->mData; R = L + (st > 1); } }
    hj_process(e, L, R, st, a->mData, ca, b->mData, cb, n); fesetenv(&env); return 0;
}
HJRec *hjrec_new(int cap) { HJRec *r = calloc(1, sizeof *r); r->buf = calloc(cap, 4); r->cap = cap; return r; }
void hjrec_free(HJRec *r) { free(r->buf); free(r); }
int hjrec_pos(HJRec *r) { return atomic_load(&r->pos); }
OSStatus hjrec_ioproc(AudioObjectID d, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it, AudioBufferList *out, const AudioTimeStamp *ot, void *u) {
    HJRec *r = u; if (!in || !in->mNumberBuffers || !in->mBuffers[0].mData) return 0; const AudioBuffer *b = &in->mBuffers[0]; int c = b->mNumberChannels, n = b->mDataByteSize / 4 / c; const float *p = b->mData; int k = atomic_load(&r->pos);
    for (int f = 0; f < n && k < r->cap; f++) r->buf[k++] = p[f * c]; atomic_store(&r->pos, k); return 0;
}
