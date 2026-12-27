// Draw the Finder document at every native iconset scale. No image files or
// fonts are needed beyond the app icon's own white heartleaf artwork.
import CoreGraphics
import Foundation
import ImageIO

private let rgb = CGColorSpace(name:CGColorSpace.sRGB)!
private func ink(_ hex:Int, _ alpha:CGFloat = 1) -> CGColor {
    CGColor(colorSpace:rgb, components:[
        CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255,
        CGFloat(hex & 255) / 255, alpha
    ])!
}

// The Icon Composer layer uses an absolute move and a series of cubic
// curves. Read the shared outline so the two Finder icons stay in sync.
private func leaf(_ file:URL) throws -> CGPath {
    let svg = try String(contentsOf:file, encoding:.utf8)
    guard let start = svg.range(of:" d=\""), let end = svg[start.upperBound...].firstIndex(of:"\"") else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let scanner = Scanner(string:String(svg[start.upperBound..<end]))
    func point() throws -> CGPoint {
        guard let x = scanner.scanDouble(), let y = scanner.scanDouble() else { throw CocoaError(.fileReadCorruptFile) }
        return CGPoint(x:x,y:y)
    }
    let result = CGMutablePath()
    guard scanner.scanString("M") != nil else { throw CocoaError(.fileReadCorruptFile) }
    result.move(to:try point())
    while scanner.scanString("C") != nil {
        let a = try point(), b = try point()
        result.addCurve(to:try point(), control1:a, control2:b)
    }
    guard scanner.scanString("Z") != nil, scanner.isAtEnd, !result.isEmpty else {
        throw CocoaError(.fileReadCorruptFile)
    }
    result.closeSubpath()
    return result
}

