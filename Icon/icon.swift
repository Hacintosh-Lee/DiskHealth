import AppKit

// Renders a 1024×1024 app icon: white squircle, green life ring.
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let shape = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.25).cgColor)
NSColor.white.setFill()
shape.fill()
ctx.restoreGState()

NSGradient(colors: [NSColor(white: 1, alpha: 1), NSColor(white: 0.93, alpha: 1)])!.draw(in: shape, angle: -90)

let center = CGPoint(x: size / 2, y: size / 2)
let r: CGFloat = 250
let w: CGFloat = 78

let track = NSBezierPath()
track.appendArc(withCenter: center, radius: r, startAngle: 0, endAngle: 360)
track.lineWidth = w
NSColor(white: 0.88, alpha: 1).setStroke()
track.stroke()

let arc = NSBezierPath()
arc.appendArc(withCenter: center, radius: r, startAngle: 90, endAngle: 90 - 360 * 0.82, clockwise: true)
arc.lineWidth = w
arc.lineCapStyle = .round
NSColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1).setStroke()
arc.stroke()

img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
