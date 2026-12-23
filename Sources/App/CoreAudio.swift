import CoreAudio
import Foundation

typealias Dev = AudioObjectID
let sysObj = Dev(kAudioObjectSystemObject)
let outScope = kAudioObjectPropertyScopeOutput, inScope = kAudioObjectPropertyScopeInput
let mainVolume = AudioObjectPropertySelector(0x766d_7663) // 'vmvc'

func adr(_ s: AudioObjectPropertySelector, _ sc: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: sc, mElement: 0) }
func get<T>(_ d: Dev, _ a: AudioObjectPropertyAddress, _ zero: T) -> T? {
    var a = a, v = zero, n = UInt32(MemoryLayout<T>.size)
    return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(d, &a, 0, nil, &n, $0) } == 0 ? v : nil
}
@discardableResult func put<T>(_ d: Dev, _ a: AudioObjectPropertyAddress, _ v: T) -> OSStatus {
    var a = a, v = v
    return withUnsafePointer(to: &v) { AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0) }
}
func objects(_ d: Dev, _ a: AudioObjectPropertyAddress) -> [Dev] {
    var a = a, n: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(d, &a, 0, nil, &n) == 0, n > 0 else { return [] }
    var r = [Dev](repeating: 0, count: Int(n) / 4)
    return AudioObjectGetPropertyData(d, &a, 0, nil, &n, &r) == 0 ? Array(r.prefix(Int(n) / 4)) : []
}
func text(_ d: Dev, _ s: AudioObjectPropertySelector) -> String {
    var a = adr(s), v: Unmanaged<CFString>?, n: UInt32 = 8
    return AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == 0 ? (v?.takeRetainedValue() as String? ?? "") : ""
}
func uid(_ d: Dev) -> String { text(d, kAudioDevicePropertyDeviceUID) }
func name(_ d: Dev) -> String { text(d, kAudioObjectPropertyName) }
func devices() -> [Dev] { objects(sysObj, adr(kAudioHardwarePropertyDevices)) }
func device(_ u: String) -> Dev? { u.isEmpty ? nil : devices().first { uid($0) == u } }
func transport(_ d: Dev) -> UInt32 { get(d, adr(kAudioDevicePropertyTransportType), UInt32(0)) ?? 0 }
func hasStreams(_ d: Dev, _ sc: AudioObjectPropertyScope) -> Bool { !objects(d, adr(kAudioDevicePropertyStreams, sc)).isEmpty }
func rate(_ d: Dev) -> Double { get(d, adr(kAudioDevicePropertyNominalSampleRate), 0.0) ?? 0 }
func volume(_ d: Dev) -> Double { Double(get(d, adr(mainVolume, outScope), Float(0)) ?? 0) }
func setVolume(_ d: Dev, _ v: Double) { put(d, adr(mainVolume, outScope), Float(max(0, min(1, v)))) }
func muted(_ d: Dev) -> Bool { (get(d, adr(kAudioDevicePropertyMute, outScope), UInt32(0)) ?? 0) != 0 }
func setMute(_ d: Dev, _ m: Bool) { put(d, adr(kAudioDevicePropertyMute, outScope), UInt32(m ? 1 : 0)) }
func defaultOutput() -> Dev { get(sysObj, adr(kAudioHardwarePropertyDefaultOutputDevice), Dev(0)) ?? 0 }
func setDefaultOutput(_ d: Dev) { put(sysObj, adr(kAudioHardwarePropertyDefaultOutputDevice), d); put(sysObj, adr(kAudioHardwarePropertyDefaultSystemOutputDevice), d) }
func onChange(_ d: Dev, _ a: AudioObjectPropertyAddress, _ f: @escaping () -> Void) { var a = a; AudioObjectAddPropertyListenerBlock(d, &a, .main) { _, _ in f() } }

/// The Hapju driver's one custom property: show/hide the entry in the Sound menu, name it, report its latency.
enum Driver {
    static let uid = "Hapju_Output_UID", bundle = "io.github.hanbeenmoon.hapju.driver"
    static var plugIn: Dev? {
        var a = adr(kAudioHardwarePropertyTranslateBundleIDToPlugIn), b = bundle as CFString, p = Dev(0), n: UInt32 = 4
        return withUnsafeMutablePointer(to: &b) { AudioObjectGetPropertyData(sysObj, &a, UInt32(MemoryLayout<CFString>.size), $0, &n, &p) } == 0 && p != 0 ? p : nil
    }
    @discardableResult static func configure(visible: Bool, name: String? = nil, latencyMs: Double? = nil) -> Bool {
        guard let p = plugIn else { return false }
        var d: [String: Any] = ["visible": visible]; if let name { d["name"] = name }; if let latencyMs { d["latencyMs"] = latencyMs }
        return put(p, adr(0x6870_6a63), d as CFDictionary as CFPropertyList) == 0
    }
}
