import Foundation

/// Describes only the saved results using each row's reported limits. No
/// population ranges, diagnostic labels, or inferred missing values.
public struct LabSummary:Sendable {
    public let count:Int
    public let inside:Int
    public let high:Int
    public let low:Int
    public let text:Int
    public let qualified:Int
    public var outside:Int { high + low }
    public var compared:Int { outside + inside }
    public var missing:Int { count - compared - text - qualified }
    public var unclassified:Int { count - compared }
    public init(rows:[Record]) {
        var normal = 0, high = 0, low = 0, text = 0, qualified = 0
        for row in rows {
            switch row.reading?.status {
            case .above: high += 1
            case .inside: normal += 1
            case .below: low += 1
            case .qualified: qualified += 1
            case .unknown: break
            case nil: text += 1
            }
        }
        count = rows.count
        self.high = high
        self.low = low
        self.text = text
        self.qualified = qualified
        inside = normal
    }

    public var headline:String {
        if compared == 0 { return "No results could be checked against numeric limits" }
        if outside == 0 { return "\(compared) \(compared == 1 ? "result was":"results were") within the reported range" }
        return "\(outside) \(outside == 1 ? "result was":"results were") outside the reported range"
    }
    public var breakdown:String {
        let labels = [(text,"reported as text"), (qualified,"given as a limit or estimate"), (missing,"without numeric limits")]
        return labels.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator:", ")
    }
    public var explanation:String {
        var details = ""
        if unclassified > 0 { details = "\(unclassified) \(unclassified == 1 ? "result wasn’t":"results weren’t") compared (\(breakdown))." }
        if outside > 0 { details += " Each result uses its own lab’s limits. A flag alone can’t tell you the cause." }
        return details.trim
    }
}

extension AskRecords {
    static func reportSummary(_ rows:[Record], title:String, report:LabReport?, initial:RecordAnswer, file:Bool) -> RecordAnswer {
        var answer = initial
        let summary = LabSummary(rows:rows)
        answer.kind = .report
        answer.title = summary.headline
        answer.labSummary = summary
        if let report { answer.reports = [report.id] }
        let flags = rows.filter { $0.reading?.status.flagged == true }
        let rest = rows.filter { $0.reading?.status.flagged != true }
        let shown = Array((flags+rest).prefix(6))
        let context = file ? "Based on the results saved from this \(answer.scope.page == nil ? "file":"page"). Check the original for other findings." : ""
        let limit = rows.count > shown.count ? "Showing \(shown.count) of \(rows.count) saved results" + (flags.isEmpty ? "." : ", with flags first.") : ""
        answer.reportContext = title
        answer.reportNote = [limit,context].filter { !$0.isEmpty }.joined(separator:" ")
        answer.explanation = [title,summary.explanation,limit,context].filter { !$0.isEmpty }.joined(separator:" ")
        answer.facts = shown.map { record in
            let item = fact(record)
            guard let reading = record.reading,let range = reading.rangeText else { return item }
            return AnswerFact(text:item.text + " · " + reading.status.rawValue + " (reported " + range + " " + reading.unit + ")",
                              sources:item.sources,metric:item.metric)
        }
        return answer
    }
}
