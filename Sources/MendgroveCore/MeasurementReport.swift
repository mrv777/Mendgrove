import Foundation
import CoreGraphics

/// A print snapshot from one or two already filtered series. The writer never
/// needs the library, a document, contact information or free-text notes.
public struct MeasurementReport: Sendable {
    public static let tableLimit = 1_200
    private let personID: UUID
    private let name: String
    private let first: [Record]
    private let second: [Record]
    private let together: Bool
    private let sample: Bool
    private let date: Date

    public init(person: Person, rows: [Record], comparison: [Record] = [], together: Bool = false,
                sample: Bool = false, generated: Date = .now) {
        personID = person.id
        name = person.name.trim
        first = rows
        second = comparison
        self.together = together
        self.sample = sample
        self.date = generated
    }

    public func pdf(allReadings: Bool = false) throws -> Data {
        try Task.checkCancellation()
        var pages = [PlotSeries]()
        var seen = Set<UUID>()
        for group in [first, second] {
            let filtered = group.filter {
                $0.personID == personID && $0.deleted == nil && $0.kind == .measurement &&
                $0.reading != nil && seen.insert($0.id).inserted
            }
            if filtered.isEmpty { continue }
            let series = try PlotSeries(filtered)
            guard !pages.contains(where: { $0.key == series.key }) else {
                throw LibraryError.invalid("Choose two different measurements to compare.")
            }
            pages.append(series)
        }
        if pages.count == 2, let firstID = pages[0].key.documentID, let secondID = pages[1].key.documentID,
           firstID != secondID {
            // The file names and person’s other documents do not belong in this export.
            pages[0].linkedLabel = "Linked document A"
            pages[1].linkedLabel = "Linked document B"
        }
        guard !pages.isEmpty else { throw LibraryError.invalid("Choose a period with at least one reading.") }
        if allReadings && pages.reduce(0, { $0 + $1.rows.count }) > Self.tableLimit {
            throw LibraryError.invalid("A printed table holds up to 1,200 readings. Shorten the period, export CSV or print just the chart.")
        }
        let overlay = together && pages.count == 2 && !pages[0].key.unit.isEmpty &&
            pages[0].key.unit == pages[1].key.unit && pages.allSatisfy { !$0.trend.points.isEmpty }
        if overlay && pages[0].key.pressureCompanion == pages[1].key && pages[0].key.title == "diastolic blood pressure" {
            pages.swapAt(0, 1)
        }
        return try PlotWriter(name: name, generated: date, sample: sample)
            .render(pages, overlay: overlay, allReadings: allReadings)
    }
}

private struct PlotSeries {
    let key: MetricKey
    let rows: [Record]
    let trend: Trend
    let points: [Record]
    var title: String { rows[0].title }
    var linkedLabel: String?
    var source: String { rows[0].measurementSource(linkedLabel:linkedLabel) }
    init(_ values: [Record]) throws {
        guard let key = values.first?.metric,
              values.allSatisfy({ item in
                  guard let value = item.reading else { return false }
                  return item.metric == key && item.date.timeIntervalSince1970.isFinite &&
                    [value.low, value.high, value.value].compactMap({ $0 }).allSatisfy(Reading.isSupportedNumber) &&
                    (value.low ?? -.infinity) <= (value.high ?? .infinity)
              }) else {
            throw LibraryError.invalid("Review the measurement, unit, source and recorded limits before printing.")
        }
        self.key = key
        rows = values.sorted { $0.date == $1.date ? $0.updated > $1.updated : $0.date > $1.date }
        trend = Trend(rows: rows)
        points = trend.sampled(maxCount: 520)
    }
}

