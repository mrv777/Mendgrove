import SwiftUI
import MendgroveCore

/// A hand-drawn, resolution independent view over the lake. All positions are relative
/// so the composition stays anchored on the right at different window widths.
struct Lake: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let night = scheme == .dark
        Canvas(opaque: true, rendersAsynchronously: false) { g, size in
            let w = size.width, h = size.height
            func c(_ day: Int, _ dark: Int) -> Color { Color(hex: night ? dark : day) }
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x*w, y: y*h) }
            let sky = [c(0xACDAD8,0x152949),c(0xffdfae,0x79577c),c(0xffc18f,0xe48e82)]
            let rect = CGRect(origin: .zero, size: size)
            g.fill(Path(rect), with: .linearGradient(Gradient(colors: sky), startPoint: p(0.5,0), endPoint: p(0.5,0.79)))
            let sun = p(0.746,0.378)
            let radius = h*0.173
            let disc = CGRect(x: sun.x-radius, y: sun.y-radius, width: radius*2, height: radius*2)
            g.fill(Path(rect), with: .radialGradient(Gradient(colors: [c(0xffefbd,0xffb899).opacity(0.78),c(0xffefbd,0xffb899).opacity(0)]), center: sun, startRadius: radius, endRadius: h*0.55))
            g.fill(Path(ellipseIn: disc), with: .color(c(0xfff7da,0xffefdb)))
            var rng = GardenRandom(state: 620)
            if night {
                for _ in 0..<43 {
                    let x = rng.next(), y = rng.next()*0.42, d = 0.7 + rng.next()*1.4
                    if (0.70...0.795).contains(x) { continue }
                    g.fill(Path(ellipseIn: CGRect(x: x*w, y: y*h, width: d, height: d)), with: .color(.white.opacity(0.55)))
                }
            }
            // Wisps of high cloud.
            for (x,y,l) in [(0.565,0.27,0.13),(0.95,0.17,0.15),(0.82,0.36,0.19),(0.50,0.14,0.07)] {
                let base = p(x,y)
                var cloud = Path()
                cloud.move(to: base)
                cloud.addCurve(to: p(x-l,y+0.04), control1: p(x-l*0.2,y-0.03), control2: p(x-l*0.3,y+0.009))
                cloud.addCurve(to: base, control1: p(x-l*0.33,y+0.022), control2: p(x-l*0.33,y+0.04))
                g.fill(cloud, with: .color(.white.opacity(night ? 0.075 : 0.3)))
            }
            func ridge(_ points: [(CGFloat,CGFloat)], _ top: Color, _ bottom: Color, _ rough: CGFloat = 0.012) {
                var path = Path()
                path.move(to: p(points[0].0,1.01))
                for i in points.indices {
                    let pt = points[i]
                    if i > 0 {
                        let prev = points[i-1]
                        let steps = Int(abs(pt.0-prev.0)*w/3)
                        for j in 0..<steps {
                            let t = CGFloat(j)/CGFloat(steps)
                            let noise = (rng.next()-0.5)*rough
                            path.addLine(to: p(prev.0+t*(pt.0-prev.0), prev.1+t*(pt.1-prev.1)+noise))
                        }
                    }
                    path.addLine(to: p(pt.0,pt.1))
                }
                path.addLine(to: p(points.last!.0,1.01)); path.closeSubpath()
                g.fill(path, with: .linearGradient(Gradient(colors: [top,bottom]), startPoint: p(0,0.22), endPoint: p(0,0.82)))
            }
            ridge([(0,0.51),(0.37,0.49),(0.46,0.3),(0.51,0.40),(0.57,0.31),(0.62,0.45),(0.65,0.41),(0.68,0.46),(0.699,0.45),(0.744,0.555),(0.784,0.48),(0.814,0.38),(0.84,0.405),(0.895,0.27),(1,0.44)], c(0xb8baba,0x705476), c(0xffdbb4,0xf4a08e), 0.022)
            ridge([(0,0.48),(0.4,0.4),(0.457,0.34),(0.49,0.33),(0.537,0.437),(0.591,0.49),(0.61,0.466),(0.68,0.563),(0.731,0.606),(0.782,0.522),(0.801,0.52),(0.868,0.426),(0.92,0.28),(1,0.13)], c(0x679fa0,0x374568), c(0xd0cfb3,0xca8f90),0.012)
            ridge([(0,0.7),(0.3,0.31),(0.43,0.392),(0.502,0.471),(0.56,0.51),(0.60,0.58),(0.657,0.625),(0.738,0.674),(0.795,0.628),(0.843,0.545),(0.89,0.506),(0.94,0.38),(1,0.29)], c(0x50868a,0x223959), c(0x96bca6,0x876b83), 0.01)
            let water = CGRect(x: 0, y: 0.678*h, width: w, height: 0.34*h)
            g.fill(Path(water), with: .linearGradient(Gradient(colors: [c(0xfce3b3,0xe8a191), c(0x79b8b6,0x427498)]), startPoint: p(0,0.67), endPoint: p(0.01,1)))
            g.fill(Path(water), with: .linearGradient(Gradient(colors: [c(0xffe5b2,0xecad9c).opacity(0), c(0xffe5b2,0xecad9c).opacity(0.9),c(0xffe5b2,0xecad9c).opacity(0)]), startPoint: p(0.611,0.99), endPoint: p(0.884,0.99)))
            for i in 0..<90 {
                let y = 0.68 + rng.next()*0.33
                let x = 0.746 + (rng.next()-0.5) * (i < 30 ? 0.071 : 0.39)
                let length = w * (0.003 + rng.next()*0.037)
                let opacity = i < 30 ? 0.58 : 0.23
                let line = CGRect(x: w*x - length*0.5, y: h*y, width: length, height: rng.next()*1.4+0.35)
                g.fill(Path(ellipseIn: line), with: .color(c(0xfffae3,0xffd9ba).opacity(opacity)))
            }
            func fir(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat, _ color: Color, _ detail: Int) {
                let height = height*h, center = x*w
                var tree = Path()
                let top = y*h-height
                tree.move(to: CGPoint(x: center, y: top))
                for side: CGFloat in [1,-1] {
                    let steps = side == 1 ? Array(1...detail) : Array((1...detail).reversed())
                    for j in steps {
                        let t = CGFloat(j) / CGFloat(detail)
                        let level = top+height*t*0.94
                        let length = height*(0.025+t*0.134)*(0.72+rng.next()*0.45)
                        let a = CGPoint(x: center+length*0.35*side, y: level-height*0.061)
                        let b = CGPoint(x: center+length*side, y: level+height*0.013)
                        let d = CGPoint(x: center+length*0.51*side, y: level)
                        for point in (side > 0 ? [a,b,d] : [d,b,a]) { tree.addLine(to: point) }
                    }
                    if side == 1 {
                        tree.addLine(to: CGPoint(x: center+height*0.016, y: y*h))
                        tree.addLine(to: CGPoint(x: center-height*0.016, y: y*h))
                    }
                }
                tree.closeSubpath()
                g.fill(tree, with: .color(color))
            }
            func cape(_ points: [(CGFloat,CGFloat)], _ color: Color, _ treeHeight: CGFloat, _ count: Int) {
                var line = Path()
                line.move(to: p(points[0].0,points[0].1))
                for pt in points.dropFirst() { line.addLine(to: p(pt.0,pt.1)) }
                line.addLine(to: p(points.last!.0, points[0].1)); line.closeSubpath()
                g.fill(line, with: .color(color))
                for _ in 0..<count {
                    let value = rng.next() * CGFloat(points.count-1)
                    let j = min(Int(value), points.count-2)
                    let f = value-CGFloat(j), a = points[j], b = points[j+1]
                    let x = a.0 + f*(b.0-a.0), y = a.1 + f*(b.1-a.1)
                    fir(x,y+0.008,treeHeight*(rng.next()*0.69+0.32)*(0.21+value/CGFloat(points.count)),color,6)
                }
            }
            cape([(0.688,0.751),(0.633,0.707),(0.589,0.689),(0.52,0.61),(0.44,0.53),(0.20,0.49)],c(0x5e9b91,0x344868),0.14,126)
            cape([(0.787,0.791),(0.82,0.75),(0.868,0.697),(0.91,0.648),(0.974,0.525),(1.02,0.515)],c(0x407c78,0x273b58),0.16,115)
            cape([(0.639,0.901),(0.571,0.829),(0.517,0.79),(0.468,0.73),(0.37,0.59),(0.1,0.77)],c(0x2f756c,0x233856),0.235,154)
            cape([(0.731,1.04),(0.812,0.956),(0.87,0.919),(0.904,0.84),(0.97,0.741),(1.02,0.63)],c(0x205e58,0x182f45),0.27,100)
            let front = c(0x154e49,0x102939)
            for (x,y,d) in [(0.875,1.02,0.28),(0.913,1.03,0.45),(0.944,1.04,0.62),(0.964,1.01,0.51),(0.989,1.055,0.88),(1.012,1.01,0.69)] {
                fir(x,y,d,front,14)
            }
            for (x,y,s) in [(0.614,0.233,0.035),(0.635,0.17,0.046),(0.654,0.249,0.028)] {
                let at = p(x,y), unit = h*s
                var bird = Path()
                bird.move(to: CGPoint(x: at.x-unit, y: at.y-unit*0.4))
                bird.addQuadCurve(to: at, control: CGPoint(x: at.x-unit*0.31, y: at.y-unit*0.43))
                bird.addQuadCurve(to: CGPoint(x: at.x+unit, y: at.y-unit*0.66), control: CGPoint(x: at.x+unit*0.19,y: at.y-unit*0.56))
                g.stroke(bird, with: .color(c(0x315e60,0xffecd7).opacity(0.79)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            }
            let mist = c(0xe1f3ef,0x213143)
            g.fill(Path(rect), with: .linearGradient(Gradient(stops: [
                .init(color: mist, location: 0), .init(color: mist, location: 0.263), .init(color: mist.opacity(0.94), location: 0.351),
                .init(color: mist.opacity(0.66), location: 0.43), .init(color: mist.opacity(0.14), location: 0.55), .init(color: mist.opacity(0), location: 0.663)
            ]), startPoint: p(0,0), endPoint: p(1,0)))
        }.accessibilityHidden(true)
    }
}
private struct GardenRandom {
    var state: UInt32
    mutating func next() -> CGFloat {
        state = 1664525 &* state &+ 1013904223
        return CGFloat(state)/CGFloat(UInt32.max)
    }
}