private func document(_ size:Int, leaf:CGPath) throws -> CGImage {
    guard let g = CGContext(data:nil, width:size, height:size, bitsPerComponent:8, bytesPerRow:size*4,
                            space:rgb, bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let scale = CGFloat(size) / 1024
    g.translateBy(x:0,y:CGFloat(size))
    g.scaleBy(x:scale,y:-scale)
    let small = size <= 32
    let left:CGFloat = small ? 128 : 184, right = 1024 - left, top:CGFloat = 64, bottom:CGFloat = 944
    let corner:CGFloat = small ? 64 : 51, fold:CGFloat = small ? 156 : 196
    func fill(_ shape:CGPath, _ color:CGColor) {
        g.addPath(shape); g.setFillColor(color); g.fillPath()
    }
    func gradient(_ colors:[CGColor], _ from:CGPoint, _ to:CGPoint) {
        let shades = CGGradient(colorsSpace:rgb,colors:colors as CFArray,locations:nil)!
        g.drawLinearGradient(shades,start:from,end:to,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
    }
    let page = CGMutablePath()
    page.move(to:CGPoint(x:left+corner,y:top))
    page.addLine(to:CGPoint(x:right-fold,y:top))
    page.addQuadCurve(to:CGPoint(x:right-fold+23,y:top+10),control:CGPoint(x:right-fold+14,y:top))
    page.addLine(to:CGPoint(x:right-10,y:top+fold-23))
    page.addQuadCurve(to:CGPoint(x:right,y:top+fold),control:CGPoint(x:right,y:top+fold-14))
    page.addLine(to:CGPoint(x:right,y:bottom-corner))
    page.addQuadCurve(to:CGPoint(x:right-corner,y:bottom),control:CGPoint(x:right,y:bottom))
    page.addLine(to:CGPoint(x:left+corner,y:bottom))
    page.addQuadCurve(to:CGPoint(x:left,y:bottom-corner),control:CGPoint(x:left,y:bottom))
    page.addLine(to:CGPoint(x:left,y:top+corner))
    page.addQuadCurve(to:CGPoint(x:left+corner,y:top),control:CGPoint(x:left,y:top))
    page.closeSubpath()
    g.saveGState()
    g.setShadow(offset:CGSize(width:0,height:-15 * scale),blur:max(0.8,22 * scale),color:ink(0x0d2726,0.32))
    fill(page,ink(0xffffff))
    g.restoreGState()
    g.saveGState()
    g.addPath(page); g.clip()
    // The paper stays white until it meets the mist, keeping large sizes compact.
    gradient([ink(0xffffff),ink(0xe2f6ef)],CGPoint(x:0,y:520),CGPoint(x:0,y:820))

    // A quiet lake on the lower edge distinguishes the backup from the app.
    func ridge(_ base:CGFloat, _ first:CGPoint, _ second:CGPoint, _ end:CGFloat, _ color:Int) {
        let path = CGMutablePath()
        path.move(to:CGPoint(x:left,y:base))
        path.addCurve(to:CGPoint(x:right,y:end),control1:first,control2:second)
        path.addLine(to:CGPoint(x:right,y:bottom)); path.addLine(to:CGPoint(x:left,y:bottom))
        path.closeSubpath()
        fill(path,ink(color))
    }
    ridge(706,CGPoint(x:350,y:546),CGPoint(x:558,y:850),635,0xaddfd3)
    ridge(small ? 755 : 655,CGPoint(x:380,y:700),CGPoint(x:424,y:818),711,0x72c5b5)
    ridge(776,CGPoint(x:465,y:807),CGPoint(x:712,y:647),680,0x36978e)
    if !small {
        func fir(_ x:CGFloat, _ y:CGFloat, _ height:CGFloat, _ color:Int) {
            let path = CGMutablePath()
            path.move(to:CGPoint(x:x,y:y-height))
            for side:CGFloat in [1,-1] {
                for i in side > 0 ? [1,2,3,4,5] : [5,4,3,2,1] {
                    let ratio = CGFloat(i) / 5
                    let p = CGPoint(x:x+side*height*(0.038+ratio*0.165),y:y-height*(0.89-ratio*0.89))
                    let inner = CGPoint(x:x+side*height*ratio*0.084,y:p.y-height*0.043)
                    if side > 0 { path.addLine(to:p); path.addLine(to:inner) }
                    else { path.addLine(to:inner); path.addLine(to:p) }
                }
            }
            path.closeSubpath()
            fill(path,ink(color))
        }
        if size >= 128 {
            // Root each fir on the curved shore, with the tallest trees at the edges.
            for i in 0...59 {
                let t = CGFloat(i) / 59, u = 1 - t
                let x = u*u*u*left + 3*u*u*t*465 + 3*u*t*t*712 + t*t*t*right
                let y = u*u*u*776 + 3*u*u*t*807 + 3*u*t*t*647 + t*t*t*680
                let height = CGFloat(40 + ((i * i * 43 + i * 17) % 58)) * (0.5 + abs(t - 0.45))
                fir(x,y+8,height,0x36978e)
            }
        }
        // The water starts at the horizon, without covering the trees above it.
        g.saveGState()
        g.clip(to:CGRect(x:left,y:783,width:right-left,height:bottom-783))
        gradient([ink(0x9cdcd3),ink(0x52b6ae)],CGPoint(x:0,y:783),CGPoint(x:0,y:bottom))
        g.restoreGState()
    }
    if !small {
        g.setStrokeColor(ink(0xffffff,0.65))
        g.setLineCap(.round); g.setLineWidth(7)
        for (x,y,w) in [(353,813,137),(542,829,63),(313,837,91),(424,863,108),(564,806,40)] {
            g.move(to:CGPoint(x:x,y:y)); g.addLine(to:CGPoint(x:x+w,y:y)); g.strokePath()
        }
    }
    ridge(811,CGPoint(x:368,y:834),CGPoint(x:409,y:963),small ? 842 : 974,0x207e78)
    ridge(998,CGPoint(x:550,y:982),CGPoint(x:627,y:808),small ? 772 : 767,0x125750)

    // Rolled fold, with a soft crease rather than a heavy outline.
    let flap = CGMutablePath()
    flap.move(to:CGPoint(x:right-fold,y:top))
    flap.addLine(to:CGPoint(x:right-fold,y:top+fold-corner))
    flap.addQuadCurve(to:CGPoint(x:right-fold+corner,y:top+fold),control:CGPoint(x:right-fold,y:top+fold))
    flap.addLine(to:CGPoint(x:right,y:top+fold))
    flap.addLine(to:CGPoint(x:right,y:top)); flap.closeSubpath()
    g.saveGState()
    g.setShadow(offset:CGSize(width:-4*scale,height:-9*scale),blur:14*scale,color:ink(0x123e47,0.23))
    fill(flap,ink(0xd0dfdf))
    g.restoreGState()
    g.saveGState(); g.addPath(flap); g.clip()
    gradient([ink(0xb4cdcf),ink(0xeaf2f1)],CGPoint(x:right-fold+36,y:top+fold-38),CGPoint(x:right-fold/2,y:top+fold/2))
    g.restoreGState()

    let mark:CGFloat = small ? 512 : 374
    g.translateBy(x:512-mark/2,y:(small ? 480 : 462)-mark/2)
    g.scaleBy(x:mark/1000,y:mark/1000)
    g.addPath(leaf); g.clip()
    gradient([ink(0x29b88c),ink(0x007b70),ink(0x005263)],CGPoint(x:800,y:45),CGPoint(x:232,y:890))
    g.restoreGState()
    g.addPath(page)
    g.setStrokeColor(ink(0x132a37,small ? 0.26 : 0.15))
    g.setLineWidth(max(1.5,0.65/scale)); g.strokePath()
    guard let image = g.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    return image
}

private func write(_ image:CGImage, _ file:URL) throws {
    guard let output = CGImageDestinationCreateWithURL(file as CFURL,"public.png" as CFString,1,nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(output,image,nil)
    guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
}

guard CommandLine.arguments.count == 3 else {
    fatalError("Usage: DocumentIcon.swift Heartleaf.svg MendgroveLibrary.iconset")
}
let folder = URL(fileURLWithPath:CommandLine.arguments[2], isDirectory:true)
let mark = try leaf(URL(fileURLWithPath:CommandLine.arguments[1]))
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
for side in [16,32,128,256,512] {
    for factor in [1,2] {
        let name = "icon_\(side)x\(side)" + (factor == 2 ? "@2x" : "") + ".png"
        try write(document(side*factor,leaf:mark),folder.appendingPathComponent(name))
    }
}
