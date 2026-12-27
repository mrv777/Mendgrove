import SwiftUI
import Charts
import MendgroveCore

/// Keep the pointer clear of the card at both ends of the plot. In narrow
/// columns the card contracts into the opposite half of the chart.
struct InspectionLayout: Equatable {
    var left:CGFloat
    var width:CGFloat

    init(plot:CGRect,leading:Bool,paired:Bool) {
        let edge = min(5,max(0,plot.width/16))
        let gap = min(13,max(0,plot.width/12))
        width = max(0,min(paired ? 228:204,plot.width/2-edge-gap))
        left = leading ? plot.minX+edge : plot.maxX-edge-width
    }

    static func slot(at point:CGPoint,in bounds:CGRect,days:Int) -> Int? {
        guard days > 0, bounds.width > 0,bounds.height > 0,bounds.contains(point) else { return nil }
        return min(days-1,max(0,Int((point.x-bounds.minX)/bounds.width * CGFloat(days))))
    }
}

#if DEBUG
extension EnvironmentValues {
    /// Normalized coordinates used by the fictional-data layout review.
    @Entry var chartProbe:CGPoint? = nil
    @Entry var chartObserver:ChartObserver? = nil
}
#endif

struct InspectionSeries {
    let trend:Trend
    let name:String
    let tint:Color
    var diamond = false
}

private struct ReadingHit:Identifiable {
    let row:Record
    let series:InspectionSeries
    let position:CGPoint
    var id:UUID { row.id }

    static func at(_ location:CGPoint,in bounds:CGRect,series:[InspectionSeries],proxy:ChartProxy) -> [ReadingHit] {
        guard bounds.contains(location),
              let date:Date = proxy.value(atX:location.x-bounds.minX) else { return [] }
        return series.compactMap { line in
            guard let row = line.trend.nearest(date),let value = row.reading?.value,
                  let x = proxy.position(forX:row.date),let y = proxy.position(forY:value) else { return nil }
            return Self(row:row,series:line,position:CGPoint(x:x+bounds.minX,y:y+bounds.minY))
        }
    }

    func distance(to touch:CGPoint) -> CGFloat {
        hypot(position.x-touch.x,position.y-touch.y)
    }
}

/// Only the lightweight overlay updates while scrubbing. Look up the original
/// point in O(log n), including points omitted by drawing downsampling.
struct ChartInspection:View {
    let proxy:ChartProxy
    let series:[InspectionSeries]
    let open:(Record)->Void

    @State private var location:CGPoint?
    #if DEBUG
    @Environment(\.chartProbe) private var review
    @Environment(\.chartObserver) private var observer
    #endif

    private func pointer(in plot:CGRect) -> CGPoint? {
        #if DEBUG
        if let review {
            return CGPoint(x:plot.minX+review.x*plot.width,y:plot.minY+review.y*plot.height)
        }
        #endif
        return location
    }

