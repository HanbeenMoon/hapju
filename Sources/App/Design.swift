import Accelerate
import Foundation

/// In-place complex FFT, double precision, power of two.
final class FFT {
    let n: Int, log2n: vDSP_Length, setup: FFTSetupD
    init(_ log2: Int) { log2n = vDSP_Length(log2); n = 1 << log2; setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2))! }
    deinit { vDSP_destroy_fftsetupD(setup) }
    func run(_ re: inout [Double], _ im: inout [Double], inverse: Bool = false) {
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in
            var z = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            vDSP_fft_zipD(setup, &z, 1, log2n, FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
            if inverse { var g = 1 / Double(n); vDSP_vsmulD(r.baseAddress!, 1, &g, r.baseAddress!, 1, vDSP_Length(n)); vDSP_vsmulD(i.baseAddress!, 1, &g, i.baseAddress!, 1, vDSP_Length(n)) } } }
    }
}

enum Design {
    /// analogue-prototype magnitude in dB, so curves are identical at every sample rate and do not cramp near Nyquist
    static func gain(_ b: Band, _ f: Double) -> Double {
        guard b.on else { return 0 }
        let x = f / b.f, x2 = x * x, A = pow(10, b.g / 40), q = max(0.1, b.q)
        func mag(_ re: Double, _ im: Double) -> Double { re * re + im * im }
        switch b.type {
        case "pk": return 10 * log10(mag(1 - x2, x * A / q) / mag(1 - x2, x / (A * q)))
        case "ls": let s = sqrt(A) / q; return 10 * log10(A * A * mag(A - x2, s * x) / mag(1 - A * x2, s * x))
        case "hs": let s = sqrt(A) / q; return 10 * log10(A * A * mag(1 - A * x2, s * x) / mag(A - x2, s * x))
        case "lp": return -10 * log10(mag(1 - x2, x / q))
        case "hp": return 20 * log10(max(x2, 1e-9)) - 10 * log10(mag(1 - x2, x / q))
        default: return 0 }
    }
    // ISO 226:2003 equal-loudness contours
    static let isoF = [20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800, 1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500]
    static let isoA = [0.532, 0.506, 0.480, 0.455, 0.432, 0.409, 0.387, 0.367, 0.349, 0.330, 0.315, 0.301, 0.288, 0.276, 0.267, 0.259, 0.253, 0.250, 0.246, 0.244, 0.243, 0.243, 0.243, 0.242, 0.242, 0.245, 0.254, 0.271, 0.301]
    static let isoL = [-31.6, -27.2, -23.0, -19.1, -15.9, -13.0, -10.3, -8.1, -6.2, -4.5, -3.1, -2.0, -1.1, -0.4, 0.0, 0.3, 0.5, 0.0, -2.7, -4.1, -1.0, 1.7, 2.5, 1.2, -2.1, -7.1, -11.2, -10.7, -3.1]
    static let isoT = [78.5, 68.7, 59.5, 51.1, 44.0, 37.5, 31.5, 26.5, 22.1, 17.9, 14.4, 11.4, 8.6, 6.2, 4.4, 3.0, 2.2, 2.4, 3.5, 1.7, -1.3, -4.2, -6.0, -5.4, -1.5, 6.0, 12.6, 13.9, 12.3]
    static func contour(_ phon: Double, _ i: Int) -> Double {
        let a = isoA[i], A = 4.47e-3 * (pow(10, 0.025 * phon) - 1.15) + pow(0.4 * pow(10, (isoT[i] + isoL[i]) / 10 - 9), a)
        return 10 / a * log10(A) - isoL[i] + 94
    }
    /// what the ear loses when music mastered near 78 phon is played at `phon`, partially compensated
    static func loudness(phon: Double) -> [Double] {
        let p = max(35, min(78, phon)); let k = 17
        return isoF.indices.map { i in min(12, 0.6 * ((contour(p, i) - contour(p, k)) - (contour(78, i) - contour(78, k)))) }
    }
    static func interp(_ xs: [Double], _ ys: [Double], _ f: Double) -> Double { // log-frequency
        if f <= xs[0] { return ys[0] }; if f >= xs.last! { return ys.last! }
        var lo = 0, hi = xs.count - 1; while hi - lo > 1 { let m = (lo + hi) / 2; if xs[m] <= f { lo = m } else { hi = m } }
        let t = log(f / xs[lo]) / log(xs[hi] / xs[lo]); return ys[lo] + t * (ys[hi] - ys[lo])
    }
    static let roomF: [Double] = (0...60).map { 20 * pow(2, Double($0) / 6) } // 1/6 octave, 20 Hz – 20 kHz

