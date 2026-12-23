// Hapju virtual output device (AudioServerPlugIn).
//
// It carries no audio itself: apps play into it, Hapju.app picks the sound up with a Core Audio
// process tap. The device exists so that "both speakers" is one entry in the Sound menu, with a
// real volume control (volume keys work) and an honest latency (video players keep lip sync).
//
// The app shows/hides the device through one custom property on the plug-in object, 'hpjc':
//   { "visible": Bool, "name": String, "latencyMs": Number }
// Hidden is the default, so nothing shows up in the Sound menu until a speaker is connected.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

enum { kPlugIn = kAudioObjectPlugInObject, kDevice = 2, kStream = 3, kVolume = 4, kMute = 5 };
#define kCustomConfig 'hpjc'
#define kDeviceUID "Hapju_Output_UID"
#define kMaker "Hapju"
#define kPeriod 16384u
#define kMinDB (-64.0f)

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static AudioServerPlugInHostRef gHost;
static _Atomic UInt32 gRef = 0;
static bool gVisible = false;
static CFStringRef gName;               // owned; never NULL after Initialize
static Float64 gRate = 48000, gLatencyMs = 110;
static Float32 gVol = 0.4f;
static bool gMuted = false;
static UInt32 gIO = 0;
static UInt64 gAnchor = 0, gPeriods = 0;
static Float64 gTicksPerFrame = 0;
static const Float64 kRates[] = {44100, 48000, 88200, 96000};
#define kNRates 4

static Float32 toDB(Float32 s) { return s <= 0 ? kMinDB : kMinDB * (1 - s); }
static Float32 toScalar(Float32 d) { Float32 s = 1 - d / kMinDB; return s < 0 ? 0 : s > 1 ? 1 : s; }
static void updateTicks(void) { mach_timebase_info_data_t t; mach_timebase_info(&t); gTicksPerFrame = 1e9 * t.denom / t.numer / gRate; }

static HRESULT QueryInterface(void *, REFIID, LPVOID *);
static ULONG AddRef(void *d) { return atomic_fetch_add(&gRef, 1) + 1; }
static ULONG Release(void *d) { UInt32 v = atomic_load(&gRef); return v ? atomic_fetch_sub(&gRef, 1) - 1 : 0; }

