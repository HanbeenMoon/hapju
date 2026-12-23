import CoreAudio
import Foundation

/// Volume matching: play a short sweep at every volume step of each speaker, then confirm the balance by ear once.
struct Leveling { enum Stage { case measuring, listening, failed }; var stage = Stage.measuring, progress = 0.0, before = 0.0 }

extension Controller {
    /// How much louder the built-in speakers are at their own microphone than at the listener, relative to the external one.
    static let nearField = 12.0
    func levelStart() {
        guard busy.isEmpty, !probing, let e = duo.engine, let x = ext, let b = builtIn, let v = virtual,
              let mic = devices().first(where: { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasStreams($0, inScope) }) else { note = L("음악을 틀고 다시 눌러 주세요", "Start some music and try again"); return }
        let fs = duo.fs, g = duo.generation, slot = 0.95, T = 0.4, lead = 0.4, keep = (volume(v), volume(x))
        let extSteps = (1...16).map { Double($0) / 16 }, macSteps = [1, 2, 3, 4, 6, 8, 10, 12, 14, 16].map { Double($0) / 16 }, count = extSteps.count + macSteps.count
        guard let rec = Recorder(mic, seconds: Double(count) * slot + 5) else { note = L("맥 마이크를 열지 못했어요", "Could not open the Mac's microphone"); return }
        // quieter signal at louder steps, so the room hears about the same level throughout
        let table = s.extLevels
        let amps = extSteps.map { amp(VolumeMap.level(table, $0)) } + macSteps.map { amp(macLevel($0)) }
        let n = Int(Double(count) * slot * fs); var pa = [Float](repeating: 0, count: n), pb = pa
        for i in 0..<count { let sig = Measure.sweep(fs, seconds: T, amp: amps[i]), at = Int((Double(i) * slot + lead) * fs); if i < extSteps.count { pb.replaceSubrange(at..<at + sig.count, with: sig) } else { pa.replaceSubrange(at..<at + sig.count, with: sig) } }
        measuringLevels = true; bypass = false; leveling = Leveling(before: s.extTrimDB); setVolume(x, extSteps[0]); setMute(b, false); setMute(x, false)
        func finish(_ ok: Bool) { measuringLevels = false; setVolume(v, keep.0); setVolume(x, keep.1); followVolume(); leveling?.stage = ok ? .listening : .failed; if ok { pulse() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard self.duo.alive(g), self.leveling != nil else { _ = rec.stop(); finish(false); return }
            let p0 = rec.position, t0 = DispatchTime.now(); hj_probe(e, pa, pb, Int32(n), 0, 1)
            for i in 0..<count { DispatchQueue.main.asyncAfter(deadline: t0 + Double(i) * slot + (i < extSteps.count ? 0.12 : 0)) { // the previous sweep is still in the air for a moment
                guard self.duo.alive(g) else { return }; self.leveling?.progress = Double(i) / Double(count)
                if i < extSteps.count { setVolume(x, extSteps[i]) } else { setVolume(b, macSteps[i - extSteps.count]) } } }
            DispatchQueue.main.asyncAfter(deadline: t0 + Double(count) * slot + 0.5) { let r = rec.stop(); guard self.duo.alive(g) else { finish(false); return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let y = Measure.resample(Array(r[min(p0, r.count)...]), rec.fs, fs); var out: [(Double, Double, Double, Double)?] = [], ir: [[Double]] = []
                    for i in 0..<count { let a = Int((Double(i) * slot + lead - 0.05) * fs), z = min(y.count, a + Int((T + 0.55) * fs)); ir.append(z - a > Int((T + 0.2) * fs) ? Measure.impulse(y[a..<z], Measure.sweep(fs, seconds: T, amp: amps[i]), fs) : []) }
                    // every step of one speaker arrives at the same moment: settle that first, so a noisy step cannot pick a wrong peak
                    func arrival(_ r: Range<Int>) -> Int { let half = Int(0.7 * fs), q = r.compactMap { i in ir[i].isEmpty ? nil : (0..<half).max { abs(ir[i][$0]) < abs(ir[i][$1]) } }.sorted(); return q.isEmpty ? 0 : q[q.count / 2] }
                    let at = (arrival(0..<extSteps.count), arrival(extSteps.count..<count))
                    for i in 0..<count { guard !ir[i].isEmpty else { out.append(nil); continue }
                        let q = Measure.levels(ir[i], at: i < extSteps.count ? at.0 : at.1, fs, [(80, 250), (300, 5000), (6000, 14000)]), l = q[0].dB, m = q[1].dB, h = q[2].dB
                        let vol = i < extSteps.count ? extSteps[i] : macSteps[i - extSteps.count]; trace(String(format: "level %@ %.4f amp %.3f: low %.1f mid %.1f high %.1f clear %.0f", i < extSteps.count ? "ext" : "mac", vol, amps[i], l, m, h, q[1].clear)); out.append(q[1].clear > 4 ? (vol, l, m, h) : nil) }
                    DispatchQueue.main.async { finish(self.duo.alive(g) && self.keepLevels(Array(out[..<extSteps.count]).compactMap { $0 }, Array(out[extSteps.count...]).compactMap { $0 })) } } } }
    }
    private func amp(_ dB: Double) -> Double { max(0.02, min(0.7, 0.2 * pow(10, (-22 - dB) / 20))) }
    private func keepLevels(_ e: [(Double, Double, Double, Double)], _ m: [(Double, Double, Double, Double)]) -> Bool {
        guard e.count >= 8, m.count >= 5, let top = m.last, top.0 == 1 else { return false }
        var n = s; n.macLevels = VolumeMap.rising(VolumeMap.curve(m).map { [$0[0], $0[1] - top.2] }); n.extLevels = VolumeMap.rising(VolumeMap.curve(e).map { [$0[0], $0[1] - top.2 + Self.nearField] }); n.levelsMeasured = true; s = n; return true
    }
    /// alternating bursts, MacBook then external speaker, through the levels that music will use
    private func pulse() {
        guard leveling?.stage == .listening, let e = duo.engine else { return }
        if hj_probe_active(e) == 0 { let fs = duo.fs, n = Int(1.5 * fs), k = Measure.burst(fs, seconds: 0.4, rms: 0.09), t = Float(pow(10, trimDB / 20)); var a = [Float](repeating: 0, count: n), b = a
            a.replaceSubrange(0..<k.count, with: k); let o = Int(0.65 * fs); b.replaceSubrange(o..<o + k.count, with: k.map { $0 * t }); hj_probe(e, a, b, Int32(n), 0, 1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.pulse() }
    }
    func levelDone(_ keep: Bool) { if !keep, let l = leveling { s.extTrimDB = l.before }; leveling = nil; if keep { note = L("음량을 맞췄어요. 이제 음량 키를 눌러도 같이 움직여요", "Volume matched. The keys now move both equally") } }
}
extension Measure {
    /// band power (dB) of the first 120 ms after a known arrival, with the background taken from just before it
    static func levels(_ x: [Double], at p: Int, _ fs: Double, _ bands: [(Double, Double)]) -> [(dB: Double, clear: Double)] {
        let g = FFT(14), len = min(g.n, Int(0.125 * fs)), a = max(0, p - Int(0.005 * fs)), z = max(0, p - Int(0.27 * fs))
        func power(_ s: Int) -> [Double] {
            var re = [Double](repeating: 0, count: g.n), im = re; for i in 0..<len where s + i < x.count { let w: Double = i > len / 2 ? Design.fade(i - len / 2, len / 2) : 1; re[i] = x[s + i] * w }
            g.run(&re, &im); return bands.map { lo, hi in let i0 = max(1, Int(lo * Double(g.n) / fs)), i1 = min(g.n / 2, Int(hi * Double(g.n) / fs)); var e = 0.0; for i in i0...max(i0, i1) { let pw: Double = re[i] * re[i] + im[i] * im[i]; e += pw / Double(i) }; return e } // pink weighting
        }
        let s = power(a), n = z + len < a - Int(0.05 * fs) ? power(z) : s.map { _ in 0 }
        var out: [(dB: Double, clear: Double)] = []
        for i in s.indices { let sig: Double = s[i], noise: Double = n[i], net: Double = max(sig - noise, sig * 0.05), ratio: Double = (sig + 1e-20) / (noise + 1e-20); out.append((dB: 10 * log10(net + 1e-20), clear: 10 * log10(ratio))) }
        return out
    }
    /// soft mid-range noise, 250 Hz – 3 kHz: the part of music that decides how loud it feels
    static func burst(_ fs: Double, seconds: Double, rms: Double) -> [Float] {
        let n = Int(seconds * fs), ka: Double = 1 - exp(-2 * Double.pi * 1500 / fs), kb: Double = 1 - exp(-2 * Double.pi * 250 / fs); var x: UInt64 = 0x2545_F491_4F6C_DD1D, l1 = 0.0, l2 = 0.0, h = 0.0, o = [Double](repeating: 0, count: n)
        for i in 0..<n { x ^= x << 13; x ^= x >> 7; x ^= x << 17; let v = Double(Int64(bitPattern: x)) / 9.3e18; l1 += (v - l1) * ka; l2 += (l1 - l2) * ka; h += (l2 - h) * kb; o[i] = l2 - h }
        var e = 0.0; for v in o { e += v * v }; let g: Double = rms / sqrt(e / Double(n)), f: Double = 0.03 * fs
        return (0..<n).map { i -> Float in let w: Double = min(1, min(Double(i) / f, Double(n - i) / f)); return Float(o[i] * g * w) }
    }
}
