// Hapju real-time engine. Speaker A = built-in, speaker B = external. All processing is stereo per speaker.
#pragma once
#include <CoreAudio/CoreAudio.h>
#ifdef __cplusplus
extern "C" {
#endif
#define HJ_PART 512          // convolution partition (= added latency, identical for both speakers)
#define HJ_FIR 8192          // correction filter length
#define HJ_VIZ 16384         // visualiser ring, frames
typedef struct {
    float width;             // side gain above 200 Hz, 1 = untouched
    float stage;             // 0…1 crosstalk cancellation on the built-in pair
    float space;             // 0…1 hall ambience, mostly from the rear speaker
    float hall;              // reverb time, seconds
    float dialogue, night, warmth, bass, vinyl, rain;   // 0…1
    int   autoLevel; float targetLUFS;
    int   bypass;            // level-matched original
    int   delayA, delayB;    // samples
    float gainA, gainB;      // linear, already includes headroom
    float ceiling;           // linear true-peak ceiling
    float trimB;             // linear, after the limiter: fine volume between the external speaker's own steps
    float bassB;             // linear: deep notes on the external speaker are held under this, so its small driver does not break up. 0 = off
} HJParams;
typedef struct { float peakA, peakB, reductionDB, lufsIn, lufsOut, autoGainDB, matchDB; long long frames; int idle; } HJMeters;
typedef struct HJEngine HJEngine;
HJEngine * _Nonnull hj_new(double fs);
void hj_free(HJEngine * _Nonnull);
void hj_set(HJEngine * _Nonnull, const HJParams * _Nonnull);
/// impulse responses, HJ_FIR taps each. Swapped in with a crossfade; never blocks the audio thread.
void hj_set_fir(HJEngine * _Nonnull, const float * _Nonnull a, const float * _Nonnull b);
/// mixes a measurement signal into each speaker once. `aligned` != 0 sends A through its delay line (end-to-end check).
void hj_probe(HJEngine * _Nonnull, const float * _Nonnull a, const float * _Nonnull b, int n, int aligned, int mute);
int  hj_probe_active(HJEngine * _Nonnull);
void hj_meters(HJEngine * _Nonnull, HJMeters * _Nonnull);
/// same, without resetting the peak holds
void hj_meters_peek(HJEngine * _Nonnull, HJMeters * _Nonnull);
/// newest `n` frames: in = mono input, a/b = mono of each speaker, l/r = input channels
void hj_viz(HJEngine * _Nonnull, int n, float * _Nonnull in, float * _Nonnull a, float * _Nonnull b, float * _Nonnull l, float * _Nonnull r);
int  hj_latency(void);
void hj_process(HJEngine * _Nonnull, const float * _Nullable inL, const float * _Nullable inR, int inStride, float * _Nonnull outA, int chA, float * _Nonnull outB, int chB, int n);
OSStatus hj_ioproc(AudioObjectID, const AudioTimeStamp * _Nonnull, const AudioBufferList * _Nonnull, const AudioTimeStamp * _Nonnull, AudioBufferList * _Nonnull, const AudioTimeStamp * _Nonnull, void * _Nullable);

typedef struct { float * _Nonnull buf; int cap; _Atomic int pos; } HJRec;
HJRec * _Nonnull hjrec_new(int cap); void hjrec_free(HJRec * _Nonnull); int hjrec_pos(HJRec * _Nonnull);
OSStatus hjrec_ioproc(AudioObjectID, const AudioTimeStamp * _Nonnull, const AudioBufferList * _Nonnull, const AudioTimeStamp * _Nonnull, AudioBufferList * _Nonnull, const AudioTimeStamp * _Nonnull, void * _Nullable);
#ifdef __cplusplus
}
#endif
