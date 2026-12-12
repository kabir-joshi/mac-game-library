import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
NSColor(calibratedRed: 0.17, green: 0.19, blue: 0.27, alpha: 1).setFill()
NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185).fill()

let pad = NSBezierPath()
pad.appendRoundedRect(NSRect(x: 230, y: 400, width: 564, height: 250), xRadius: 125, yRadius: 125)
pad.appendOval(in: NSRect(x: 215, y: 300, width: 230, height: 300))
pad.appendOval(in: NSRect(x: 579, y: 300, width: 230, height: 300))
NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
pad.fill()

let ink = NSColor(calibratedRed: 0.17, green: 0.19, blue: 0.27, alpha: 1)
ink.setFill()
NSBezierPath(roundedRect: NSRect(x: 305, y: 495, width: 130, height: 40), xRadius: 10, yRadius: 10).fill()
NSBezierPath(roundedRect: NSRect(x: 350, y: 450, width: 40, height: 130), xRadius: 10, yRadius: 10).fill()
NSColor(calibratedRed: 0.93, green: 0.42, blue: 0.30, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: 640, y: 530, width: 58, height: 58)).fill()
NSColor(calibratedRed: 0.28, green: 0.62, blue: 0.95, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: 580, y: 465, width: 58, height: 58)).fill()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