private final class PlotWriter {
    private static let ink = CGColor(srgbRed:0.08,green:0.15,blue:0.21,alpha:1)
    private static let text = CGColor(srgbRed:0.27,green:0.35,blue:0.41,alpha:1)
    private static let mint = CGColor(srgbRed:0.00,green:0.43,blue:0.38,alpha:1)
    private static let blue = CGColor(srgbRed:0.29,green:0.31,blue:0.68,alpha:1)
    private static let coral = CGColor(srgbRed:0.70,green:0.22,blue:0.23,alpha:1)
    private static let cloud = CGColor(srgbRed:0.957,green:0.968,blue:0.981,alpha:1)
    private static let band = CGColor(srgbRed:0.90,green:0.966,blue:0.937,alpha:1)
    private static let hair = CGColor(srgbRed:0.82,green:0.86,blue:0.88,alpha:1)
    private let name: String
    private let issued: String
    private let sample: Bool
    private let day = PlotWriter.format("MMM d, yyyy")
    private let minute = PlotWriter.format("MMM d, HH:mm")
    private let timestamp = PlotWriter.format("MMM d, yyyy   HH:mm:ss")
    private var number = 0
    private var total = 0
    private let bold = "HelveticaNeue-Bold"
    private let label = BriefFont(8.7, text, "HelveticaNeue-Bold", tracking: 0.3)
    private let detail = BriefFont(9.3, text)
    private let row = BriefFont(10.2, ink)
    private let value = BriefFont(10.4, ink, "HelveticaNeue-Bold")
    private let caption = BriefFont(9, mint, "HelveticaNeue-Bold", tracking: 0.45)
    private let foot = BriefFont(9.1, text)
    private var bounds: ClosedRange<Date> = .distantPast ... .distantFuture
    private var paired = false

    private static func format(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.calendar = Calendar(identifier:.gregorian)
        f.dateFormat = pattern
        return f
    }

    init(name: String, generated: Date, sample: Bool) {
        self.name = name
        issued = day.string(from:generated)
        self.sample = sample
    }

    func render(_ series: [PlotSeries], overlay: Bool, allReadings: Bool) throws -> Data {
        let data = NSMutableData()
        var letter = CGRect(x:0,y:0,width:612,height:792)
        let meta: [CFString:Any] = [kCGPDFContextCreator:"Mendgrove", kCGPDFContextTitle:"Measurement trends"]
        guard let consumer = CGDataConsumer(data:data),
              let pdf = CGContext(consumer:consumer,mediaBox:&letter,meta as CFDictionary) else {
            throw BriefFailure.unavailable
        }
        let graphs = overlay ? [series] : series.map { [$0] }
        paired = overlay && series[0].key.pressureCompanion == series[1].key
        let dates = series.flatMap { [$0.rows.first!.date,$0.rows.last!.date] }
        bounds = dates.min()!...dates.max()!
        var tables = [(PlotSeries,Range<Int>)]()
        if allReadings {
            for list in series {
                var start = 0, used:CGFloat = 0
                for (i,item) in list.rows.enumerated() {
                    try Task.checkCancellation()
                    let h = try tableRow(item,left:51).height
                    guard h <= 508 else { throw BriefFailure.invalidText }
                    if used+h > 508 {
                        tables.append((list,start..<i))
                        start = i
                        used = 0
                    }
                    used += h
                }
                tables.append((list,start..<list.rows.count))
            }
        }
        total = graphs.count + tables.count
        func page(_ draw:() throws -> Void) throws {
            try Task.checkCancellation()
            pdf.beginPDFPage(nil)
            defer { pdf.endPDFPage() }
            number += 1
            try draw()
        }
        do {
            for group in graphs {
                try page { try summary(pdf, group:group, allReadings:allReadings) }
            }
            for (list,positions) in tables {
                try page {
                    try header(pdf, title:"Reading history")
                    let y = try legend(pdf,list:list,idx:0,top:111,stats:false)
                    let top = max(170,y+8)
                    let items = list.rows[positions].map { (0,$0) }
                    text(pdf,"READINGS \(positions.lowerBound+1)–\(positions.upperBound) OF \(list.rows.count)",caption,42,top)
                    let shown = try table(pdf,items:items,idx:false,top:top+10,limit:735)
                    guard shown == items.count else { throw BriefFailure.invalidText }
                }
            }
            pdf.closePDF()
        } catch {
            pdf.closePDF()
            throw error
        }
        guard data.length > 0 && total == number else { throw BriefFailure.unavailable }
        return data as Data
    }

