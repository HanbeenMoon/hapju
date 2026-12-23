import CoreAudio
import Foundation

/// Owns the Core Audio plumbing: a tap on the Hapju device feeding a private aggregate of both speakers.
/// The external speaker is the master clock; the built-in one is drift-compensated against it.
final class Duo {
    private(set) var engine: OpaquePointer?, fs = 48000.0, generation = 0, error = ""
    private var agg = Dev(0), tap = Dev(0), proc: AudioDeviceIOProcID?
    var running: Bool { engine != nil }
    /// true while the engine that was running at generation `g` still exists; check before using a pointer kept across a delay
    func alive(_ g: Int) -> Bool { engine != nil && generation == g }

    func start(external: String, builtIn: String) -> Bool {
        guard engine == nil else { return true }
        let d = CATapDescription(excludingProcesses: [], deviceUID: Driver.uid, stream: 0)
        d.isPrivate = true; d.muteBehavior = .unmuted; d.name = "Hapju"
        var st = AudioHardwareCreateProcessTap(d, &tap); guard st == 0 else { return fail("tap", st) }
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Hapju engine", kAudioAggregateDeviceUIDKey: "io.github.hanbeenmoon.hapju.engine.\(getpid())", kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: external, kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: external], [kAudioSubDeviceUIDKey: builtIn, kAudioSubDeviceDriftCompensationKey: true, kAudioSubDeviceDriftCompensationQualityKey: kAudioAggregateDriftCompensationMaxQuality]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]]
        st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &agg); guard st == 0 else { return fail("aggregate", st) }
        fs = rate(agg); if fs < 8000 { fs = device(external).map(rate) ?? 48000 }
        let e = hj_new(fs); engine = e; generation += 1
        st = AudioDeviceCreateIOProcID(agg, hj_ioproc, UnsafeMutableRawPointer(e), &proc); guard st == 0 else { return fail("ioproc", st) }
        st = AudioDeviceStart(agg, proc); guard st == 0 else { return fail("start", st) }
        error = ""; trace("engine start \(Int(fs)) Hz"); return true
    }
    private func fail(_ w: String, _ s: OSStatus) -> Bool { error = "\(w) \(s)"; trace("FAIL \(error)"); stop(); return false }
    func stop() {
        let was = running
        if agg != 0, let p = proc { AudioDeviceStop(agg, p); AudioDeviceDestroyIOProcID(agg, p) }; proc = nil
        if agg != 0 { AudioHardwareDestroyAggregateDevice(agg); agg = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
        if let e = engine { engine = nil; hj_free(e) }
        if was { trace("engine stop") }
    }
}