static AudioStreamBasicDescription fmt(Float64 r) {
    return (AudioStreamBasicDescription){r, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
}
static bool okRate(Float64 r) { for (int i = 0; i < kNRates; i++) if (kRates[i] == r) return true; return false; }

static OSStatus Initialize(AudioServerPlugInDriverRef d, AudioServerPlugInHostRef h) {
    gHost = h; if (!gName) gName = CFSTR("Hapju"); updateTicks(); return 0;
}
static OSStatus CreateDevice(AudioServerPlugInDriverRef d, CFDictionaryRef x, const AudioServerPlugInClientInfo *c, AudioObjectID *o) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus DestroyDevice(AudioServerPlugInDriverRef d, AudioObjectID o) { return kAudioHardwareUnsupportedOperationError; }
static OSStatus AddClient(AudioServerPlugInDriverRef d, AudioObjectID o, const AudioServerPlugInClientInfo *c) { return o == kDevice ? 0 : kAudioHardwareBadObjectError; }
static OSStatus RemoveClient(AudioServerPlugInDriverRef d, AudioObjectID o, const AudioServerPlugInClientInfo *c) { return o == kDevice ? 0 : kAudioHardwareBadObjectError; }
static OSStatus PerformChange(AudioServerPlugInDriverRef d, AudioObjectID o, UInt64 action, void *i) {
    if (o != kDevice || !okRate((Float64)action)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock); gRate = (Float64)action; updateTicks(); pthread_mutex_unlock(&gLock); return 0;
}
static OSStatus AbortChange(AudioServerPlugInDriverRef d, AudioObjectID o, UInt64 a, void *i) { return 0; }

// MARK: properties
// One function answers has/size/get. `out == NULL` means "size only". Returns kAudioHardwareUnknownPropertyError if absent.
#define PUT(type, value) do { *need = sizeof(type); if (out) { if (cap < sizeof(type)) return kAudioHardwareBadPropertySizeError; type v_ = (value); memcpy(out, &v_, sizeof(type)); } return 0; } while (0)
#define PUTLIST(type, arr, n) do { UInt32 k_ = (n) * sizeof(type); if (out) { if (cap < k_) k_ = cap / sizeof(type) * sizeof(type); if (k_) memcpy(out, arr, k_); } *need = k_; return 0; } while (0)

static OSStatus query(AudioObjectID o, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 cap, UInt32 *need, void *out) {
    const AudioObjectPropertySelector s = a->mSelector;
    const bool output = a->mScope == kAudioObjectPropertyScopeOutput || a->mScope == kAudioObjectPropertyScopeGlobal;
    if (o == kPlugIn) switch (s) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioPlugInClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kAudioObjectUnknown);
        case kAudioObjectPropertyManufacturer: PUT(CFStringRef, CFSTR(kMaker));
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList: { AudioObjectID l[] = {kDevice}; PUTLIST(AudioObjectID, l, gVisible ? 1 : 0); }
        case kAudioPlugInPropertyTranslateUIDToDevice:
            if (out && (qs != sizeof(CFStringRef) || !q)) return kAudioHardwareBadPropertySizeError;
            PUT(AudioObjectID, out && gVisible && CFEqual(*(CFStringRef *)q, CFSTR(kDeviceUID)) ? kDevice : kAudioObjectUnknown);
        case kAudioPlugInPropertyResourceBundle: PUT(CFStringRef, CFSTR(""));
        case kAudioObjectPropertyCustomPropertyInfoList: {
            AudioServerPlugInCustomPropertyInfo l[] = {{kCustomConfig, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList, kAudioServerPlugInCustomPropertyDataTypeNone}};
            PUTLIST(AudioServerPlugInCustomPropertyInfo, l, 1); }
        case kCustomConfig: {
            *need = sizeof(CFPropertyListRef); if (!out) return 0; if (cap < *need) return kAudioHardwareBadPropertySizeError;
            pthread_mutex_lock(&gLock);
            CFNumberRef lat = CFNumberCreate(NULL, kCFNumberFloat64Type, &gLatencyMs);
            const void *k[] = {CFSTR("visible"), CFSTR("name"), CFSTR("latencyMs")}, *v[] = {gVisible ? kCFBooleanTrue : kCFBooleanFalse, gName, lat};
            *(CFPropertyListRef *)out = CFDictionaryCreate(NULL, k, v, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            pthread_mutex_unlock(&gLock); CFRelease(lat); return 0; }
    }
    if (o == kDevice) switch (s) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioDeviceClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kPlugIn);
        case kAudioObjectPropertyName: *need = sizeof(CFStringRef); if (out) { if (cap < *need) return kAudioHardwareBadPropertySizeError; pthread_mutex_lock(&gLock); *(CFStringRef *)out = CFRetain(gName); pthread_mutex_unlock(&gLock); } return 0;
        case kAudioObjectPropertyManufacturer: PUT(CFStringRef, CFSTR(kMaker));
        case kAudioObjectPropertyOwnedObjects: { AudioObjectID l[] = {kStream, kVolume, kMute}; PUTLIST(AudioObjectID, l, output ? 3 : 0); }
        case kAudioDevicePropertyDeviceUID: PUT(CFStringRef, CFSTR(kDeviceUID));
        case kAudioDevicePropertyModelUID: PUT(CFStringRef, CFSTR("Hapju_Model"));
        case kAudioDevicePropertyTransportType: PUT(UInt32, kAudioDeviceTransportTypeVirtual);
        case kAudioDevicePropertyRelatedDevices: { AudioObjectID l[] = {kDevice}; PUTLIST(AudioObjectID, l, 1); }
        case kAudioDevicePropertyClockDomain: PUT(UInt32, 0);
        case kAudioDevicePropertyDeviceIsAlive: PUT(UInt32, 1);
        case kAudioDevicePropertyDeviceIsRunning: PUT(UInt32, gIO > 0);
        case kAudioDevicePropertyIsHidden: PUT(UInt32, 0);
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: PUT(UInt32, output);
        case kAudioDevicePropertyLatency: PUT(UInt32, output ? (UInt32)(gLatencyMs / 1000 * gRate) : 0);
        case kAudioDevicePropertySafetyOffset: PUT(UInt32, 0);
        case kAudioDevicePropertyStreams: { AudioObjectID l[] = {kStream}; PUTLIST(AudioObjectID, l, output ? 1 : 0); }
        case kAudioObjectPropertyControlList: { AudioObjectID l[] = {kVolume, kMute}; PUTLIST(AudioObjectID, l, 2); }
        case kAudioDevicePropertyNominalSampleRate: PUT(Float64, gRate);
        case kAudioDevicePropertyAvailableNominalSampleRates: { AudioValueRange l[kNRates]; for (int i = 0; i < kNRates; i++) l[i] = (AudioValueRange){kRates[i], kRates[i]}; PUTLIST(AudioValueRange, l, kNRates); }
        case kAudioDevicePropertyPreferredChannelsForStereo: { UInt32 l[] = {1, 2}; PUTLIST(UInt32, l, 2); }
        case kAudioDevicePropertyPreferredChannelLayout: {
            char b[offsetof(AudioChannelLayout, mChannelDescriptions) + 2 * sizeof(AudioChannelDescription)]; memset(b, 0, sizeof b);
            AudioChannelLayout *l = (AudioChannelLayout *)b; l->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions; l->mNumberChannelDescriptions = 2;
            l->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Left; l->mChannelDescriptions[1].mChannelLabel = kAudioChannelLabel_Right;
            *need = sizeof b; if (out) { if (cap < sizeof b) return kAudioHardwareBadPropertySizeError; memcpy(out, b, sizeof b); } return 0; }
        case kAudioDevicePropertyZeroTimeStampPeriod: PUT(UInt32, kPeriod);
    }
    if (o == kStream) switch (s) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioStreamClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kDevice);
        case kAudioObjectPropertyOwnedObjects: *need = 0; return 0;
        case kAudioStreamPropertyIsActive: PUT(UInt32, 1);
        case kAudioStreamPropertyDirection: PUT(UInt32, 0);
        case kAudioStreamPropertyTerminalType: PUT(UInt32, kAudioStreamTerminalTypeSpeaker);
        case kAudioStreamPropertyStartingChannel: PUT(UInt32, 1);
        case kAudioStreamPropertyLatency: PUT(UInt32, 0);
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: PUT(AudioStreamBasicDescription, fmt(gRate));
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: { AudioStreamRangedDescription l[kNRates]; for (int i = 0; i < kNRates; i++) l[i] = (AudioStreamRangedDescription){fmt(kRates[i]), {kRates[i], kRates[i]}}; PUTLIST(AudioStreamRangedDescription, l, kNRates); }
    }
    if (o == kVolume) switch (s) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioLevelControlClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioVolumeControlClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kDevice);
        case kAudioObjectPropertyOwnedObjects: *need = 0; return 0;
        case kAudioControlPropertyScope: PUT(AudioObjectPropertyScope, kAudioObjectPropertyScopeOutput);
        case kAudioControlPropertyElement: PUT(AudioObjectPropertyElement, kAudioObjectPropertyElementMain);
        case kAudioLevelControlPropertyScalarValue: PUT(Float32, gVol);
        case kAudioLevelControlPropertyDecibelValue: PUT(Float32, toDB(gVol));
        case kAudioLevelControlPropertyDecibelRange: PUT(AudioValueRange, ((AudioValueRange){kMinDB, 0}));
        case kAudioLevelControlPropertyConvertScalarToDecibels: PUT(Float32, toDB(out ? *(Float32 *)out : 0));
        case kAudioLevelControlPropertyConvertDecibelsToScalar: PUT(Float32, toScalar(out ? *(Float32 *)out : 0));
    }
    if (o == kMute) switch (s) {
        case kAudioObjectPropertyBaseClass: PUT(AudioClassID, kAudioBooleanControlClassID);
        case kAudioObjectPropertyClass: PUT(AudioClassID, kAudioMuteControlClassID);
        case kAudioObjectPropertyOwner: PUT(AudioObjectID, kDevice);
        case kAudioObjectPropertyOwnedObjects: *need = 0; return 0;
        case kAudioControlPropertyScope: PUT(AudioObjectPropertyScope, kAudioObjectPropertyScopeOutput);
        case kAudioControlPropertyElement: PUT(AudioObjectPropertyElement, kAudioObjectPropertyElementMain);
        case kAudioBooleanControlPropertyValue: PUT(UInt32, gMuted);
    }
    return o >= kPlugIn && o <= kMute ? kAudioHardwareUnknownPropertyError : kAudioHardwareBadObjectError;
}
static Boolean HasProperty(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a) { UInt32 n = 0; return query(o, a, 0, NULL, 0, &n, NULL) == 0; }
static OSStatus IsSettable(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a, Boolean *r) {
    UInt32 n = 0; OSStatus e = query(o, a, 0, NULL, 0, &n, NULL); if (e) return e;
    AudioObjectPropertySelector s = a->mSelector;
    *r = (o == kPlugIn && s == kCustomConfig) || (o == kDevice && s == kAudioDevicePropertyNominalSampleRate) ||
         (o == kStream && (s == kAudioStreamPropertyVirtualFormat || s == kAudioStreamPropertyPhysicalFormat || s == kAudioStreamPropertyIsActive)) ||
         (o == kVolume && (s == kAudioLevelControlPropertyScalarValue || s == kAudioLevelControlPropertyDecibelValue)) || (o == kMute && s == kAudioBooleanControlPropertyValue);
    return 0;
}
static OSStatus GetSize(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 *n) { return query(o, a, qs, q, 0, n, NULL); }
static OSStatus GetData(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 cap, UInt32 *n, void *out) { return query(o, a, qs, q, cap, n, out); }