    // Coordinates below are measured from the upper left of US Letter.
    private func rect(_ pdf:CGContext,_ left:CGFloat,_ top:CGFloat,_ width:CGFloat,_ height:CGFloat,_ fill:CGColor, radius:CGFloat = 0) {
        let space = CGRect(x:left,y:792-top-height,width:width,height:height)
        pdf.setFillColor(fill)
        pdf.addPath(CGPath(roundedRect:space,cornerWidth:radius,cornerHeight:radius,transform:nil))
        pdf.fillPath()
    }
    private func line(_ pdf:CGContext,_ x:CGFloat,_ y:CGFloat,_ end:CGFloat,_ color:CGColor = hair, width:CGFloat = 0.6) {
        pdf.setStrokeColor(color)
        pdf.setLineWidth(width)
        pdf.move(to:CGPoint(x:x,y:792-y))
        pdf.addLine(to:CGPoint(x:end,y:792-y))
        pdf.strokePath()
    }
    private func text(_ pdf:CGContext,_ string:String,_ font:BriefFont,_ left:CGFloat,_ baseline:CGFloat, right:Bool = false) {
        let made = font.single(string)
        made.draw(in:pdf,left:right ? left-made.width : left,baseline:baseline)
    }
    private func cell(_ pdf:CGContext,_ string:String,_ font:BriefFont,_ x:CGFloat,_ baseline:CGFloat,_ width:CGFloat) throws {
        let made = font.single(string)
        if made.width <= width { made.draw(in:pdf,left:x,baseline:baseline); return }
        let small = BriefFont(8,Self.ink).single(string)
        guard small.width <= width else { throw BriefFailure.invalidText }
        small.draw(in:pdf,left:x,baseline:baseline)
    }
    private func wrapped(_ pdf:CGContext,_ string:String,x:CGFloat,top:CGFloat,width:CGFloat,
                         font:BriefFont, fallback:BriefFont, maxLines:Int) throws -> CGFloat {
        let clean = string.split(whereSeparator:\.isWhitespace).joined(separator:" ")
        var lines = try font.lines(clean,width:width)
        if lines.count > maxLines { lines = try fallback.lines(clean,width:width) }
        guard lines.count <= maxLines else { throw BriefFailure.invalidText }
        var y = top
        for item in lines {
            item.draw(in:pdf,left:x,baseline:y+item.baseline)
            y += item.height
        }
        return y
    }
    private func header(_ pdf:CGContext,title:String) throws {
        text(pdf,"Mendgrove",BriefFont(16,Self.ink,bold,tracking:-0.45),42,52)
        text(pdf,title,BriefFont(12,Self.mint,"HelveticaNeue-Medium"),112,52)
        if sample { text(pdf,"FICTIONAL SAMPLE",BriefFont(8.7,Self.coral,bold),312,51) }
        text(pdf,issued,detail,570,51,right:true)
        line(pdf,42,65,570,Self.mint,width:1)
        _ = try wrapped(pdf,name,x:42,top:73,width:326,font:BriefFont(21,Self.ink,bold),
                        fallback:BriefFont(10.4,Self.ink,bold),maxLines:1)
        let dateText = bounds.lowerBound == bounds.upperBound ? day.string(from:bounds.lowerBound)
            : day.string(from:bounds.lowerBound) + " – " + day.string(from:bounds.upperBound)
        text(pdf,dateText,BriefFont(10.5,Self.text),570,93,right:true)
        line(pdf,42,741,570)
        text(pdf,"Dates and times use this Mac’s time zone. Review results against the original records.",foot,42,757)
        text(pdf,"\(number) of \(total)",foot,570,757,right:true)
    }
    private func tint(_ idx:Int) -> CGColor { idx == 1 ? Self.blue : paired ? Self.coral : Self.mint }

