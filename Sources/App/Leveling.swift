import CoreAudio
import Foundation

/// Volume matching: play a short sweep at every volume step of each speaker, then two long sweeps to balance the pair at the listener.
struct Leveling { var failed = false, progress = 0.0 }

extension Controller {
    func autoTune() {
        guard leveling == nil, busy.isEmpty, duo.running else { return }; leveling = Leveling()
        func go() { guard leveling != nil else { return }; if probing { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { go() } } else if s.levelsMeasured { balance() } else { levelStart() } } // a timing check may be under way
        go()
    }
    private func levelStart() {
        guard busy.isEmpty, !probing, let e = duo.engine, let x = ext, let b = builtIn, let v = virtual,
              let mic = devices().first(where: { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasStreams($0, inScope) }) else { leveling = nil; note = L("음악을 틀고 다시 눌러 주세요", "Start some music and try again"); return }
        let fs = duo.fs, g = duo.generation, slot = 0.95, T = 0.4, lead = 0.4, keep = (volume(v), volume(x))
        let extSteps = (1...16).map { Double($0) / 16 }, macSteps = [1, 2, 3, 4, 6, 8, 10, 12, 14, 16].map { Double($0) / 16 }, count = extSteps.count + macSteps.count
        guard let rec = Recorder(mic, seconds: Double(count) * slot + 5) else { leveling = nil; note = L("맥 마이크를 열지 못했어요", "Could not open the Mac's microphone"); return }
        // quieter signal at louder steps, so the room hears about the same level throughout
        let table = s.extLevels
        let amps = extSteps.map { amp(VolumeMap.level(table, $0)) } + macSteps.map { amp(macLevel($0)) }
        let n = Int(Double(count) * slot * fs); var pa = [Float](repeating: 0, count: n), pb = pa
        for i in 0..<count { let sig = Measure.sweep(fs, seconds: T, amp: amps[i]), at = Int((Double(i) * slot + lead) * fs); if i < extSteps.count { pb.replaceSubrange(at..<at + sig.count, with: sig) } else { pa.replaceSubrange(at..<at + sig.count, with: sig) } }
        measuringLevels = true; bypass = false; leveling = Leveling(); setVolume(x, extSteps[0]); setMute(b, false); setMute(x, false)
        func finish(_ ok: Bool) { measuringLevels = false; setVolume(v, keep.0); setVolume(x, keep.1); followVolume(); if ok { balance() } else { leveling?.failed = true } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard self.duo.alive(g), self.leveling != nil else { _ = rec.stop(); finish(false); return }
            let p0 = rec.position, t0 = DispatchTime.now(); hj_probe(e, pa, pb, Int32(n), 0, 1)
            for i in 0..<count { DispatchQueue.main.asyncAfter(deadline: t0 + Double(i) * slot + (i < extSteps.count ? 0.12 : 0)) { // the previous sweep is still in the air for a moment
                guard self.duo.alive(g) else { return }; self.leveling?.progress = 0.75 * Double(i) / Double(count)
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
        var n = s; n.macLevels = VolumeMap.rising(VolumeMap.curve(m).map { [$0[0], $0[1] - top.2] }); n.extLevels = VolumeMap.rising(VolumeMap.curve(e).map { [$0[0], $0[1] - top.2 + 12] }); n.levelsMeasured = true; s = n; return true
    }
    /// one long sweep from each speaker, at a fixed moderate volume
    private func balance() {
        guard busy.isEmpty, !probing, let e = duo.engine, let x = ext, let b = builtIn, let v = virtual,
              let mic = devices().first(where: { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasStreams($0, inScope) }), let rec = Recorder(mic, seconds: 13) else { leveling = nil; note = L("음악을 틀고 다시 눌러 주세요", "Start some music and try again"); return }
        let fs = duo.fs, g = duo.generation, T = 3.0, slot = 4.4, keep = (volume(v), volume(x)), macAt = 0.75, target = macLevel(macAt)
        let extAt = VolumeMap.external(s.extLevels, target).volume, sig = Measure.sweep(fs, seconds: T, amp: 0.3), n = Int(2 * slot * fs), second = Int(slot * fs)
        var pa = [Float](repeating: 0, count: n), pb = pa; pa.replaceSubrange(0..<sig.count, with: sig); pb.replaceSubrange(second..<second + sig.count, with: sig)
        let l = s.listener, p = s.speaker, micToExt = max(0.2, hypot(p.x, p.y)), earToMac = max(0.3, hypot(l.x, l.y)), earToExt = max(0.3, hypot(p.x - l.x, p.y - l.y))
        let start = leveling?.progress ?? 0; measuringLevels = true; bypass = false; if leveling == nil { leveling = Leveling() }
        setMute(b, false); setMute(x, false); setVolume(b, macAt); setVolume(x, extAt)
        func finish(_ new: Settings?) { measuringLevels = false; setVolume(v, keep.0); setVolume(x, keep.1); if let new { s = new; leveling = nil; note = L("두 스피커의 균형을 자동으로 맞췄어요", "Balanced both speakers automatically") } else { leveling?.failed = true }; followVolume() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard self.duo.alive(g) else { _ = rec.stop(); finish(nil); return }
            let p0 = rec.position; hj_probe(e, pa, pb, Int32(n), 0, 1)
            for i in 1...8 { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 2 * slot / 8) { if self.measuringLevels { self.leveling?.progress = start + (1 - start) * Double(i) / 8 } } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2 * slot + 0.5) { let r = rec.stop(); guard self.duo.alive(g) else { finish(nil); return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let y = Measure.resample(Array(r[min(p0, r.count)...]), rec.fs, fs); guard y.count > second + sig.count + Int(0.6 * fs) else { DispatchQueue.main.async { finish(nil) }; return }
                    let ya = y[0..<second], yb = y[second...], ra = Measure.response(ya, sig, fs), rb = Measure.response(yb, sig, fs), ia = Measure.impulse(ya, sig, fs), ib = Measure.impulse(yb, sig, fs)
                    let q = Tuning.atListener(a: ia, Int(ra.ms * fs / 1000), b: ib, Int(rb.ms * fs / 1000), bResponse: rb.dB, fs: fs, micToExt: micToExt, earToMac: earToMac, earToExt: earToExt)
                    trace(String(format: "balance snr %.0f/%.0f arrive %.0f/%.0f ms, at mic mac %.1f ext %.1f, at ear mac %.1f ext %.1f (%.2f %.2f %.2f m)", ra.snr, rb.snr, ra.ms, rb.ms, Tuning.mean(ra.dB, 500, 4000), Tuning.mean(rb.dB, 500, 4000), q.midA, Tuning.mean(q.earB, 500, 4000), micToExt, earToMac, earToExt))
                    trace("ext response " + [40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 630, 1000, 2000, 4000, 8000].map { f in String(format: "%.0f:%.1f", f, Design.interp(Design.roomF, rb.dB, f)) }.joined(separator: " "))
                    DispatchQueue.main.async { guard ra.snr > 40, rb.snr > 40, self.duo.alive(g) else { finish(nil); return }
                        var n = self.s; n.tuneMidA = q.midA - target; let at = VolumeMap.level(n.extLevels, extAt); n.tuneB = q.earB.map { $0 - at }; n.extDB = 0; n.macDB = 0; n.seatOffsetMs = nil; n.roomA = []; n.roomMic = ""; self.retune(&n); finish(n) } } } }
    }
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
}
