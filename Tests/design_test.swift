// Offline checks of filter design and measurement maths (see test.sh)
import Foundation
@main struct T { static func main() {
    var bad = 0; func check(_ n: String, _ ok: Bool, _ v: Double) { print(ok ? "ok  " : "FAIL", n.padding(toLength: 52, withPad: " ", startingAt: 0), String(format: "%.4g", v)); if !ok { bad += 1 } }
    check("ISO 226: 40 phon at 1 kHz is 40 dB", abs(Design.contour(40, 17) - 40) < 0.1, Design.contour(40, 17)); check("ISO 226: 40 phon at 100 Hz is 64.4 dB", abs(Design.contour(40, 7) - 64.37) < 0.2, Design.contour(40, 7))
    func response(_ h: [Float], _ fs: Double, _ f: Double) -> (Double, Double) { var r = 0.0, i = 0.0; for (n, v) in h.enumerated() { let w = 2 * .pi * f * Double(n) / fs; r += Double(v) * cos(w); i -= Double(v) * sin(w) }; return (r, i) }
    func dB(_ z: (Double, Double)) -> Double { 10 * log10(z.0 * z.0 + z.1 * z.1) }
    for fs in [44100.0, 48000, 96000] { var s = Settings(); s.sound = Scene.all[2].sound; let c = Design.common(s, phon: 55); let h = Design.minimumPhase(fs, c); var worst = 0.0; for f in [40.0, 63, 100, 200, 500, 1000, 3000, 8000, 15000] { worst = max(worst, abs(dB(response(h, fs, f)) - c(f))) }; check("minimum-phase FIR matches its target at \(Int(fs)) (dB)", worst < 0.35, worst)
        let p = h.indices.max { abs(h[$0]) < abs(h[$1]) }!; check("no pre-ringing: peak in the first samples", p < 8, Double(p)) }
    var s = Settings(); s.sound = Sound(); s.sound.loudness = false; s.sound.role = .sub; s.sound.crossover = 180; let r = Design.filters(s, fs: 48000, phon: 78); var worst = 0.0
    for f in stride(from: 60.0, through: 600, by: 10) { let a = response(r.a, 48000, f), b = response(r.b, 48000, f); worst = max(worst, abs(dB((a.0 + b.0, a.1 + b.1)))) }; check("crossover halves add up flat (dB)", worst < 0.4, worst)
    let fs = 48000.0, a = Measure.noise(96000, fs, rms: 0.01, seed: 11), b = Measure.noise(96000, fs, rms: 0.01, seed: 22); var g = SystemRandomNumberGenerator(); var x = (0..<110_000).map { _ in Float.random(in: -0.02...0.02, using: &g) }
    for i in 0..<96000 { x[i + 1500] += a[i]; x[i + 6900] += 0.2 * b[i] }; let m = Measure.arrival(x, a, fs), j = Measure.arrival(x, b, fs); check("delay found under louder noise (ms, true 112.5)", abs(j.ms - m.ms - 112.5) < 0.05, j.ms - m.ms)
    let y = Measure.resample((0..<48000).map { Float(sin(2 * .pi * 1000 * Double($0) / 48000)) }, 48000, 44100); var e = 0.0; for i in 1000..<40000 { e = max(e, abs(Double(y[i]) - sin(2 * .pi * 1000 * Double(i) / 44100))) }; check("resampler error", e < 0.002, e)
    let sw = Measure.sweep(fs, seconds: 1.5, amp: 0.3); var rec = [Float](repeating: 0, count: 130_000); for i in sw.indices { rec[i + 4800] += 0.5 * sw[i] }; let q = Measure.response(rec[...], sw, fs); check("sweep arrival (ms, true 100)", abs(q.ms - 100) < 0.05, q.ms); let flat = zip(Design.roomF, q.dB).filter { $0.0 > 70 && $0.0 < 14000 }.map(\.1); check("sweep response is flat (dB spread)", flat.max()! - flat.min()! < 0.5, flat.max()! - flat.min()!)
    let corr = Measure.correction(Design.roomF.map { $0 > 90 && $0 < 130 ? 10 : 0 }, from: 50, to: 9000); check("room correction cuts a boom, never boosts past 4 dB", corr.min()! < -4 && corr.max()! <= 4, corr.min()!)
    // volume matching: whatever the speaker's own steps are, step + trim must land exactly on the requested loudness
    let mac = (1...16).map { [Double($0) / 16, 40 * log10(Double($0) / 16)] }, odd = VolumeMap.rising([[0.0625, -41], [0.125, -33], [0.25, -33.5], [0.3125, -21], [0.5, -9], [0.75, 0.5], [1, 6]])
    var gap = 0.0, back = 0.0; for i in 1...64 { let x = Double(i) / 64, want = VolumeMap.level(mac, x), r = VolumeMap.external(odd, want); if want < 6 { gap = max(gap, abs(VolumeMap.level(odd, r.volume) + r.trim - want)) }; back = max(back, abs(VolumeMap.volume(mac, want) - x)) }
    let bent = VolumeMap.curve((1...8).map { let v = Double($0) * 3; return (Double($0) / 8, v - 10, v + ($0 == 4 ? 5 : 0), v - 20) }); check("one noisy band does not bend the volume curve (dB)", (0..<8).allSatisfy { abs(bent[$0][1] - Double($0 + 1) * 3) < 1e-9 }, bent[3][1])
    check("external speaker follows at every volume (dB)", gap < 0.11, gap); check("volume survives a round trip", back < 0.001, back)
    print(bad == 0 ? "all passed" : "\(bad) FAILED"); exit(Int32(bad)) } }