    private func legend(_ pdf:CGContext,list:PlotSeries,idx:Int,top:CGFloat,stats:Bool) throws -> CGFloat {
        let color = tint(idx)
        if stats {
            pdf.saveGState()
            if idx == 1 { pdf.setLineDash(phase:0,lengths:[4,2]) }
            line(pdf,42,top+10,62,color,width:1.8)
            pdf.restoreGState()
            dot(pdf,x:52,y:top+10,index:idx,radius:3.3)
        }
        let x:CGFloat = stats ? 71:42
        let unit = list.key.unit.isEmpty ? "No unit" : list.key.unit
        let end = try wrapped(pdf,list.title+"  ·  "+unit,x:x,top:top,width:570-x,
                              font:BriefFont(14,Self.ink,bold),fallback:BriefFont(9.5,Self.ink,bold),maxLines:2)
        let endSource = try wrapped(pdf,list.source,x:x,top:end+1,width:570-x,
                                    font:BriefFont(10.2,Self.text),fallback:detail,maxLines:2)
        if !stats { return endSource }
        let trend = list.trend
        let firstChange = trend.change.map { ($0 > 0 ? "+" : "") + $0.display } ?? "—"
        let avg = trend.mean.map { Self.tick($0,digits:4) } ?? "—"
        let entries = [("EXACT",String(trend.points.count)),("MEAN",avg),("LOW",trend.min?.display ?? "—"),
                       ("HIGH",trend.max?.display ?? "—"),("CHANGE",firstChange)]
        let y = endSource+6
        rect(pdf,42,y,528,36,Self.cloud,radius:6)
        for (position,item) in entries.enumerated() {
            let edge = CGFloat(position)*105+53
            text(pdf,item.0,label,edge,y+13)
            try cell(pdf,item.1,BriefFont(11.8,Self.ink,bold),edge,y+28,98)
        }
        return y+36
    }

    private func dot(_ pdf:CGContext,x:CGFloat,y:CGFloat,index:Int,radius r:CGFloat) {
        pdf.setFillColor(tint(index))
        if index == 0 {
            pdf.fillEllipse(in:CGRect(x:x-r,y:792-y-r,width:r*2,height:r*2))
        } else {
            pdf.move(to:CGPoint(x:x-r,y:792-y))
            pdf.addLine(to:CGPoint(x:x,y:792-y+r))
            pdf.addLine(to:CGPoint(x:x+r,y:792-y))
            pdf.addLine(to:CGPoint(x:x,y:792-y-r))
            pdf.closePath()
            pdf.fillPath()
        }
    }

    private static func tick(_ number:Double,digits:Int = 5) -> String {
        if number == 0 { return "0" }
        if abs(number) < 0.0001 || abs(number) >= 1e8 { return String(format:"%.*g",digits,number) }
        return number.formatted(.number.grouping(.never).precision(.significantDigits(1...digits)))
    }

    private func summary(_ pdf:CGContext,group:[PlotSeries],allReadings:Bool) throws {
        try header(pdf, title:paired ? "Blood pressure" : group.count == 1 ? "Measurement trend" : "Comparison")
        var position:CGFloat = 108
        for (index,list) in group.enumerated() {
            position = try legend(pdf,list:list,idx:index,top:position,stats:true) + 11
        }
        let top = max(208,position+8), bottom:CGFloat = 423
        guard top < bottom-72 else { throw BriefFailure.invalidText }
        let detail = try plot(pdf,group:group,top:top,bottom:bottom)
        text(pdf,detail,foot,42,463)
        let excluded = group.reduce(0) { $0 + $1.trend.excluded }
        var summary = "Change compares the first and last exact values."
        if excluded > 0 && group.contains(where:{ $0.points.count < $0.trend.points.count }) {
            summary = "\(excluded) qualified results excluded. The line shows local highs and lows. Change uses first and last exact results."
        } else if excluded > 0 {
            summary += " \(excluded) qualified \(excluded == 1 ? "value is" : "values are") excluded from the chart and statistics."
        } else if group.contains(where:{ $0.points.count < $0.trend.points.count }) {
            summary += " The line retains local highs and lows."
        }
        try cell(pdf,summary,foot,42,478,528)
        line(pdf,42,490,570)
        let capacity = 8
        let rawCount = group.reduce(0) { $0 + $1.rows.count }
        var items = [(Int,Record)]()
        for (idx,list) in group.enumerated() {
            for item in list.rows.prefix(capacity) { items.append((idx,item)) }
        }
        items.sort { a,b in
            a.1.date == b.1.date ? (a.0 == b.0 ? a.1.updated > b.1.updated : a.0 < b.0) : a.1.date > b.1.date
        }
        let shown = try table(pdf,items:Array(items.prefix(capacity)),idx:group.count > 1,top:521,limit:728)
        let heading = shown < rawCount ? "LATEST \(shown) OF \(rawCount) READINGS" : (shown == 1 ? "1 READING":"ALL \(shown) READINGS")
        text(pdf,heading,caption,42,510)
        if allReadings {
            text(pdf,"Complete tables follow the charts.",foot,570,510,right:true)
        } else if shown < rawCount {
            text(pdf,"Summary only",foot,570,510,right:true)
        }
    }

