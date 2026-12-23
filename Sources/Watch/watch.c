// Waits (event-driven, no polling) for the chosen speaker and opens Hapju when it connects.
#include <CoreAudio/CoreAudio.h>
#include <dispatch/dispatch.h>
#include <mach-o/dyld.h>
#include <pwd.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;
static char app[4096], cfg[4096]; static bool was = false;
static bool present(void) {
    char want[512] = {0}; FILE *f = fopen(cfg, "r"); if (!f) return false; size_t k = fread(want, 1, sizeof want - 1, f); fclose(f); while (k && (want[k - 1] == '\n' || want[k - 1] == ' ')) want[--k] = 0; if (!k) return false;
    CFStringRef u = CFStringCreateWithCString(NULL, want, kCFStringEncodingUTF8); if (!u) return false;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, 0}; AudioObjectID d = 0; UInt32 n = sizeof d;
    OSStatus e = AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &n, &d); CFRelease(u); return e == 0 && d != 0;
}
static void check(void) {
    bool now = present();
    if (now && !was) { char *v[] = {"/usr/bin/open", "-g", "-a", app, "--args", "--background", NULL}; pid_t p; if (posix_spawn(&p, v[0], NULL, NULL, v, environ) == 0) waitpid(p, NULL, 0); }
    was = now;
}
int main(void) {
    char raw[4096]; uint32_t n = sizeof raw; if (_NSGetExecutablePath(raw, &n) || !realpath(raw, app)) return 1;
    for (int i = 0; i < 3; i++) { char *s = strrchr(app, '/'); if (!s) return 1; *s = 0; } // …/Hapju.app
    const struct passwd *w = getpwuid(getuid()); if (!w) return 1; snprintf(cfg, sizeof cfg, "%s/Library/Application Support/Hapju/speaker", w->pw_dir);
    AudioObjectPropertySelector sel[] = {kAudioHardwarePropertyDevices, kAudioHardwarePropertyServiceRestarted};
    for (int i = 0; i < 2; i++) { AudioObjectPropertyAddress a = {sel[i], kAudioObjectPropertyScopeGlobal, 0}; AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &a, dispatch_get_main_queue(), ^(UInt32 c, const AudioObjectPropertyAddress *p) { check(); }); }
    check(); dispatch_main();
}
