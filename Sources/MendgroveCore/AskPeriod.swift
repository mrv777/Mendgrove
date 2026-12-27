import Foundation

/// Calendar boundaries use the same local civil days as the record tables.
/// The upper bound is always exclusive, including across daylight saving time.
struct AskPeriod: Hashable, Sendable {
    let start: Date?
    let end: Date?
    let label: String

    /// Retrospective measurements stop at today's end. Keep open calendar
    /// searches (e.g. appointments after a date) and explicit ranges intact.
    func forReadings(through now:Date,calendar cal:Calendar = .current) -> Self {
        guard end == nil,let start,start <= now,
              let tomorrow = cal.date(byAdding:.day,value:1,to:cal.startOfDay(for:now)) else { return self }
        return Self.interval(start,tomorrow,calendar:cal)
    }

    func days(through now:Date,calendar cal:Calendar = .current) -> Int? {
        guard let start,let boundary = forReadings(through:now,calendar:cal).end else { return nil }
        return cal.dateComponents([.day],from:cal.startOfDay(for:start),to:boundary).day.flatMap { $0 > 0 ? $0 : nil }
    }

    func contains(_ day:Date) -> Bool {
        if let start, day < start { return false }
        if let end, day >= end { return false }
        return true
    }

    static func describe(_ day:Date) -> String {
        day.formatted(.dateTime.month(.abbreviated).day().year())
    }
    static func interval(_ start:Date, _ end:Date, calendar:Calendar) -> Self {
        let first = describe(start)
        let last = describe(calendar.date(byAdding:.day,value:-1,to:end) ?? end)
        return Self(start:start,end:end,label:first == last ? first : "\(first) – \(last)")
    }

