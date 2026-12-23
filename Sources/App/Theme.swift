import SwiftUI

/// One colour per speaker, used for that speaker everywhere: spectrum, desk, meters.
enum T {
    static let mac = Color(red: 0.49, green: 0.86, blue: 0.80), ext = Color(red: 1.0, green: 0.62, blue: 0.36)
    static let bg = Color(red: 0.075, green: 0.078, blue: 0.086), card = Color(red: 0.115, green: 0.119, blue: 0.130), raised = Color(red: 0.165, green: 0.170, blue: 0.185)
    static let ink = Color(white: 0.94), dim = Color(white: 0.62), faint = Color(white: 0.36), line = Color(white: 1, opacity: 0.07)
}
struct Card<C: View>: View { var pad = 14.0; @ViewBuilder var content: C
    var body: some View { content.padding(pad).background(T.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous)) }
}
struct Pill: ButtonStyle { var on = false, tint = T.ink
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 12, weight: .medium)).foregroundStyle(on ? T.bg : T.ink).padding(.horizontal, 12).padding(.vertical, 6)
            .background(on ? AnyShapeStyle(tint) : AnyShapeStyle(T.raised), in: Capsule()).opacity(c.isPressed ? 0.7 : 1).contentShape(Capsule())
    }
}
/// 270° dial. Drag up or down, double-click for zero.
struct Dial: View {
    let title: String, help: String; @Binding var value: Double; var range = 0.0...1.0, home = 0.0, tint = T.ink, format: (Double) -> String = { "\(Int(($0 * 100).rounded()))" }
    @State private var start: Double?; @State private var hover = false
    var t: Double { (value - range.lowerBound) / (range.upperBound - range.lowerBound) }
    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Circle().fill(T.raised).padding(7)
                arc(0, 1).stroke(T.line.opacity(1.6), style: .init(lineWidth: 3.5, lineCap: .round))
                if t > 0.004 { arc(0, t).stroke(tint, style: .init(lineWidth: 3.5, lineCap: .round)) }
                Capsule().fill(t > 0.004 ? tint : T.faint).frame(width: 2.5, height: 9).offset(y: -14).rotationEffect(.degrees(-135 + 270 * t))
                Text(format(value)).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(t > 0.004 ? T.ink : T.faint)
            }.frame(width: 54, height: 54)
            Text(title).font(.system(size: 11.5)).foregroundStyle(hover ? T.ink : T.dim).lineLimit(1).fixedSize()
        }
        .frame(maxWidth: .infinity).contentShape(Rectangle()).onHover { hover = $0 }.help(help)
        .gesture(DragGesture(minimumDistance: 1).onChanged { g in
            let s: Double = start ?? value, travel = Double(g.translation.width - g.translation.height), span: Double = range.upperBound - range.lowerBound; start = s
            value = min(range.upperBound, max(range.lowerBound, s + travel / 150 * span))
        }.onEnded { _ in start = nil })
        .simultaneousGesture(TapGesture(count: 2).onEnded { withAnimation(.snappy) { value = home } })
        .accessibilityElement().accessibilityLabel(title).accessibilityHint(help).accessibilityValue(format(value))
        .accessibilityAdjustableAction { d in let s = (range.upperBound - range.lowerBound) / 20; value = min(range.upperBound, max(range.lowerBound, value + (d == .increment ? s : -s))) }
    }
    func arc(_ a: Double, _ b: Double) -> some Shape { Circle().inset(by: 2).trim(from: a * 0.75, to: b * 0.75).rotation(.degrees(135)) }
}