    var body:some View {
        GeometryReader { geometry in
            if let anchor = proxy.plotFrame {
                let plot = geometry[anchor]
                let handle: (HoverPhase) -> Void = { phase in
                    switch phase {
                    case .active(let point): location = plot.contains(point) ? point : nil
                    case .ended: location = nil
                    }
                }
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover(perform:handle)
                    #if DEBUG
                    .onChange(of:plot,initial:true) { _,area in
                        observer?.plot = area
                        observer?.handle = handle
                    }
                    #endif
                    .onTapGesture(coordinateSpace:.local) { point in
                        let hits = ReadingHit.at(point,in:plot,series:series,proxy:proxy)
                        if let hit = hits.min(by:{ $0.distance(to:point) < $1.distance(to:point) }) {
                            location = nil
                            open(hit.row)
                        }
                    }
                if let point = pointer(in:plot) {
                    let hits = ReadingHit.at(point,in:plot,series:series,proxy:proxy)
                    if let active = hits.min(by:{ $0.distance(to:point) < $1.distance(to:point) }) {
                        let frame = InspectionLayout(plot:plot,leading:point.x > plot.midX,paired:hits.count > 1)
                        marks(hits,plot:plot,active:active.id)
                            .allowsHitTesting(false)
                        if frame.width >= 112 {
                            ReadoutCard(hits:hits,active:active.id,width:frame.width)
                                .offset(x:frame.left,y:plot.minY+4)
                                .allowsHitTesting(false)
                                #if DEBUG
                                .onChange(of:active.id,initial:true) { _,id in
                                    observer?.shown = id
                                    observer?.onLeft = frame.left < plot.midX
                                }
                                .onDisappear { observer?.shown = nil }
                                #endif
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
        .transaction { $0.animation = nil }
    }

    private func marks(_ hits:[ReadingHit],plot:CGRect,active:UUID) -> some View {
        ForEach(hits) { hit in
            let p = hit.position
            let tint = hit.row.reading?.status.flagged == true && hits.count == 1 ? Palette.orange : hit.series.tint
            let size:CGFloat = hit.id == active ? 10:8
            Path { path in
                path.move(to:CGPoint(x:p.x,y:plot.minY))
                path.addLine(to:CGPoint(x:p.x,y:plot.maxY))
            }.stroke(tint.opacity(0.45),style:StrokeStyle(lineWidth:1.1,dash:[4,3]))
            RoundedRectangle(cornerRadius:hit.series.diamond ? 1.4:size/2)
                .fill(tint)
                .overlay(RoundedRectangle(cornerRadius:hit.series.diamond ? 1.4:size/2).stroke(Palette.panel,lineWidth:2))
                .frame(width:size,height:size)
                .rotationEffect(.degrees(hit.series.diamond ? 45:0))
                .shadow(color:tint.opacity(0.26),radius:3,y:1)
                .position(p)
        }
    }
}

private struct ReadoutCard:View {
    let hits:[ReadingHit]
    let active:UUID
    let width:CGFloat
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            if hits.count == 1,let hit = hits.first,let reading = hit.row.reading {
                Text(hit.row.inspectionTime).font(.system(size:11.5,weight:.medium)).foregroundStyle(Palette.text)
                Text(reading.label(for:hit.row.title)).font(.rounded(18,.bold))
                if let range = reading.rangeText {
                    Text("\(reading.status.rawValue) · \(range)")
                        .font(.system(size:11.5,weight:.semibold)).foregroundStyle(reading.status.tint)
                }
                Label("Click to open reading",systemImage:"arrow.up.right")
                    .font(.system(size:11,weight:.medium)).foregroundStyle(Palette.text)
            } else {
                ForEach(hits) { hit in
                    if hit.id != hits.first?.id { Divider() }
                    HStack(spacing:5) {
                        Image(systemName:hit.series.diamond ? "diamond.fill":"circle.fill")
                            .font(.system(size:8)).foregroundStyle(hit.series.tint)
                        Text(hit.series.name).font(.system(size:11,weight:.medium)).truncationMode(.middle)
                        Spacer(minLength:1)
                        Text(hit.row.reading?.label(for:hit.row.title,compact:true) ?? "—")
                            .font(.rounded(13,.bold)).layoutPriority(1)
                        if hit.id == active {
                            Image(systemName:"arrow.up.right").font(.system(size:9,weight:.bold)).foregroundStyle(hit.series.tint)
                        }
                    }
                    Text(hit.row.inspectionTime).font(.system(size:11)).foregroundStyle(Palette.text)
                }
                Text("Click to open nearest reading").font(.system(size:11,weight:.medium)).foregroundStyle(Palette.text)
            }
        }.frame(width:max(0,width-22),alignment:.leading)
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.76).foregroundStyle(Palette.ink)
        .padding(.horizontal,11).padding(.vertical,9)
        .background(Palette.panel,in:RoundedRectangle(cornerRadius:12,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(Color.primary.opacity(0.12)))
        .shadow(color:.black.opacity(0.13),radius:7,y:3)
    }
}

extension Record {
    var inspectionTime:String {
        dateOnly == true ? date.fullDay : date.fullDay + " · " + date.shortTime
    }
}