    private func plot(_ pdf:CGContext,group:[PlotSeries],top:CGFloat,bottom:CGFloat) throws -> String {
        let x0:CGFloat = 109, x1:CGFloat = 565
        let values = group.filter { !$0.points.isEmpty }
        guard !values.isEmpty else {
            rect(pdf,42,top,528,bottom-top,Self.cloud,radius:10)
            text(pdf,"No exact readings in this period.",BriefFont(13,Self.ink,bold),65,(top+bottom)/2)
            return "Qualified measurements keep their comparison signs in the table."
        }
        let lower:Double, upper:Double
        if values.count == 1 {
            lower = values[0].trend.domain.lowerBound
            upper = values[0].trend.domain.upperBound
        } else {
            let minimum = values.compactMap { $0.trend.min }.min()!
            let maximum = values.compactMap { $0.trend.max }.max()!
            let pad = minimum == maximum ? (minimum == 0 ? 1:abs(minimum)*0.08):(maximum-minimum)*0.16
            lower = minimum-pad
            upper = maximum+pad
        }
        let span = upper-lower
        guard span > 0,span.isFinite else { throw BriefFailure.invalidText }
        let seconds = bounds.upperBound.timeIntervalSince(bounds.lowerBound)
        func x(_ date:Date) -> CGFloat {
            guard seconds > 0 else { return (x0+x1)/2 }
            return x0 + (x1-x0)*date.timeIntervalSince(bounds.lowerBound)/seconds
        }
        func y(_ v:Double) -> CGFloat { bottom-(bottom-top)*((v-lower)/span) }
        let band = group.count == 1 ? group[0].trend:nil
        if let lo = band?.lower,let hi = band?.upper,lo < hi {
            rect(pdf,x0,y(hi),x1-x0,y(lo)-y(hi),Self.band)
        }
        // Regular steps make the scale readable even when data and reported
        // limits don't fall on round numbers. Never round a recorded result.
        let target = span/4
        let power = pow(10,floor(log10(target)))
        let unit = [1.0,2,2.5,5,10].min { abs($0*power-target) < abs($1*power-target) } ?? 1
        let step = unit*power
        let start = ceil(lower/step)
        var last = ""
        var rawTicks = (0..<9).map { (start+Double($0))*step }.filter { $0 <= upper && $0 >= lower }
        if rawTicks.count < 2 { rawTicks = [lower,upper] }
        var digits = 4
        while digits < 10 && Set(rawTicks.map { Self.tick($0,digits:digits) }).count < rawTicks.count { digits += 1 }
        for val in rawTicks {
            let yy = y(val)
            line(pdf,x0,yy,x1,Self.hair)
            let label = Self.tick(val,digits:digits)
            guard label != last,detail.single(label).width <= 62 else { continue }
            text(pdf,label,detail,x0-8,yy+3,right:true)
            last = label
        }
        if let band {
            pdf.saveGState()
            pdf.setLineDash(phase:0,lengths:[3,3])
            for limit in Set([band.lower,band.upper].compactMap({$0})) { line(pdf,x0,y(limit),x1,Self.mint,width:0.8) }
            pdf.restoreGState()
        }
        for (index,list) in group.enumerated() {
            try Task.checkCancellation()
            pdf.saveGState()
            pdf.setLineWidth(1.85)
            pdf.setLineJoin(.round)
            pdf.setStrokeColor(tint(index))
            if index == 1 { pdf.setLineDash(phase:0,lengths:[5,3]) }
            for (i,point) in list.points.enumerated() {
                let xy = CGPoint(x:x(point.date),y:792-y(point.reading!.value))
                if i == 0 { pdf.move(to:xy) } else { pdf.addLine(to:xy) }
            }
            pdf.strokePath()
            pdf.restoreGState()
            for (i,point) in list.points.enumerated() where list.points.count <= 45 || i == 0 || i == list.points.count-1 {
                dot(pdf,x:x(point.date),y:y(point.reading!.value),index:index,radius:index == 0 ? 2.9 : 3.5)
            }
        }
        let format = seconds < 6*86_400 ? minute:day
        let labels = seconds <= 1 ? 0 : seconds < 3600 ? 1 : 3
        for i in 0...labels {
            let date = bounds.lowerBound.addingTimeInterval(seconds*Double(i)/Double(max(labels,1)))
            let str = (seconds < 3600 ? timestamp:format).string(from:date)
            let width = detail.single(str).width
            let left = min(570-width,max(42,x(date)-width/2))
            text(pdf,str,detail,left,bottom+19)
        }
        if let band,band.lower != nil || band.upper != nil {
            let range = band.points.first?.reading?.rangeText ?? ""
            let note = "Dashed limits show the reported range for the exact readings   " + range
            if foot.single(note).width <= 528 { return note }
            return "Dashed lines mark the reported limits. See the values with each result."
        } else if group.count > 1 {
            return "Each mark uses its recorded time. The two series may have different dates and reference limits."
        } else if group[0].trend.withLimits > 0 {
            return "Limits vary or are missing for some readings. Check the reported range with each result."
        }
        return "No reference limits recorded for the exact readings."
    }

