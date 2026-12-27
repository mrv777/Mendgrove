import Foundation

/// Render wearable durations in familiar units only when the conversion is
/// exact to the second. This doesn't affect chart axes, CSV or saved values.
public extension Reading {
    internal static func durationSecondsPerUnit(_ unit:String) -> Double? {
        switch unit {
        case "h", "hr": 3600
        case "min": 60
        default: nil
        }
    }

    func duration(for title:String, compact:Bool = false) -> String? {
        guard let scale = Self.durationSecondsPerUnit(unit), qualifier.isEmpty, low == nil, high == nil,
              value.isFinite, (0 ... 10_000).contains(value) else { return nil }
        let kind = title.keyForm
        guard kind.contains("sleep") || kind.hasPrefix("workout ") || kind == "exercise time" ||
              kind == "time in bed" || kind.contains("active minutes") else { return nil }
        let exact = value * scale
        let seconds = Int(exact.rounded())
        guard abs(Double(seconds)-exact) < 0.0000001 else { return nil }
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        var parts = [String]()
        if h > 0 { parts.append("\(h)" + (compact ? "h":" hr")) }
        if m > 0 || seconds == 0 { parts.append("\(m)" + (compact ? "m":" min")) }
        if s > 0 { parts.append("\(s)" + (compact ? "s":" sec")) }
        return parts.joined(separator:" ")
    }

    func label(for title:String,compact:Bool = false) -> String {
        duration(for:title,compact:compact) ?? formatted
    }
}
