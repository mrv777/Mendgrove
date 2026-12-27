import Foundation

extension Record {
    /// A calendar entry with no recorded time remains current for its entire local day.
    public func isUpcoming(at now: Date, calendar: Calendar = .current) -> Bool {
        kind.isPlanned && isOpen && date >= (dateOnly ? calendar.startOfDay(for:now) : now)
    }
}

/// A single deliberately exported occurrence, with no invitation or automatic sync.
public enum CalendarEvent {
    public static func data(_ record: Record, created: Date = .now) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.calendar = Calendar(identifier:.gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT:0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = formatter.string(from:created)
        let start: String
        if record.dateOnly {
            formatter.timeZone = .current
            formatter.dateFormat = "yyyyMMdd"
            start = "DTSTART;VALUE=DATE:" + formatter.string(from:record.date)
        } else {
            start = "DTSTART:" + formatter.string(from:record.date)
        }
        var lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Mendgrove//Family Health//EN", "CALSCALE:GREGORIAN",
            "BEGIN:VEVENT", "UID:\(record.id.uuidString)@mendgrove.local", "DTSTAMP:\(stamp)", start,
            "SUMMARY:" + escape(record.title), "CLASS:PRIVATE"
        ]
        if let detail = record.detail, !detail.trim.isEmpty { lines.append("LOCATION:" + escape(detail)) }
        lines += ["END:VEVENT","END:VCALENDAR"]
        return Data((lines.map(fold).joined(separator:"\r\n") + "\r\n").utf8)
    }

    private static func escape(_ input: String) -> String {
        input.replacingOccurrences(of:"\\",with:"\\\\")
            .replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            .replacingOccurrences(of:"\n",with:"\\n")
            .replacingOccurrences(of:";",with:"\\;").replacingOccurrences(of:",",with:"\\,")
    }

    private static func fold(_ input: String) -> String {
        var result = "", length = 0
        for s in input.unicodeScalars {
            if length + s.utf8.count > 75 { result += "\r\n "; length = 1 }
            result.unicodeScalars.append(s)
            length += s.utf8.count
        }
        return result
    }
}
