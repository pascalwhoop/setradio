// Renders the SetRadio logo: a dark keycap with an ember glow and a white-hot play/pause glyph.
// Usage: swift scripts/make-icon.swift <out.png> [size]
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let S = CGFloat(Double(CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "1024") ?? 1024)
let k = S / 1024
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: a) }
let ember = c(229, 32, 46)

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)   // y down, like the design grid

func rr(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }
func lin(_ colors: [CGColor], _ locs: [CGFloat], _ a: CGPoint, _ b: CGPoint) {
    ctx.drawLinearGradient(CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!, start: a, end: b, options: [])
}
func rad(_ colors: [CGColor], _ locs: [CGFloat], _ p: CGPoint, _ r: CGFloat) {
    ctx.drawRadialGradient(CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!,
                           startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
}

// 1. Squircle background (macOS grid: 824 pt body, 100 pt margin).
let body = CGRect(x: 100*k, y: 100*k, width: 824*k, height: 824*k)
ctx.saveGState()
ctx.addPath(rr(body, 186*k)); ctx.clip()
lin([c(28, 18, 21), c(8, 5, 6)], [0, 1], CGPoint(x: 0, y: body.minY), CGPoint(x: 0, y: body.maxY))
// ember light spilling from below the key
rad([c(229, 32, 46, 0.55), c(229, 32, 46, 0.12), c(229, 32, 46, 0)], [0, 0.45, 1], CGPoint(x: 512*k, y: 760*k), 520*k)
// faint top sheen
rad([c(255, 255, 255, 0.07), c(255, 255, 255, 0)], [0, 1], CGPoint(x: 300*k, y: 160*k), 420*k)

// 2. Keycap: shadow, side, top face.
let side = CGRect(x: 232*k, y: 300*k, width: 560*k, height: 470*k)
let top = CGRect(x: 262*k, y: 290*k, width: 500*k, height: 420*k)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 34*k), blur: 60*k, color: c(0, 0, 0, 0.75))
ctx.addPath(rr(side, 92*k)); ctx.setFillColor(c(14, 10, 11)); ctx.fillPath()
ctx.restoreGState()
// red rim light on the lower edge of the key
ctx.saveGState(); ctx.addPath(rr(side, 92*k)); ctx.clip()
lin([c(14, 10, 11), c(22, 14, 16), c(120, 16, 26, 0.9)], [0, 0.7, 1], CGPoint(x: 0, y: side.minY), CGPoint(x: 0, y: side.maxY))
ctx.restoreGState()
ctx.saveGState(); ctx.addPath(rr(top, 78*k)); ctx.clip()
lin([c(46, 38, 41), c(24, 18, 20)], [0, 1], CGPoint(x: 0, y: top.minY), CGPoint(x: 0, y: top.maxY))
rad([c(255, 255, 255, 0.10), c(255, 255, 255, 0)], [0, 1], CGPoint(x: 400*k, y: 300*k), 340*k)
ctx.restoreGState()
ctx.addPath(rr(top.insetBy(dx: 1.5*k, dy: 1.5*k), 77*k)); ctx.setStrokeColor(c(255, 255, 255, 0.13)); ctx.setLineWidth(3*k); ctx.strokePath()

// 3. Glyph ▶❙❙ with an ember glow.
func glyph() {
    let t = CGMutablePath()
    t.move(to: CGPoint(x: 368*k, y: 432*k)); t.addLine(to: CGPoint(x: 368*k, y: 580*k)); t.addLine(to: CGPoint(x: 492*k, y: 506*k)); t.closeSubpath()
    ctx.addPath(t)
    ctx.addPath(rr(CGRect(x: 540*k, y: 436*k, width: 34*k, height: 140*k), 10*k))
    ctx.addPath(rr(CGRect(x: 604*k, y: 436*k, width: 34*k, height: 140*k), 10*k))
}
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 70*k, color: c(229, 32, 46, 0.95)); glyph(); ctx.setFillColor(c(255, 236, 236)); ctx.fillPath()
ctx.restoreGState()
glyph(); ctx.setFillColor(c(255, 248, 246)); ctx.fillPath()

// 4. The LED: an ember point at the top of the key (where the player bubble meets it on the cover).
rad([c(255, 220, 220, 1), ember, c(229, 32, 46, 0)], [0, 0.18, 1], CGPoint(x: 512*k, y: 290*k), 70*k)
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