    private static let numbers = ["a":1,"one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,"ten":10,"eleven":11,"twelve":12,"fourteen":14,"thirty":30,"sixty":60,"ninety":90]
    private static let months = ["jan","feb","mar","apr","may","jun","jul","aug","sep","oct","nov","dec"]
    private static let relative = try! NSRegularExpression(pattern:#"\b(today|yesterday|tomorrow|(?:the )?(?:this|current|last|previous|next|past)\s+(?:(?:[0-9]+|a|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fourteen|thirty|sixty|ninety)[ -]+)?(?:days?|weeks?|months?|years?))\b"#)
    private static let absolute = try! NSRegularExpression(pattern:#"(?<![a-z0-9./])(?:(?:19|20)\d{2}-\d{1,2}-\d{1,2}|\d{1,2}/\d{1,2}/(?:19|20)\d{2}|(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?(?:\s+\d{1,2}(?:st|nd|rd|th)?)?(?:,?\s+(?:19|20)\d{2})?|(?:19|20)\d{2})(?![a-z0-9/-]|\.\d)"#)
    private static let shortNumeric = try! NSRegularExpression(pattern:#"(?<![\d/])\b\d{1,2}/\d{1,2}/\d{2}\b"#)
    private static let badDate = WriterIssue("I couldn’t read that date. Use a month and year or a date such as 2026-05-17.")
    private static let ambiguous = WriterIssue("Ask about one time period at a time, or use a range such as “from March 2025 to June 2025”.")

    struct Query: Sendable {
        let stripped:String
        let period:AskPeriod?
    }

    static func parse(_ text:String, now:Date, calendar cal:Calendar = .current) throws -> Query {
        let text = text.keyForm
        let local = cal.startOfDay(for:now)
        func shift(_ day:Date, _ component:Calendar.Component, _ count:Int) throws -> Date {
            guard let next = cal.date(byAdding:component,value:count,to:day) else { throw badDate }
            return next
        }
        let tomorrow = try shift(local,.day,1)
        let range = NSRange(text.startIndex...,in:text)
        var periods = [(range:Range<String.Index>, start:Date, end:Date)]()
        if shortNumeric.firstMatch(in:text,range:range) != nil { throw badDate }
        for match in relative.matches(in:text,range:range) {
            guard let r = Range(match.range,in:text) else { continue }
            var words = text[r].split(whereSeparator:{ $0 == "-" || $0.isWhitespace }).map(String.init)
            if words.first == "the" { words.removeFirst() }
            guard let first = words.first, let unit = words.last else { continue }
            if words.count == 1 {
                let value = first == "today" ? local : first == "tomorrow" ? tomorrow : try shift(local,.day,-1)
                periods.append((r,value,try shift(value,.day,1)))
                continue
            }
            let component:Calendar.Component = unit.hasPrefix("year") ? .year : unit.hasPrefix("month") ? .month : unit.hasPrefix("week") ? .weekOfYear : .day
            guard let amount = words.count == 3 ? Int(words[1]) ?? numbers[words[1]] : 1,
                  (1...3660).contains(amount),component != .year || amount <= 100 else { throw badDate }
            let future = first == "next"
            if words.count == 3 || first == "past" {
                let lo = future ? local : try shift(tomorrow,component,-amount)
                let hi = future ? try shift(local,component,amount) : tomorrow
                periods.append((r,lo,hi))
            } else {
                guard let interval = cal.dateInterval(of:component,for:local) else { throw badDate }
                let diff = future ? 1 : (first == "last" || first == "previous") ? -1 : 0
                let lo = try shift(interval.start,component,diff)
                periods.append((r,lo,try shift(lo,component,1)))
            }
        }
        for match in absolute.matches(in:text,range:range) {
            guard let r = Range(match.range,in:text), !periods.contains(where:{$0.range.overlaps(r)}) else { continue }
            let value = String(text[r])
            let parts = value.split(whereSeparator:{ !$0.isNumber && !$0.isLetter }).map(String.init)
            let before = String(text[..<r.lowerBound].suffix(18)).trim
            let after = String(text[r.upperBound...].prefix(6))
            var day = 1, month = 1
            var year = cal.component(.year,from:local)
            var span = Calendar.Component.day
            if value.contains("/") || value.contains("-") {
                let numeric = parts.compactMap { Int($0) }
                guard numeric.count == 3 else { throw badDate }
                if value.contains("/") { (month,day,year) = (numeric[0],numeric[1],numeric[2]) }
                else { (year,month,day) = (numeric[0],numeric[1],numeric[2]) }
            } else if let onlyYear = Int(value) {
                // A bare number next to units is probably a result.
                if [" mg"," ml"," iu"," step"," kcal"," ft"," bpm"," g"," %"].contains(where:after.hasPrefix) { continue }
                year = onlyYear
                span = .year
            } else {
                guard let first = parts.first,let offset = months.firstIndex(of:String(first.prefix(3))) else { continue }
                if first == "may" && parts.count == 1 && !["in","during","since","before","after","through","from","to","last","next","this","for"].contains(before.split(separator:" ").last.map(String.init) ?? "") { continue }
                month = offset+1
                span = .month
                var yearGiven = false
                for part in parts.dropFirst() {
                    guard let n = Int(part.prefix(while:\.isNumber)) else { throw badDate }
                    if n > 1000 { year = n; yearGiven = true }
                    else { day = n; span = .day }
                }
                if !yearGiven && !before.hasSuffix("next") && !before.hasSuffix("this") &&
                    month > cal.component(.month,from:local) { year -= 1 }
                if !yearGiven && before.hasSuffix("last") && month <= cal.component(.month,from:local) { year -= 1 }
                if !yearGiven && before.hasSuffix("next") && month <= cal.component(.month,from:local) { year += 1 }
            }
            guard let date = cal.date(from:DateComponents(year:year,month:month,day:day)),
                  cal.component(.month,from:date) == month, cal.component(.day,from:date) == day else { throw badDate }
            periods.append((r,date,try shift(date,span,1)))
        }
        periods.sort { $0.range.lowerBound < $1.range.lowerBound }
        guard let first = periods.first, let last = periods.last else { return Query(stripped:text,period:nil) }
        let lhs = String(text[..<first.range.lowerBound]).trim
        let op = lhs.split(whereSeparator:\.isWhitespace).last.map(String.init) ?? ""
        let rhs = String(text[last.range.upperBound...]).trim
        let period:Self
        if periods.count > 1 {
            let join = String(text[first.range.upperBound..<last.range.lowerBound]).trim
            guard periods.count == 2, ["to","through","until","–","-","—","and"].contains(join),
                  first.start < last.end,join != "and" || op == "between" else { throw ambiguous }
            period = interval(first.start,last.end,calendar:cal)
        } else {
            switch op {
            case "after","since":
                let boundary = op == "after" ? first.end : first.start
                period = Self(start:boundary,end:nil,label:"From " + describe(boundary))
            case "before","through","until":
                let cutoff = op == "before" ? first.start : first.end
                period = Self(start:nil,end:cutoff,label:"Through " + describe(try shift(cutoff,.day,-1)))
            default:
                period = interval(first.start,first.end,calendar:cal)
            }
        }
        let lead = lhs.replacingOccurrences(of:#"\b(?:over|for|in|on|during|since|before|after|this|last|next|until|from|between|through|of|within|throughout)$"#,with:"",options:.regularExpression).trim
        return Query(stripped:(lead+" "+rhs).trim,period:period)
    }
}
