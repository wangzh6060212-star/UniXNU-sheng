import AppKit

// Draw a tablet and two slider tracks in an original, scalable icon.
let folder = URL(fileURLWithPath: "AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
func fill(_ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) {
    color.setFill()
    NSBezierPath(roundedRect: NSRect(x:x,y:y,width:w,height:h), xRadius:radius,yRadius:radius).fill()
}
for points in [16,32,128,256,512] {
    for scale in [1,2] {
        let side = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:side, pixelsHigh:side,
            bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false,
            colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        let k=CGFloat(side)/1024
        context.cgContext.scaleBy(x:k,y:k)
        let square = NSBezierPath(roundedRect:NSRect(x:94,y:94,width:836,height:836),xRadius:188,yRadius:188)
        let dark=NSColor(srgbRed:0.035,green:0.19,blue:0.63,alpha:1)
        let light=NSColor(srgbRed:0.09,green:0.79,blue:0.88,alpha:1)
        NSGradient(starting:dark,ending:light)!.draw(in:square,angle:65)
        let frame=NSBezierPath(roundedRect:NSRect(x:210,y:273,width:604,height:478),xRadius:83,yRadius:83)
        frame.lineWidth=42
        NSColor.white.setStroke()
        frame.stroke()
        let accent=NSColor(srgbRed:0.46,green:1,blue:0.91,alpha:1)
        for (x,y) in [(CGFloat(415),CGFloat(596)),(CGFloat(605),CGFloat(437))] {
            fill(NSColor.white.withAlphaComponent(0.58),305,y-17,414,34,17)
            fill(NSColor.white,305,y-17,x-305,34,17)
            fill(dark.withAlphaComponent(0.38),x-62,y-68,124,124,62)
            fill(y>500 ? NSColor.white : accent,x-57,y-57,114,114,57)
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let name = "icon_\(points)x\(points)\(suffix).png"
        try rep.representation(using: .png, properties: [:])!.write(to:folder.appendingPathComponent(name))
    }
}
