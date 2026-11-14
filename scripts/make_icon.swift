// Erzeugt das App-Icon aus icon/spozfinder.png.
// Aufruf (aus dem Projektordner):
//   swift scripts/make_icon.swift icon/spozfinder.png /tmp/AppIcon.iconset Resources/AppIcon.png
//   iconutil -c icns /tmp/AppIcon.iconset -o Resources/AppIcon.icns
//
// - entfernt den weißen Hintergrund außerhalb des abgerundeten Quadrats (Flood-Fill vom Rand,
//   weiche Kanten durch "Herausrechnen" des Weiß), das weiße Innere des Vogels bleibt erhalten
// - setzt die Grafik ins macOS-Raster (824 px Fläche auf 1024 px) mit leichtem Schatten
import AppKit

let args = CommandLine.arguments
let src = URL(fileURLWithPath: args.count > 1 ? args[1] : "icon/spozfinder.png")
let iconset = URL(fileURLWithPath: args.count > 2 ? args[2] : "AppIcon.iconset")
let masterOut = args.count > 3 ? URL(fileURLWithPath: args[3]) : nil

// 1. Pixel laden (RGBA8)
guard let srcImg = NSImage(contentsOf: src), let cg = srcImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("Bild nicht lesbar: \(src.path)")
}
let w = cg.width, h = cg.height
var px = [UInt8](repeating: 0, count: w * h * 4)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

@inline(__always) func idx(_ x: Int, _ y: Int) -> Int { (y * w + x) * 4 }
func minChannel(_ i: Int) -> Int { Int(min(px[i], px[i + 1], px[i + 2])) }

// 2. Hintergrund per Flood-Fill vom Rand (nur fast-weiße Pixel)
let whiteThreshold = 236
var bg = [Bool](repeating: false, count: w * h)
var stack: [(Int, Int)] = []
for x in 0..<w { stack.append((x, 0)); stack.append((x, h - 1)) }
for y in 0..<h { stack.append((0, y)); stack.append((w - 1, y)) }
while let (x, y) = stack.popLast() {
    let p = y * w + x
    if bg[p] || minChannel(p * 4) < whiteThreshold { continue }
    bg[p] = true
    if x > 0 { stack.append((x - 1, y)) }
    if x < w - 1 { stack.append((x + 1, y)) }
    if y > 0 { stack.append((x, y - 1)) }
    if y < h - 1 { stack.append((x, y + 1)) }
}

// 3. Abstand zum Hintergrund (für Kanten-Band)
var dist = [Int](repeating: Int.max, count: w * h)
var queue: [Int] = []
for p in 0..<(w * h) where bg[p] { dist[p] = 0; queue.append(p) }
var head = 0
while head < queue.count {
    let p = queue[head]; head += 1
    let d = dist[p]
    if d >= 4 { continue }
    let x = p % w, y = p / w
    for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
        let q = ny * w + nx
        if dist[q] > d + 1 { dist[q] = d + 1; queue.append(q) }
    }
}

// 4. Hintergrund transparent, Kantenpixel: Weiß herausrechnen
for p in 0..<(w * h) {
    let i = p * 4
    if bg[p] { px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = 0; continue }
    guard dist[p] <= 3 else { continue }
    // Kante: Farbe = a*Vordergrund + (1-a)*Weiß. Vordergrund am Rand ist kräftig blau (Rot ≈ 0),
    // daher a ≈ 1 - min/255.
    let m = Double(minChannel(i)) / 255
    let a = max(0, min(1, (1 - m) / 0.97))
    if a < 0.02 { px[i] = 0; px[i + 1] = 0; px[i + 2] = 0; px[i + 3] = 0; continue }
    for k in 0..<3 {
        let c = Double(px[i + k]) / 255
        let fg = max(0, min(1, (c - (1 - a)) / a))
        px[i + k] = UInt8((fg * a * 255).rounded())   // vormultipliziert
    }
    px[i + 3] = UInt8((a * 255).rounded())
}

// 5. Begrenzungsrahmen der Grafik
var minX = w, minY = h, maxX = 0, maxY = 0
for y in 0..<h { for x in 0..<w where px[idx(x, y) + 3] > 8 {
    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
} }
let cleaned = ctx.makeImage()!.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))!

// 6. Ins macOS-Raster setzen
func render(_ size: Int) -> Data {
    let s = CGFloat(size)
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    let art = s * 824 / 1024
    let rect = CGRect(x: (s - art) / 2, y: (s - art) / 2 + s * 0.008, width: art, height: art)
    c.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                color: CGColor(gray: 0, alpha: 0.30))
    c.draw(cleaned, in: rect)
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
if let out = masterOut { try! render(1024).write(to: out) }
print("Icon erzeugt: \(iconset.path)")
