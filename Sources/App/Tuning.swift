import Foundation

/// Balances the pair for the listener from a measurement made with the Mac's own microphone.
///
/// That microphone sits next to the built-in speakers, so direct levels say little about what the listener hears.
/// The reverberant tail does: it is nearly the same everywhere in a room and follows the total power a speaker puts out.
/// So the tails give the power ratio of the two speakers, and the distances on the desk map give the direct sound.
enum Tuning {
    static let F = Design.roomF
    static func mean(_ dB: [Double], _ lo: Double, _ hi: Double) -> Double { let i = F.indices.filter { F[$0] >= lo && F[$0] <= hi }; return i.reduce(0.0) { $0 + dB[$1] } / Double(max(1, i.count)) }
    /// energy between two moments after the arrival, 500 Hz – 4 kHz, with the background before the arrival removed
    static func energy(_ x: [Double], _ p: Int, from a: Double, to b: Double, _ fs: Double) -> Double {
        let g = FFT(15), lo = Int(500 * Double(g.n) / fs), hi = Int(4000 * Double(g.n) / fs)
        func power(_ s: Int, _ len: Int) -> Double {
            var re = [Double](repeating: 0, count: g.n), im = re; let e = max(1, Int(0.001 * fs))
            for i in 0..<min(len, g.n) where s + i >= 0 && s + i < x.count { let edge: Double = Double(min(i, len - 1 - i)) / Double(e); re[i] = x[s + i] * min(1, edge) }
            g.run(&re, &im); var t = 0.0; for i in lo...hi { let q: Double = re[i] * re[i] + im[i] * im[i]; t += q / Double(i) }; return t
        }
        let len = Int((b - a) * fs), quiet = Int(0.06 * fs), q0 = p - Int(0.2 * fs); let noise: Double = q0 >= 0 ? power(q0, quiet) * Double(len) / Double(quiet) : 0
        let e = power(p + Int(a * fs), len); return max(e - noise, e * 0.02)
    }
    /// what reaches the listener: the built-in speakers' mid level and the external speaker's response, both in dB for the same input
    static func atListener(a: [Double], _ pa: Int, b: [Double], _ pb: Int, bResponse: [Double], fs: Double, micToExt: Double, earToMac: Double, earToExt: Double) -> (midA: Double, earB: [Double]) {
        let tailA = energy(a, pa, from: 0.04, to: 0.16, fs), tailB = energy(b, pb, from: 0.04, to: 0.16, fs), ratio: Double = tailA / tailB
        let direct = energy(b, pb, from: -0.002, to: 0.006, fs), room = energy(b, pb, from: 0.006, to: 0.3, fs)
        let nearB: Double = direct * pow(micToExt / earToExt, 2) + room, nearA: Double = ratio * (direct * pow(micToExt / earToMac, 2) + room), drop: Double = 10 * log10(nearB / (direct + room))
        let mid = mean(bResponse, 500, 4000); return (mid + drop + 10 * log10(nearA / nearB), bResponse.map { $0 + drop })
    }
    /// the level (dB) and correction curve that put the external speaker where it belongs next to the MacBook
    static func design(midA: Double, earB: [Double], woofer: Bool, compact: Bool = true) -> (trim: Double, curve: [Double]) {
        let low = lowest(earB, compact), need = F.indices.map { want(F[$0], woofer: woofer) - (earB[$0] - midA) }, trim = woofer ? mean(need, 90, 220) : mean(need, 400, 3000)
        return (max(-25, min(20, trim)), F.indices.map { i in let f = F[i], c = max(-14, min(5, need[i] - trim)); return f < low ? min(0, c) - fall(f, low, compact) : c })
    }
    /// how loud the external speaker should be at each frequency, relative to the MacBook's voice range
    static func want(_ f: Double, woofer: Bool) -> Double {
        func ramp(_ a: Double, _ b: Double) -> Double { max(0, min(1, log(f / a) / log(b / a))) }
        return woofer ? 9 - 7 * ramp(130, 400) - 7 * ramp(400, 1500) - 3 * ramp(4000, 12000) : 3 - 3 * ramp(120, 350) - 3 * ramp(4000, 12000)
    }
    /// where this speaker's bass really begins. A desk or a room corner can make the notes below look strong, but a small driver only breaks up on them.
    static func lowest(_ earB: [Double], _ compact: Bool) -> Double { let own = mean(earB, 100, 250), from: Double = compact ? 80 : 45; return F.indices.first { F[$0] >= from - 0.5 && earB[$0] > own - 8 }.map { F[$0] } ?? 90 }
    static func fall(_ f: Double, _ low: Double, _ compact: Bool) -> Double { f < low ? min(compact ? 36 : 12, (compact ? 24 : 10) * log2(low / f)) : 0 }
    /// How loud a deep note may get, on the scale of VolumeMap (0 dB = the MacBook at full volume). Measured on a palm-sized Bluetooth speaker:
    /// at 80 Hz the overtones pass 6 % from here on and the note itself stops getting louder, so holding it back costs nothing.
    static let cleanBass = -26.0
    /// the same limit as a digital level, for the speaker's present volume step and trim
    static func bassCeiling(_ s: Settings, step: Double, trim: Double) -> Double { s.compact ? pow(10, min(0, cleanBass - VolumeMap.level(s.extLevels, step) - trim) / 20) : 0 }
    /// what "as a woofer" changes, as the listener hears it: the line the equaliser draws under the user's own points
    static func woofer(_ s: Settings) -> (Double) -> Double {
        guard s.woofer, s.roomOn else { return { _ in 0 } }; let low = lowest(s.tuneB.isEmpty ? typical : s.tuneB, s.compact)
        return { f in want(f, woofer: true) - want(f, woofer: false) - fall(f, low, s.compact) }
    }
    /// from the external speaker's filter output to what reaches the listener, so its spectrum can be compared with the MacBook's
    static func heard(_ s: Settings) -> (Double) -> Double {
        guard s.roomOn, s.roomB.count == F.count else { return { _ in s.extDB } }; let low = lowest(s.tuneB.isEmpty ? typical : s.tuneB, s.compact)
        return { f in want(f, woofer: s.woofer) - fall(f, low, s.compact) - Design.interp(F, s.roomB, f) + s.extDB }
    }
    /// stands in until the speaker has been measured: flat, with a small speaker's bass limit
    static let typical: [Double] = F.map { $0 < 85 ? -18 * log2(85 / $0) : 0 }
}