    /// curve shared by both speakers: EQ + taste + equal-loudness
    static func common(_ s: Settings, phon: Double) -> (Double) -> Double {
        let loud = s.sound.loudness ? loudness(phon: phon) : nil, bands = s.sound.bands.filter { $0.g != 0 || $0.type == "lp" || $0.type == "hp" }
        let taste = s.tasteOn ? [Band(type: "ls", f: 110, q: 0.7, g: s.tasteBass), Band(f: 2600, q: 0.6, g: s.tasteMid), Band(type: "hs", f: 6500, q: 0.7, g: s.tasteTreble)].filter { $0.g != 0 } : []
        return { f in bands.reduce(0) { $0 + gain($1, f) } + taste.reduce(0) { $0 + gain($1, f) } + (loud.map { interp(isoF, $0, f) } ?? 0) }
    }
    static func share(_ s: Settings, external: Bool) -> (Double) -> Double {
        let own = own(s, external: external), r = role(s, external: external); return { r($0) + own($0) }
    }
    static func own(_ s: Settings, external: Bool) -> (Double) -> Double {
        let b = (external ? s.extBands : s.macBands).filter { $0.g != 0 }; return { f in b.reduce(0) { $0 + gain($1, f) } }
    }
    /// digital room the speaker's own EQ needs; the same amount is given back by the speaker's volume, so boosts do not hit the limiter
    static func boost(_ s: Settings, external: Bool) -> Double {
        let own = own(s, external: external), room = external && s.roomOn && s.roomB.count == roomF.count ? s.roomB : nil, g: (Double) -> Double = { f in own(f) + (room.map { interp(roomF, $0, f) } ?? 0) }; var top = 0.0; for i in 0..<60 { let hz: Double = 40 * pow(400.0, Double(i) / 59); top = max(top, g(hz)) }; return min(12, top * 0.85)
    }
    private static func role(_ s: Settings, external: Bool) -> (Double) -> Double {
        let lr = s.sound.crossover
        func lr4(_ type: String, _ f: Double) -> Double { 2 * gain(Band(type: type, f: lr, q: 0.7071), f) }
        switch (s.sound.role, external) {
        case (.blend, true): let boom = -4.0 // the desk usually adds some; a measured correction replaces this guess
            if s.roomOn && !s.roomB.isEmpty { return { _ in 0 } }
            return { gain(Band(type: "ls", f: 160, q: 0.7, g: boom), $0) + gain(Band(type: "hs", f: 1500, q: 0.6, g: -4), $0) }
        case (.blend, false): return { gain(Band(type: "hp", f: 70, q: 0.7), $0) }
        case (.sub, true): return { lr4("lp", $0) }
        case (.sub, false): return { lr4("hp", $0) }
        case (.ambience, true): return { gain(Band(type: "hp", f: 250, q: 0.7), $0) + gain(Band(type: "hs", f: 5000, q: 0.7, g: -6), $0) - 3 }
        case (.ambience, false): return { _ in 0 } }
    }
    static let fft = FFT(15)
    /// raised-cosine fade from 1 to 0 over n samples
    static func fade(_ i: Int, _ n: Int) -> Double { let x: Double = Double(i) / Double(n); return 0.5 + 0.5 * cos(Double.pi * x) }
    static let lock = NSLock()
    /// minimum-phase FIR from a magnitude curve (dB), through the real cepstrum. No pre-ringing, no added delay.
    static func minimumPhase(_ fs: Double, _ dB: (Double) -> Double) -> [Float] {
        let n = fft.n; var re = [Double](repeating: 0, count: n), im = re; let k = Foundation.log(10.0) / 20
        for i in 0...n / 2 { let v = max(-90, dB(max(8, Double(i) * fs / Double(n)))) * k; re[i] = v; if i > 0 && i < n / 2 { re[n - i] = v } }
        lock.lock(); defer { lock.unlock() }
        fft.run(&re, &im, inverse: true)
        for i in 1..<n / 2 { re[i] *= 2 }; for i in n / 2 + 1..<n { re[i] = 0 }; for i in 0..<n { im[i] = 0 }
        fft.run(&re, &im)
        for i in 0..<n { let m = exp(re[i]), p = im[i]; re[i] = m * cos(p); im[i] = m * sin(p) }
        fft.run(&re, &im, inverse: true)
        let L = Int(HJ_FIR), T = L / 4
        return (0..<L).map { i -> Float in let g: Double = i < L - T ? 1 : fade(i - (L - T), T); return Float(re[i] * g) }
    }
    /// FIRs for both speakers and the headroom they need
    static func filters(_ s: Settings, fs: Double, phon: Double) -> (a: [Float], b: [Float], headroomDB: Double) {
        let c = common(s, phon: phon), sa = share(s, external: false), sb = share(s, external: true)
        // keep average level constant while editing, so louder never passes for better
        var power: Double = 0; for i in 0..<40 { let hz: Double = 100 * pow(80.0, Double(i) / 39); power += pow(10.0, c(hz) / 10) }
        let mean: Double = 10 * log10(power / 40)
        var peak: Double = -200; for i in 0..<60 { let hz: Double = 35 * pow(450.0, Double(i) / 59); peak = max(peak, c(hz) - mean) }
        let ra = s.roomOn && s.roomA.count == roomF.count ? s.roomA : nil, rb = s.roomOn && s.roomB.count == roomF.count ? s.roomB : nil
        let a = minimumPhase(fs) { f in c(f) - mean + sa(f) + (ra.map { interp(roomF, $0, f) } ?? 0) }
        let b = minimumPhase(fs) { f in c(f) - mean + sb(f) + (rb.map { interp(roomF, $0, f) } ?? 0) }
        return (a, b, min(6, max(0, peak * 0.6)))
    }
}
