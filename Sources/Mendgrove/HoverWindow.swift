#if DEBUG
import AppKit
import SwiftUI
import MendgroveCore

/// Deliver hover phases to the real chart handler and observe the rendered
/// card. No pointer movement, synthetic OS events or screen permissions.
@MainActor final class ChartObserver {
    var shown:UUID?
    var onLeft = false
    var handle:((HoverPhase)->Void)?
    var plot = CGRect.zero
}

@MainActor enum HoverWindow {
    static func check(_ session:Session) async throws {
        guard session.isSample, CommandLine.arguments.contains("--window-check"),
              let series = session.index.series.first(where:{ $0.rows.count > 3 }),
              let first = series.precise.last, let last = series.precise.first,
              first.date < last.date else { throw LibraryError.invalid("No fictional chart series.") }
        let tracker = ChartObserver()
        let pair = [first,last]
        let plot = HistoryPlot(trend:Trend(rows:pair),samples:pair,title:series.title,unit:series.id.unit,tint:Palette.mint)
            .frame(width:540,height:190).padding(32).environment(session).environment(\.chartObserver,tracker)
        let view = NSHostingView(rootView:plot)
        let window = NSWindow(contentRect:CGRect(origin:.zero,size:view.fittingSize),styleMask:[.titled],backing:.buffered,defer:false)
        window.title = "Mendgrove · Sample chart check"
        window.isReleasedWhenClosed = false
        defer {
            tracker.handle = nil
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        window.contentView = view
        window.center()
        window.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        window.display()
        for _ in 0..<40 where tracker.handle == nil || tracker.plot.isEmpty {
            try await Task.sleep(for:.milliseconds(25))
        }
        guard let handle = tracker.handle, tracker.plot.width > 300 else {
            throw LibraryError.invalid("No chart plot for the sample window.")
        }
        func checkPhase(_ phase:HoverPhase,_ expected:UUID?,left:Bool = false) async throws {
            handle(phase)
            for _ in 0..<40 {
                try await Task.sleep(for:.milliseconds(25))
                if tracker.shown == expected,expected == nil || tracker.onLeft == left { return }
            }
            throw LibraryError.invalid("Unexpected sample chart card for \(phase).")
        }
        let area = tracker.plot
        let start = CGPoint(x:area.minX + 10,y:area.midY)
        let end = CGPoint(x:area.maxX - 10,y:area.midY)
        try await checkPhase(.active(start),first.id)
        try await checkPhase(.active(end),last.id,left:true)
        try await checkPhase(.active(CGPoint(x:area.minX - 1,y:area.midY)),nil)
        try await checkPhase(.active(start),first.id)
        try await checkPhase(.ended,nil)
        print("Passed rendered chart hover phases · first, last, opposite-side labels, outside plot, exit")
    }
}
#endif
