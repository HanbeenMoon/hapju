import AVFoundation
import CoreAudio
import Foundation

/// Signal generation and analysis for the microphone measurements. Recordings live in memory only.
enum Measure {
    static let fft = FFT(16), lock = NSLock()
    /// where the timing signal lives, tried from the top: the first is above most adults' hearing, the last works on almost any speaker
    static let bands: [(lo: Double, hi: Double)] = [(17000, 19000), (15500, 18000), (10500, 15500)]
    /// what one check heard: `silent` means the Mac came through but the other speaker did not, `deaf` that the microphone heard neither (lid closed, loud room)
    enum Heard { case both, silent, deaf }
    static func heard(mac: Double, ext: Double, near: Bool) -> Heard { mac <= 12 ? .deaf : ext > (near ? 6 : 12) ? .both : .silent }
    /// the check after `misses` failed ones: which band, how loud, and how long to wait first. Stays above hearing unless the listener allowed otherwise.
    static func retry(misses: Int, band: Int, audible: Bool, _ h: Heard) -> (band: Int, wait: Double) {
        let lower = audible && h == .silent && misses % 2 == 0 && band < bands.count - 1
        let tries: Int = audible && h == .silent ? 2 * bands.count : 2
        return (audible ? (lower ? band + 1 : band) : 0, misses < tries ? 4 : 300)
    }
    /// pseudo-noise with steep edges, built in the frequency domain so nothing leaks down into the audible range
    static func noise(_ n: Int, _ fs: Double, rms: Double, seed: UInt64, band: Int = 2) -> [Float] {
        var bits = 10; while 1 << bits < n { bits += 1 }
        let f = FFT(bits), N = f.n, lo = bands[band].lo, hi = min(bands[band].hi, fs * 0.46), edge = 250.0; var x = seed, re = [Double](repeating: 0, count: N), im = re
        for k in 1..<N / 2 { let hz: Double = Double(k) * fs / Double(N); if hz < lo || hz > hi { continue }
            x ^= x << 13; x ^= x >> 7; x ^= x << 17; let phase: Double = Double(x >> 11) / 9007199254740992 * 2 * Double.pi, near: Double = min(hz - lo, hi - hz) / edge, w: Double = near >= 1 ? 1 : 0.5 - 0.5 * cos(Double.pi * near)
            re[k] = w * cos(phase); im[k] = w * sin(phase); re[N - k] = re[k]; im[N - k] = -im[k] }
        f.run(&re, &im, inverse: true)
        var e = 0.0; for i in 0..<n { e += re[i] * re[i] }; let g: Double = rms / sqrt(e / Double(n)), F: Double = 0.25 * fs
        return (0..<n).map { i -> Float in let u: Double = min(1, min(Double(i), Double(n - i)) / F); return Float(re[i] * g * (0.5 - 0.5 * cos(Double.pi * u))) }
    }
    static func resample(_ x: [Float], _ from: Double, _ to: Double) -> [Float] {
        if from == to || x.isEmpty { return x }; let r = from / to, n = Int(Double(x.count) / r), W = 16, c = min(1, to / from)
        return (0..<n).map { i in let t = Double(i) * r, b = Int(t); var s = 0.0
            for k in max(0, b - W + 1)...max(max(0, b - W + 1), min(x.count - 1, b + W)) { let d = t - Double(k), a = Double.pi * d * c; let w = 0.5 + 0.5 * cos(.pi * d / Double(W + 1)); s += Double(x[k]) * (abs(a) < 1e-9 ? 1 : sin(a) / a) * w * c }; return Float(s) }
    }
    /// arrival time (ms) and confidence. Chunks are short and summed as energy, so clock skew cannot smear the peak.
    static func arrival(_ r: [Float], _ ref: [Float], _ fs: Double, around: Double? = nil, band: Int = 2) -> (ms: Double, z: Double) {
        let low = bands[band].lo, high = bands[band].hi
        let L = Int(0.4 * fs), n = fft.n, maxLag = min(n - L, Int(0.7 * fs)); var acc = [Double](repeating: 0, count: maxLag), c = 0
        lock.lock(); defer { lock.unlock() }
        while (c + 1) * L <= ref.count {
            var ar = [Double](repeating: 0, count: n), ai = ar, br = ar, bi = ar
            for i in 0..<L { ar[i] = Double(ref[c * L + i]) }; for i in 0..<min(n, L + maxLag) where c * L + i < r.count { br[i] = Double(r[c * L + i]) }
            fft.run(&ar, &ai); fft.run(&br, &bi)
            for i in 0..<n { let f: Double = Double(i) * fs / Double(n); guard i <= n / 2, f > low, f < high else { br[i] = 0; bi[i] = 0; continue }
                let a: Double = ar[i], b: Double = ai[i], c: Double = br[i], d: Double = bi[i], w: Double = 1 / (hypot(c, d) * hypot(a, b) + 1e-12)
                br[i] = (c * a + d * b) * w; bi[i] = (d * a - c * b) * w }
            fft.run(&br, &bi, inverse: true); for i in 0..<maxLag { acc[i] += br[i] * br[i] + bi[i] * bi[i] }; c += 1 }
        var win = 0..<maxLag; if let ms = around { let lo: Int = Int((ms - 4) / 1000 * fs), hi: Int = Int((ms + 4) / 1000 * fs), end: Int = max(0, min(maxLag, hi)); win = min(max(0, lo), end)..<end }
        guard c > 0, !win.isEmpty else { return (0, 0) }
        let p = win.max { acc[$0] < acc[$1] }!, mean = acc.reduce(0, +) / Double(maxLag), sd = sqrt(acc.reduce(0.0) { (s: Double, v: Double) -> Double in s + (v - mean) * (v - mean) } / Double(maxLag))
        return (Double(p) / fs * 1000, (acc[p] - mean) / (sd + 1e-30))
    }
    static func sweep(_ fs: Double, seconds T: Double, amp: Double) -> [Float] {
        let N = Int(T * fs), f0 = 40.0, L = log(18000 / f0)
        let rate: Double = 2 * Double.pi * f0 * T / L
        return (0..<N).map { i -> Float in
            let t: Double = Double(i) / fs, rise: Double = Double(i) / (0.05 * fs), fall: Double = Double(N - i) / (0.01 * fs)
            let phase: Double = rate * (exp(t / T * L) - 1); return Float(amp * min(1, min(rise, fall)) * sin(phase))
        }
    }
    /// deconvolved recording: the impulse response, starting at the first recorded sample
    static func impulse(_ rec: ArraySlice<Float>, _ sig: [Float], _ fs: Double) -> [Double] {
        let f = FFT(18), n = f.n; var xr = [Double](repeating: 0, count: n), xi = xr, sr = xr, si = xr
        for (i, v) in rec.prefix(n).enumerated() { xr[i] = Double(v) }; for (i, v) in sig.enumerated() { sr[i] = Double(v) }
        f.run(&xr, &xi); f.run(&sr, &si); var pw = [Double](repeating: 0, count: n); for i in 0..<n { let r: Double = sr[i], m: Double = si[i]; pw[i] = r * r + m * m }
        let floor: Double = 1e-6 * (pw[0..<n / 2].max() ?? 0)
        for i in 0..<n {
            let hz: Double = Double(min(i, n - i)) * fs / Double(n), w: Double = hz > 35 && hz < 18500 ? 1 / (pw[i] + floor) : 0
            let ar: Double = xr[i], ai: Double = xi[i], br: Double = sr[i], bi: Double = si[i]
            xr[i] = (ar * br + ai * bi) * w; xi[i] = (ai * br - ar * bi) * w
        }
        f.run(&xr, &xi, inverse: true)
        return xr
    }
    /// impulse response → arrival (ms), 1/3-octave response (dB) on Design.roomF, signal-to-noise (dB)
    static func response(_ rec: ArraySlice<Float>, _ sig: [Float], _ fs: Double) -> (ms: Double, dB: [Double], snr: Double) {
        let xr = impulse(rec, sig, fs), n = xr.count
        let m = min(rec.count, n / 2), p = (0..<m).max { abs(xr[$0]) < abs(xr[$1]) } ?? 0; let sorted = (0..<m).map { abs(xr[$0]) }.sorted()
        let g = FFT(16); var hr = [Double](repeating: 0, count: g.n), hi = hr; let pre = Int(0.03 * fs), len = Int(0.3 * fs)
        for i in 0..<len where p - pre + i >= 0 && p - pre + i < n { let g: Double = i < len / 2 ? 1 : Design.fade(i - len / 2, len / 2); hr[i] = xr[p - pre + i] * g }
        g.run(&hr, &hi)
        let dB = Design.roomF.map { c -> Double in let a = Int(c * pow(2, -1 / 6.0) * Double(g.n) / fs), b = max(a + 1, Int(c * pow(2, 1 / 6.0) * Double(g.n) / fs)); var s = 0.0; for i in a...min(b, g.n / 2) { s += hr[i] * hr[i] + hi[i] * hi[i] }; return 10 * log10(s / Double(b - a + 1) + 1e-20) }
        return (Double(p) / fs * 1000, dB, 20 * log10(abs(xr[p]) / (sorted[m / 2] + 1e-20)))
    }
    /// correction toward a gentle house curve; cuts freely, boosts little, never fights a roll-off
    static func correction(_ r: [Double], from lo: Double, to hi: Double) -> [Double] {
        let F = Design.roomF, ref = F.indices.filter { F[$0] >= 300 && F[$0] <= 3000 }, mean = ref.map { r[$0] }.reduce(0, +) / Double(ref.count)
        return F.indices.map { i in let f = F[i]
            let target = f < 400 ? min(4, 4 * log2(400 / f) / 2.5) : f > 2000 ? -0.8 * log2(f / 2000) : 0
            let e = target - (r[i] - mean); if e > 14 { return 0 } // roll-off or a null: leave it alone
            let edge = min(1, max(0, 1.5 * log2(f / lo))) * min(1, max(0, 1.5 * log2(hi / f)))
            return max(-9, min(4, e)) * edge * 0.85 }
    }
}

/// records one input device while a signal plays
final class Recorder {
    private var rec: UnsafeMutablePointer<HJRec>, id: AudioDeviceIOProcID?, dev: Dev; let fs: Double
    init?(_ d: Dev, seconds: Double) {
        fs = rate(d); guard fs > 8000 else { return nil }; dev = d; rec = hjrec_new(Int32(fs * seconds))
        guard AudioDeviceCreateIOProcID(d, hjrec_ioproc, UnsafeMutableRawPointer(rec), &id) == 0, AudioDeviceStart(d, id) == 0 else { if let id { AudioDeviceDestroyIOProcID(d, id) }; hjrec_free(rec); id = nil; return nil }
    }
    var position: Int { Int(hjrec_pos(rec)) }
    func stop() -> [Float] {
        guard let i = id else { return [] }; AudioDeviceStop(dev, i); AudioDeviceDestroyIOProcID(dev, i); id = nil
        let r = Array(UnsafeBufferPointer(start: rec.pointee.buf, count: position)); hjrec_free(rec); return r
    }
}