    private func tableRow(_ record:Record,left:CGFloat) throws -> (bands:[BriefBand],height:CGFloat) {
        guard let reading = record.reading else { throw BriefFailure.invalidText }
        let color = reading.status.flagged ? Self.coral : Self.text
        let cells = try [
            BriefCell(left,210-left,[(timestamp.string(from:record.date),row)]),
            BriefCell(214,116,[(reading.formatted,value)]),
            BriefCell(337,126,[(reading.rangeText ?? "—",row)]),
            BriefCell(470,99,[(reading.status.rawValue,BriefFont(9.6,color))])
        ]
        let bands = BriefBand.rows(cells)
        let h = max(22,bands.reduce(0) { $0+$1.height }+6)
        return (bands,h)
    }

    private func table(_ pdf:CGContext,items:[(Int,Record)],idx:Bool,top:CGFloat,limit:CGFloat) throws -> Int {
        let left:CGFloat = idx ? 64:51
        rect(pdf,42,top,528,20,Self.cloud,radius:4)
        let columns:[(String,CGFloat)] = [("DATE AND TIME",left),("RESULT",214),("REPORTED RANGE",337),("STATUS",470)]
        for (title,offset) in columns { text(pdf,title,label,offset,top+13) }
        var cursor = top+20
        var count = 0
        for (marker,record) in items {
            let (bands,h) = try tableRow(record,left:left)
            if cursor + h > limit { break }
            if idx { dot(pdf,x:52,y:cursor+h/2,index:marker,radius:3.1) }
            var baseline = cursor + (h-bands.reduce(0) { $0+$1.height })/2
            for band in bands {
                for span in band.spans { span.line.draw(in:pdf,left:span.offset,baseline:baseline+band.baseline) }
                baseline += band.height
            }
            cursor += h
            line(pdf,42,cursor,570,Self.hair,width:0.5)
            count += 1
        }
        return count
    }
}
