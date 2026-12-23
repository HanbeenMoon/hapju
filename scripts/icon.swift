// Draws the app icon: two wavefronts, one per speaker, meeting at one point. usage: icon.swift out.iconset
import AppKit
let out = CommandLine.arguments[1]; try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (pt, sc) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let n = pt * sc, r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r); let c = NSGraphicsContext.current!.cgContext; c.scaleBy(x: Double(n) / 1024, y: Double(n) / 1024)
    let box = CGRect(x: 100, y: 100, width: 824, height: 824), p = CGPath(roundedRect: box, cornerWidth: 186, cornerHeight: 186, transform: nil); c.addPath(p); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [CGColor(red: 0.17, green: 0.175, blue: 0.195, alpha: 1), CGColor(red: 0.07, green: 0.073, blue: 0.082, alpha: 1)] as CFArray, locations: [0, 1])!, start: .init(x: 0, y: 924), end: .init(x: 0, y: 100), options: [])
    let m = CGColor(red: 0.49, green: 0.86, blue: 0.80, alpha: 1), e = CGColor(red: 1, green: 0.62, blue: 0.36, alpha: 1), meet = CGPoint(x: 512, y: 512)
    for (o, col, s) in [(CGPoint(x: 232, y: 512), m, 0.0), (CGPoint(x: 792, y: 512), e, Double.pi)] { c.setStrokeColor(col); c.setFillColor(col); c.setLineCap(.round); c.fillEllipse(in: CGRect(x: o.x - 44, y: o.y - 44, width: 88, height: 88))
        for (i, r) in [118.0, 198, 280].enumerated() { c.setLineWidth(n <= 32 ? 44 : 34); c.setAlpha([1, 0.78, 0.55][i]); c.addArc(center: o, radius: r, startAngle: s - 0.72, endAngle: s + 0.72, clockwise: false); c.strokePath() }; c.setAlpha(1) }
    c.setFillColor(.white); c.fillEllipse(in: CGRect(x: meet.x - 30, y: meet.y - 30, width: 60, height: 60))
    NSGraphicsContext.restoreGraphicsState(); try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(sc == 2 ? "@2x" : "").png"))
}
