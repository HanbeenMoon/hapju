import Accelerate
import SwiftUI

/// turns the engine's visualiser ring into smooth log-frequency curves
final class Spectrum {
    static let bins = 110, n = 8192
    static let freqs: [Double] = (0..<bins).map { 25 * pow(18000 / 25, Double($0) / Double(bins - 1)) }
    private let setup = vDSP_create_fftsetup(13, FFTRadix(kFFTRadix2))!, win = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
    private var buf = [[Float]](repeating: [Float](repeating: 0, count: n), count: 5)
    private(set) var a = [Double](repeating: -90, count: bins)
    private(set) var b = [Double](repeating: -90, count: bins)
    func update(_ e: OpaquePointer?, _ fs: Double) {
        guard let e else { for i in 0..<Self.bins { a[i] = max(-90, a[i] - 3); b[i] = max(-90, b[i] - 3) }; return }
        buf.withUnsafeMutableBufferPointer { p in hj_viz(e, Int32(Self.n), &p[0], &p[1], &p[2], &p[3], &p[4]) }
        fold(buf[1], fs, &a); fold(buf[2], fs, &b)
    }
    private func fold(_ x: [Float], _ fs: Double, _ out: inout [Double]) {
        let N = Self.n; var re = vDSP.multiply(x, win), im = [Float](repeating: 0, count: N)
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!); vDSP_fft_zip(setup, &z, 1, 13, FFTDirection(FFT_FORWARD)) } }
        for k in 0..<Self.bins { let f = Self.freqs[k], c = f * Double(N) / fs, lo = Int(c * 0.94), hi = min(N / 2 - 1, Int(c * 1.06)); var s: Float = 0
            func pw(_ j: Int) -> Float { re[j] * re[j] + im[j] * im[j] }
            if hi - lo < 2 { let j = max(1, Int(c)), t = Float(c - Double(Int(c))); s = pw(j) * (1 - t) + pw(j + 1) * t } else { for j in lo...hi { s = max(s, pw(j)) } }
            let dB = 10 * log10(Double(s) / Double(N * N) * 16 + 1e-9) + 3 * log2(f / 1000) * 0.9 // tilt so music looks level
            out[k] = dB > out[k] ? out[k] + (dB - out[k]) * 0.55 : max(dB, out[k] - 1.3) }
    }
}

