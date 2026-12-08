// Renders the 1024px app icon: usage `swift make_icon.swift out.png`
import AppKit

let side = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let canvas = NSRect(x: 0, y: 0, width: side, height: side)
let tile = NSBezierPath(roundedRect: canvas.insetBy(dx: 100, dy: 100), xRadius: 185, yRadius: 185)  // macOS icon grid
NSGradient(colors: [NSColor(srgbRed: 0.18, green: 0.52, blue: 1.0, alpha: 1),
                    NSColor(srgbRed: 0.42, green: 0.24, blue: 0.93, alpha: 1)])!.draw(in: tile, angle: -90)

let config = NSImage.SymbolConfiguration(pointSize: 380, weight: .semibold)
    .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
let eye = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)!.withSymbolConfiguration(config)!
eye.draw(in: NSRect(x: canvas.midX - eye.size.width / 2, y: canvas.midY - eye.size.height / 2,
                    width: eye.size.width, height: eye.size.height))

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
