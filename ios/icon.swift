// Draws the app icon.  usage: swift icon.swift Assets.xcassets/AppIcon.appiconset/icon.png
import AppKit
let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
let c = NSGraphicsContext.current!.cgContext
c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [CGColor(red: 0.96, green: 0.55, blue: 0.42, alpha: 1), CGColor(red: 0.80, green: 0.36, blue: 0.24, alpha: 1)] as CFArray, locations: nil)!, start: CGPoint(x: 512, y: 1024), end: CGPoint(x: 512, y: 0), options: [])
c.setStrokeColor(.white); c.setLineWidth(84); c.setLineCap(.round); c.setLineJoin(.round)
c.addLines(between: [CGPoint(x: 512, y: 790), CGPoint(x: 512, y: 400)]); c.strokePath()
c.addLines(between: [CGPoint(x: 352, y: 640), CGPoint(x: 512, y: 800), CGPoint(x: 672, y: 640)]); c.strokePath()
c.addLines(between: [CGPoint(x: 250, y: 420), CGPoint(x: 250, y: 240), CGPoint(x: 774, y: 240), CGPoint(x: 774, y: 420)]); c.strokePath()
try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
