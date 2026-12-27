import SwiftUI
import MendgroveCore

extension SectionPage {
    /// Match the Go menu even if the sidebar order changes.
    var helpTag:String {
        let hint = switch self {
        case .home: "See recent records and pinned measurements"
        case .timeline: "Find records by date, type or source"
        case .labs: "Review results, reference ranges and earlier reports"
        case .trends: "Chart measurements and compare two histories"
        case .watch: "Explore sleep, daily readings and workouts"
        case .documents: "Open original files and search their text"
        case .medications: "Review medicines and record daily check-ins"
        case .details: "Review allergies, conditions, contacts and other details"
        case .planner: "Track appointments, reminders and follow-ups"
        case .family: "Add, edit or switch family profiles"
        case .prep: "Review changes and prepare a visit summary"
        case .assistant: "Ask about the current profile or draft a note"
        case .trash: "Restore records or delete them permanently"
        case .storage: "Manage libraries, backups and local AI options"
        }
        guard let shortcut else { return hint }
        let modifier = shortcut.modifiers.contains(.option) ? "⌥⌘":"⌘"
        return hint + " (" + modifier + String(shortcut.key.character).uppercased() + ")"
    }
}

extension Reading {
    /// Each flag belongs to the limits saved with this exact result.
    var rangeHelp:String {
        let limits = [rangeText ?? "",unit].filter { !$0.isEmpty }.joined(separator:" ")
        switch status {
        case .above: return "\(formatted) is above the reported range of \(limits)"
        case .below: return "\(formatted) is below the reported range of \(limits)"
        case .inside: return "\(formatted) is within the reported range of \(limits)"
        case .qualified: return "\(formatted) uses a qualifier and is excluded from charts and calculations"
        case .unknown: return "No numeric reference limits were saved with this result"
        }
    }
}

extension View {
    /// Use the system help tag, including the user's chosen delay. Keep the
    /// accessible control name available independently of pointer hover.
    func controlHelp(_ label:String,_ detail:String? = nil) -> some View {
        accessibilityLabel(Text(label)).help(Text(detail ?? label))
    }
}

extension Series {
    /// Show sleep, active time and workouts in the same units in the
    /// overview, chart and answer. Only round a mean, and label that fact.
    func statLabel(_ value:Double?,average:Bool = false,signed:Bool = false) -> String {
        guard let value,value.isFinite else { return "—" }
        let sign = value < 0 ? "−" : (value > 0 && signed ? "+" : "")
        let absolute = abs(value)
        if let duration = Reading(absolute,id.unit).duration(for:title,compact:true) { return sign + duration }
        if average && (id.unit == "hr" || id.unit == "min") {
            let scale:Double = id.unit == "hr" ? 3600:60
            let rounded = (absolute*scale).rounded()/scale
            if rounded > 0,let result = Reading(rounded,id.unit).duration(for:title,compact:true) {
                return "≈" + sign + result
            }
        }
        if average && absolute <= 1e8 && absolute >= 1e-4 {
            let shorter = absolute.formatted(.number.grouping(.never).precision(.significantDigits(1...5)))
            return (shorter != absolute.display ? "≈":"") + sign + shorter
        }
        return sign + absolute.display
    }
}
