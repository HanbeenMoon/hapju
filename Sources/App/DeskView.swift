import SwiftUI

/// The desk from above. Dragging the speaker or yourself changes the real delay compensation.
struct DeskView: View {
    @ObservedObject var c: Controller; @State private var grab: Place?
    func scale(_ s: CGSize) -> Double { min(s.width / 1.9, s.height / 1.9) } // points per metre
    func at(_ p: Place, _ s: CGSize) -> CGPoint { .init(x: s.width / 2 + p.x * scale(s), y: s.height * 0.52 - p.y * scale(s)) }
    var body: some View {
        GeometryReader { g in let s = g.size, mac = Place(x: 0, y: 0)
            ZStack {
                TimelineView(.animation(minimumInterval: 1 / 24, paused: !c.running || !c.windowVisible)) { t in Canvas { x, _ in waves(x, s, t.date.timeIntervalSinceReferenceDate) } }
                RoundedRectangle(cornerRadius: 4).fill(T.mac.opacity(0.9)).frame(width: 62, height: 5).position(at(mac, s)).offset(y: -9)
                RoundedRectangle(cornerRadius: 5).stroke(T.mac.opacity(0.9), lineWidth: 1.5).frame(width: 62, height: 26).position(at(mac, s)).offset(y: 9)
                Image(systemName: "hifispeaker.fill").font(.system(size: 24)).foregroundStyle(c.present ? T.ext : T.faint).padding(10).contentShape(Rectangle()).position(at(c.s.speaker, s)).gesture(move(\.speaker, s, -0.3...0.95))
                    .accessibilityLabel(L("외부 스피커 위치", "External speaker position"))
                Image(systemName: "person.fill").font(.system(size: 22)).foregroundStyle(T.ink).padding(10).contentShape(Rectangle()).position(at(c.s.listener, s)).gesture(move(\.listener, s, -0.95 ... -0.25))
                    .accessibilityLabel(L("듣는 자리", "Listening position"))
                label(dist(mac, c.s.listener), T.mac).position(mid(mac, c.s.listener, s)).allowsHitTesting(false)
                label(dist(c.s.speaker, mac), T.ext).position(mid(c.s.speaker, mac, s)).allowsHitTesting(false)
            }
        }
    }
    func label(_ d: Double, _ col: Color) -> some View { Text("\(Int((d * 100).rounded())) cm").font(.system(size: 10.5, weight: .medium).monospacedDigit()).foregroundStyle(col).padding(.horizontal, 6).padding(.vertical, 2).background(T.card.opacity(0.9), in: Capsule()) }
    func dist(_ a: Place, _ b: Place) -> Double { hypot(a.x - b.x, a.y - b.y) }
    func mid(_ a: Place, _ b: Place, _ s: CGSize) -> CGPoint { let p = at(a, s), q = at(b, s); return .init(x: (p.x + q.x) / 2 + 40, y: (p.y + q.y) / 2) }
    func move(_ k: WritableKeyPath<Settings, Place>, _ s: CGSize, _ ys: ClosedRange<Double>) -> some Gesture {
        DragGesture(minimumDistance: 1).onChanged { g in let p = grab ?? c.s[keyPath: k]; grab = p; let u = scale(s); var n = c.s
            n[keyPath: k] = Place(x: max(-0.9, min(0.9, p.x + g.translation.width / u)), y: max(ys.lowerBound, min(ys.upperBound, p.y - g.translation.height / u))); n.seatOffsetMs = nil; c.s = n }.onEnded { _ in grab = nil }
    }
    /// wavefronts leave each speaker at the compensated moment and meet at the listener
    func waves(_ x: GraphicsContext, _ s: CGSize, _ t: Double) {
        guard c.running, let e = c.duo.engine else { return }; var m = HJMeters(); hj_meters(e, &m)
        let u = scale(s), v = 0.55, period = 1.1, L = c.s.listener
        for (p, col, peak) in [(Place(x: 0, y: 0), T.mac, m.peakA), (c.s.speaker, T.ext, m.peakB)] { let d = dist(p, L), o = at(p, s); let lev = Double(max(0, min(1, 1 + log10(max(peak, 1e-4)) / 2)))
            for k in 0..<3 { let r = ((t / period + Double(k)).truncatingRemainder(dividingBy: 3)) * period * v - (0.95 - d) + 0 ; guard r > 0.03, r < d + 0.02 else { continue }
                x.stroke(Path(ellipseIn: CGRect(x: o.x - r * u, y: o.y - r * u, width: 2 * r * u, height: 2 * r * u)), with: .color(col.opacity(0.55 * lev * (1 - 0.6 * r / d))), lineWidth: 1.5) } }
    }
}