enum EQTarget: Hashable { case both, mac, ext }
struct EQView: View {
    @ObservedObject var c: Controller; @State private var target = EQTarget.both; @State private var pick: UUID?; @State private var hover: UUID?; @State private var spec = Spectrum(); @State private var from: Band?
    let span = 15.0
    var path: WritableKeyPath<Settings, [Band]> { switch target { case .both: \.sound.bands; case .mac: \.macBands; case .ext: \.extBands } }
    var bands: [Band] { c.s[keyPath: path] }
    var tint: Color { switch target { case .both: T.ink; case .mac: T.mac; case .ext: T.ext } }
    var extName: String { c.s.label.isEmpty ? L("외부", "External") : c.s.label }
    func tab(_ t: EQTarget, _ n: String, _ col: Color) -> some View { let on = target == t
        return Button { target = t; pick = nil } label: { HStack(spacing: 6) { if t != .both { Circle().fill(col).frame(width: 7, height: 7) }; Text(n).lineLimit(1) }.font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? T.ink : T.dim).padding(.horizontal, 12).frame(height: 26).background(on ? T.raised : .clear, in: Capsule()).contentShape(Capsule()) }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []) }
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) { tab(.both, L("둘 다", "Both"), T.ink); tab(.mac, c.macName, T.mac); tab(.ext, extName, T.ext); Spacer()
                if target == .ext { Button(L("우퍼처럼", "As a woofer")) { withAnimation(.snappy) { c.setWoofer(!c.s.woofer) } }.buttonStyle(Pill(on: c.s.woofer)).help(L("저음을 크게 맡기고 목소리는 맥북에 남겨요", "Hands it the bass and leaves voices to the MacBook")) }
                Button(L("평평하게", "Flatten")) { withAnimation(.snappy) { if target == .ext && c.s.woofer { c.setWoofer(false) }; c.s[keyPath: path] = Sound.flat; pick = nil } }.buttonStyle(Pill()) }
            GeometryReader { g in let w = g.size.width, h = g.size.height
                ZStack {
                    TimelineView(.animation(minimumInterval: 1 / 24, paused: !c.windowVisible)) { t in Canvas { x, s in _ = t.date; spec.update(c.duo.engine, c.duo.fs); draw(x, s) } }
                    ForEach(bands) { b in dot(b).position(x: px(b.f, w), y: py(max(-span + 1, min(span - 1, shown(b) + auto(b.f))), h)).gesture(drag(b, w, h)).simultaneousGesture(TapGesture(count: 2).onEnded { edit(b.id) { $0.g = 0 } })
                        .onHover { hover = $0 ? b.id : nil }.accessibilityLabel(L("이퀄라이저 \(hz(b.f))", "Equaliser \(hz(b.f))")).accessibilityValue(String(format: "%+.1f dB", b.g))
                        .accessibilityAdjustableAction { d in edit(b.id) { $0.g = max(-span + 3, min(span - 3, $0.g + (d == .increment ? 1 : -1))) } } }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            footer
        }
    }
    var footer: some View {
        HStack(spacing: 14) {
            if let b = bands.first(where: { $0.id == pick }) {
                Text(hz(b.f)).frame(width: 62, alignment: .leading)
                if b.type != "lp" && b.type != "hp" { Text(String(format: "%+.1f dB", b.g)).frame(width: 58, alignment: .leading) }
                Text(L("폭", "Width")).foregroundStyle(T.dim)
                Slider(value: Binding(get: { -log2(b.q) }, set: { v in edit(b.id) { $0.q = pow(2, -v) } }), in: -3...2).controlSize(.mini).frame(width: 110)
            } else { Text(target == .ext && c.s.woofer ? L("\(josa(extName, "이", "가")) 저음을 맡고 있어요. 점을 끌면 여기에 더해져요", "\(extName) carries the bass. Drag a point to add to it") : target == .both ? L("점을 끌어 소리를 바꿔요. 두 번 누르면 0으로 돌아가요", "Drag a point to shape the sound. Double-click to reset it") : L("\(target == .mac ? c.macName : extName)에만 적용돼요. 장면을 바꿔도 그대로예요", "Only for \(target == .mac ? c.macName : extName). Stays when you change scenes")).foregroundStyle(T.dim) }
            Spacer()
        }.font(.system(size: 12).monospacedDigit()).foregroundStyle(T.ink).frame(height: 26)
    }
    func hz(_ f: Double) -> String { f >= 1000 ? String(format: "%.1f kHz", f / 1000) : "\(Int(f.rounded())) Hz" }
    func px(_ f: Double, _ w: Double) -> Double { log(f / 25) / log(18000 / 25) * w }
    func fx(_ x: Double, _ w: Double) -> Double { 25 * pow(18000 / 25, x / w) }
    func py(_ dB: Double, _ h: Double) -> Double { h / 2 - dB / span * h / 2 }
    var auto: (Double) -> Double { target == .ext ? Tuning.woofer(c.s) : { _ in 0 } }
    func shown(_ b: Band) -> Double { b.type == "lp" || b.type == "hp" ? -3 : b.g }
    func edit(_ id: UUID, _ f: (inout Band) -> Void) { guard let i = bands.firstIndex(where: { $0.id == id }) else { return }; var s = c.s; f(&s[keyPath: path][i]); c.s = s }
    func dot(_ b: Band) -> some View { let on = pick == b.id || hover == b.id
        return Circle().fill(on ? T.ink : T.card).overlay(Circle().stroke(tint, lineWidth: 2)).frame(width: on ? 15 : 12, height: on ? 15 : 12).shadow(color: .black.opacity(0.5), radius: 3).padding(9).contentShape(Circle()) }
    func drag(_ b: Band, _ w: Double, _ h: Double) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { g in let s = from?.id == b.id ? from! : b; from = s; pick = b.id
            guard hypot(g.translation.width, g.translation.height) > 1 else { return }
            edit(b.id) { $0.f = max(25, min(18000, fx(px(s.f, w) + g.translation.width, w))); if b.type != "lp" && b.type != "hp" { $0.g = max(-12, min(12, s.g - g.translation.height / (h / 2) * span)) } } }.onEnded { _ in from = nil }
    }
    func draw(_ x: GraphicsContext, _ s: CGSize) {
        let w = s.width, h = s.height; x.fill(Path(CGRect(origin: .zero, size: s)), with: .color(T.bg))
        for f in [50.0, 100, 200, 500, 1000, 2000, 5000, 10000] { let X = px(f, w); x.stroke(Path { $0.move(to: .init(x: X, y: 0)); $0.addLine(to: .init(x: X, y: h)) }, with: .color(T.line), lineWidth: 1); x.draw(Text(f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))").font(.system(size: 9.5)).foregroundColor(T.faint), at: .init(x: X + 3, y: h - 9), anchor: .leading) }
        for d in [-12.0, -6, 0, 6, 12] { let Y = py(d, h); x.stroke(Path { $0.move(to: .init(x: 0, y: Y)); $0.addLine(to: .init(x: w, y: Y)) }, with: .color(d == 0 ? T.line.opacity(2) : T.line), lineWidth: 1); if d != 0 { x.draw(Text(String(format: "%+.0f", d)).font(.system(size: 9.5)).foregroundColor(T.faint), at: .init(x: 6, y: Y - 7), anchor: .leading) } }
        let heard = Tuning.heard(c.s), ear = spec.b.indices.map { spec.b[$0] + heard(Spectrum.freqs[$0]) }, mac = spec.a.map { $0 + c.s.macDB }
        for (v, col) in [(ear, T.ext), (mac, T.mac)] {
            var p = Path(); for i in v.indices { let pt = CGPoint(x: px(Spectrum.freqs[i], w), y: h - max(0, min(1, (v[i] + 78) / 72)) * h); if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) } }
            var f = p; f.addLine(to: .init(x: w, y: h)); f.addLine(to: .init(x: 0, y: h)); f.closeSubpath()
            x.fill(f, with: .linearGradient(Gradient(colors: [col.opacity(0.30), col.opacity(0.03)]), startPoint: .zero, endPoint: .init(x: 0, y: h))); x.stroke(p, with: .color(col.opacity(0.75)), lineWidth: 1.2) }
        var user = Path(), full = Path(); let base = Design.common(c.s, phon: c.phon), mine = bands, under = auto
        let tuned = target == .ext && c.s.roomOn && !c.s.roomB.isEmpty, sh: (Double) -> Double = target == .both ? { _ in 0 } : tuned ? { f in mine.reduce(under(f)) { $0 + Design.gain($1, f) } } : Design.share(c.s, external: target == .ext), com: (Double) -> Double = { f in base(f) + sh(f) }
        for i in 0...Int(w / 6) { let X = Double(i) * 6, f = fx(X, w), u = mine.reduce(under(f)) { $0 + Design.gain($1, f) }, a = CGPoint(x: X, y: py(u, h)), b = CGPoint(x: X, y: py(com(f), h)); if i == 0 { user.move(to: a); full.move(to: b) } else { user.addLine(to: a); full.addLine(to: b) } }
        x.stroke(full, with: .color(T.ink.opacity(0.35)), style: .init(lineWidth: 1.2, dash: [3, 4])); x.stroke(user, with: .color(tint), lineWidth: 2)
    }
}