static OSStatus setRate(Float64 r) {
    if (!okRate(r)) return kAudioDeviceUnsupportedFormatError;
    if (r != gRate) gHost->RequestDeviceConfigurationChange(gHost, kDevice, (UInt64)r, NULL);
    return 0;
}
static void changed(AudioObjectID o, UInt32 n, const AudioObjectPropertySelector *s) {
    AudioObjectPropertyAddress a[4]; for (UInt32 i = 0; i < n; i++) a[i] = (AudioObjectPropertyAddress){s[i], kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    gHost->PropertiesChanged(gHost, o, n, a);
}
static OSStatus SetData(AudioServerPlugInDriverRef d, AudioObjectID o, pid_t p, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 n, const void *in) {
    AudioObjectPropertySelector s = a->mSelector;
    if (o == kPlugIn && s == kCustomConfig) {
        if (n != sizeof(CFPropertyListRef)) return kAudioHardwareBadPropertySizeError;
        CFDictionaryRef c = *(CFDictionaryRef *)in; if (!c || CFGetTypeID(c) != CFDictionaryGetTypeID()) return kAudioHardwareIllegalOperationError;
        bool vis = false, name = false, lat = false; CFTypeRef v;
        pthread_mutex_lock(&gLock);
        if ((v = CFDictionaryGetValue(c, CFSTR("name"))) && CFGetTypeID(v) == CFStringGetTypeID() && CFStringGetLength(v) > 0 && CFStringGetLength(v) < 128 && !CFEqual(v, gName)) { CFStringRef old = gName; gName = CFStringCreateCopy(NULL, v); CFRelease(old); name = true; }
        Float64 l; if ((v = CFDictionaryGetValue(c, CFSTR("latencyMs"))) && CFGetTypeID(v) == CFNumberGetTypeID() && CFNumberGetValue(v, kCFNumberFloat64Type, &l) && l >= 0 && l <= 1000 && l != gLatencyMs) { gLatencyMs = l; lat = true; }
        if ((v = CFDictionaryGetValue(c, CFSTR("visible"))) && CFGetTypeID(v) == CFBooleanGetTypeID() && CFBooleanGetValue(v) != gVisible) { gVisible = !gVisible; vis = true; }
        bool on = gVisible; pthread_mutex_unlock(&gLock);
        if (on && !vis && name) changed(kDevice, 1, (AudioObjectPropertySelector[]){kAudioObjectPropertyName});
        if (on && !vis && lat) changed(kDevice, 1, (AudioObjectPropertySelector[]){kAudioDevicePropertyLatency});
        if (vis) changed(kPlugIn, 2, (AudioObjectPropertySelector[]){kAudioPlugInPropertyDeviceList, kAudioObjectPropertyOwnedObjects});
        return 0;
    }
    if (o == kDevice && s == kAudioDevicePropertyNominalSampleRate) return n == sizeof(Float64) ? setRate(*(Float64 *)in) : kAudioHardwareBadPropertySizeError;
    if (o == kStream && (s == kAudioStreamPropertyVirtualFormat || s == kAudioStreamPropertyPhysicalFormat)) {
        if (n != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        const AudioStreamBasicDescription *f = in, g = fmt(f->mSampleRate);
        if (f->mFormatID != g.mFormatID || f->mChannelsPerFrame != 2 || f->mBitsPerChannel != 32 || !(f->mFormatFlags & kAudioFormatFlagIsFloat)) return kAudioDeviceUnsupportedFormatError;
        return setRate(f->mSampleRate); }
    if (o == kStream && s == kAudioStreamPropertyIsActive) return 0;
    if (o == kVolume && (s == kAudioLevelControlPropertyScalarValue || s == kAudioLevelControlPropertyDecibelValue)) {
        if (n != sizeof(Float32)) return kAudioHardwareBadPropertySizeError;
        Float32 v = *(Float32 *)in; if (s == kAudioLevelControlPropertyDecibelValue) v = toScalar(v); if (!(v >= 0)) v = 0; if (v > 1) v = 1;
        if (v != gVol) { gVol = v; changed(kVolume, 2, (AudioObjectPropertySelector[]){kAudioLevelControlPropertyScalarValue, kAudioLevelControlPropertyDecibelValue}); }
        return 0; }
    if (o == kMute && s == kAudioBooleanControlPropertyValue) {
        if (n != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
        bool m = *(UInt32 *)in != 0; if (m != gMuted) { gMuted = m; changed(kMute, 1, (AudioObjectPropertySelector[]){kAudioBooleanControlPropertyValue}); }
        return 0; }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: IO — a silent sink on the host clock
static OSStatus StartIO(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 c) {
    if (o != kDevice) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock); if (gIO++ == 0) { gAnchor = mach_absolute_time(); gPeriods = 0; } pthread_mutex_unlock(&gLock); return 0;
}
static OSStatus StopIO(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 c) {
    if (o != kDevice) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock); if (gIO) gIO--; pthread_mutex_unlock(&gLock); return 0;
}
static OSStatus ZeroTS(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 c, Float64 *st, UInt64 *ht, UInt64 *seed) {
    if (o != kDevice) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    Float64 per = gTicksPerFrame * kPeriod; UInt64 now = mach_absolute_time();
    if (now > gAnchor) gPeriods = (UInt64)((Float64)(now - gAnchor) / per);
    *st = (Float64)gPeriods * kPeriod; *ht = gAnchor + (UInt64)((Float64)gPeriods * per); *seed = 1;
    pthread_mutex_unlock(&gLock); return 0;
}
static OSStatus WillDo(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 c, UInt32 op, Boolean *will, Boolean *inPlace) { *will = op == kAudioServerPlugInIOOperationWriteMix; *inPlace = true; return 0; }
static OSStatus BeginOp(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo *i) { return 0; }
static OSStatus DoOp(AudioServerPlugInDriverRef d, AudioObjectID o, AudioObjectID s, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo *i, void *m, void *m2) { return 0; }
static OSStatus EndOp(AudioServerPlugInDriverRef d, AudioObjectID o, UInt32 c, UInt32 op, UInt32 n, const AudioServerPlugInIOCycleInfo *i) { return 0; }

static AudioServerPlugInDriverInterface gInterface = {NULL, QueryInterface, AddRef, Release, Initialize, CreateDevice, DestroyDevice, AddClient, RemoveClient, PerformChange, AbortChange,
    HasProperty, IsSettable, GetSize, GetData, SetData, StartIO, StopIO, ZeroTS, WillDo, BeginOp, DoOp, EndOp};
static AudioServerPlugInDriverInterface *gInterfacePtr = &gInterface;
static HRESULT QueryInterface(void *d, REFIID id, LPVOID *out) {
    CFUUIDRef u = CFUUIDCreateFromUUIDBytes(NULL, id); bool ok = CFEqual(u, IUnknownUUID) || CFEqual(u, kAudioServerPlugInDriverInterfaceUUID); CFRelease(u);
    if (!ok) { *out = NULL; return E_NOINTERFACE; } AddRef(d); *out = &gInterfacePtr; return 0;
}
__attribute__((visibility("default"))) void *Hapju_Create(CFAllocatorRef a, CFUUIDRef type) { return CFEqual(type, kAudioServerPlugInTypeUUID) ? &gInterfacePtr : NULL; }