struct SyncView: View {
    @ObservedObject var c: Controller
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: 26, weight: .semibold).monospacedDigit()).foregroundStyle(c.locked ? T.ink : T.faint).contentTransition(.numericText())
                Text(c.locked && !c.history.isEmpty ? L("ms 어긋남", "ms apart") : "").font(.system(size: 12)).foregroundStyle(T.dim)
                Spacer()
                Button(c.trouble == nil ? L("지금 확인", "Check now") : L("다시 맞추기", "Try again")) { if c.trouble == nil { c.verify() } else { c.resync() } }.buttonStyle(Pill()).disabled(!c.locked && c.trouble == nil).opacity(c.locked || c.trouble != nil ? 1 : 0.4)
            }
            Text(why).font(.system(size: 11.5)).foregroundStyle(T.dim).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if c.drift.count > 2 { Canvas { x, s in chart(x, s) }.frame(height: 34).accessibilityLabel(L("외부 스피커 지연 변화", "External speaker delay over time")) }
        }
    }
    var value: String { !c.running ? L("대기 중", "Idle") : c.trouble != nil ? L("확인 못 함", "Not checked") : !c.locked ? L("맞추는 중", "Aligning") : c.history.last.map { String(format: "%.2f", abs($0.err)) } ?? L("맞춤", "Aligned") }
    var why: String {
        if c.trouble == .silent { return L("\(josa(c.s.label, "이", "가")) 소리를 안 내는 것 같아요. 껐다 켜 보세요", "\(c.s.label) seems silent. Turn it off and on again") }
        if c.trouble != nil { return L("맥 마이크가 못 듣고 있어요. 마지막으로 맞춘 값을 써요", "The Mac's microphone cannot hear. Using the last known timing") }
        guard c.locked else { return L("소리가 나면 5초 안에 두 스피커의 시간을 맞춰요", "Aligns both speakers within seconds of playback") }
        let n = c.s.label, d = Int(abs(c.s.lagMs).rounded())
        return c.s.lagMs >= 0 ? L("\(josa(n, "이", "가")) \(d)ms 늦게 울려서 \(josa(c.macName, "이", "가")) 기다려 줘요", "\(n) runs \(d) ms late, so the \(c.macName) waits for it") : L("\(josa(c.macName, "이", "가")) \(d)ms 늦어서 \(josa(n, "이", "가")) 기다려 줘요", "The \(c.macName) runs \(d) ms late, so \(n) waits for it")
    }
    func chart(_ x: GraphicsContext, _ s: CGSize) {
        let v = c.drift, lo = v.map(\.lag).min()!, hi = max(v.map(\.lag).max()!, lo + 0.5), t0 = v[0].t, dt = max(1, v.last!.t.timeIntervalSince(t0)); var p = Path()
        for (i, q) in v.enumerated() { let pt = CGPoint(x: q.t.timeIntervalSince(t0) / dt * (s.width - 6) + 3, y: s.height - 4 - (q.lag - lo) / (hi - lo) * (s.height - 8)); if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }; x.fill(Path(ellipseIn: CGRect(x: pt.x - 2, y: pt.y - 2, width: 4, height: 4)), with: .color(T.ext)) }
        x.stroke(p, with: .color(T.ext.opacity(0.6)), lineWidth: 1.5)
    }
}
