import CoreAudio
import Foundation

/// Loudness tables: [[volume 0…1, dB]], where 0 dB is the MacBook at full volume and equal numbers sound equally loud.
/// Bluetooth speakers have their own step sizes and range, so the external speaker is measured step by step.
enum VolumeMap {
    /// a typical small speaker, used until this one has been measured
    static let typical: [[Double]] = [[0.0625, -36], [0.125, -30], [0.1875, -25], [0.25, -20], [0.3125, -15], [0.375, -11], [0.4375, -7.5], [0.5, -5], [0.5625, -2.5], [0.625, 0], [0.75, 3], [0.875, 6], [1, 9]]
    static func level(_ t: [[Double]], _ x: Double) -> Double {
        guard let a = t.first, let z = t.last else { return 0 }
        if x <= a[0] { return a[1] + 20 * log10(max(x, 1e-4) / a[0]) }; if x >= z[0] { return z[1] }
        let i = t.firstIndex { $0[0] >= x }!, p = t[i - 1], q = t[i], f: Double = (x - p[0]) / (q[0] - p[0]); return p[1] + f * (q[1] - p[1])
    }
    static func volume(_ t: [[Double]], _ dB: Double) -> Double {
        var lo = 0.0, hi = 1.0; if level(t, 1) <= dB { return 1 }
        for _ in 0..<30 { let m = (lo + hi) / 2; if level(t, m) < dB { lo = m } else { hi = m } }; return hi
    }
    /// the lowest measured step that is loud enough, and the digital trim (≤ 0 dB) that makes it exact
    static func external(_ t: [[Double]], _ dB: Double) -> (volume: Double, trim: Double) {
        guard let p = t.first(where: { $0[1] >= dB - 0.1 }) ?? t.last else { return (0, 0) }; return (p[0], max(-60, min(0, dB - p[1])))
    }
    /// one curve from readings in three bands: each step is the median of the three, so a cough in one band does not bend it
    static func curve(_ r: [(Double, Double, Double, Double)]) -> [[Double]] {
        guard let z = r.last else { return [] }; var out = [[z.0, z.2]], y = z.2
        for i in stride(from: r.count - 1, to: 0, by: -1) { let p = r[i - 1], q = r[i]; y -= max(0, [q.1 - p.1, q.2 - p.2, q.3 - p.3].sorted()[1]); out.append([p.0, y]) }
        return out.reversed()
    }
    /// louder steps can never measure quieter; small dips are measurement noise
    static func rising(_ t: [[Double]]) -> [[Double]] { var top = -200.0; return t.sorted { $0[0] < $1[0] }.map { top = max(top, $0[1]); return [$0[0], top] } }
}
func taper(_ d: Dev, _ x: Double) -> Double { // the device's own volume → dB
    var a = adr(kAudioDevicePropertyVolumeScalarToDecibels, outScope), v = Float(x), n: UInt32 = 4
    if !AudioObjectHasProperty(d, &a) { a.mElement = 1 }
    return AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == 0 ? max(-90, Double(v)) : 20 * log10(max(x, 1e-4)) * 1.5
}
