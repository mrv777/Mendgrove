import Foundation
import Observation
import MendgroveCore

/// Owns a small memory-only cache for one open library. The full input,
/// including the profile and civil day, must still match before reuse.
@MainActor @Observable
final class OverviewAssistant {
    typealias Generate = @Sendable (OverviewSummary) async throws -> OverviewSummary.Result
    private struct Entry {
        let input: OverviewSummary
        let result: OverviewSummary.Result
    }

    private(set) var automatic: Bool
    private struct Context {
        let view:UUID
        let input:OverviewSummary
    }
    private enum Phase {
        case hidden
        case ready(Context)
        case generating(Context,UUID)
        case failed(Context,String)

        var context:Context? {
            switch self {
            case .hidden: nil
            case .ready(let value), .generating(let value,_), .failed(let value,_): value
            }
        }
    }
    private var phase = Phase.hidden
    private var saved = [Entry]()
    @ObservationIgnored private var worker: Task<Void,Never>?
    var running:OverviewSummary? {
        guard case .generating(let context,_) = phase else { return nil }
        return context.input
    }
    @ObservationIgnored private let preferences: UserDefaults?
    @ObservationIgnored private let generate: Generate
    @ObservationIgnored private let delay: Duration

    init(preferences:UserDefaults?, delay:Duration = .milliseconds(700),
         generate:@escaping Generate = { try await $0.onDevice() }) {
        self.preferences = preferences
        self.delay = delay
        automatic = (preferences?.object(forKey:"overviewAutomatic") as? Bool) ??
            (preferences?.bool(forKey:"askMatchesOnly") != true)
        #if DEBUG
        let args = CommandLine.arguments
        if args.contains("--review") || args.contains("--window-check") {
            automatic = args.contains("--summary-ai") || args.contains("--summary-unavailable")
            if args.contains("--summary-unavailable") {
                self.generate = { _ in throw WriterIssue("Apple Intelligence is still getting ready. Read the saved highlights now or try again later.") }
                return
            }
        }
        #endif
        self.generate = generate
    }

    func result(for input: OverviewSummary) -> OverviewSummary.Result {
        saved.first(where:{ $0.input == input })?.result ?? input.immediate
    }
    func message(for input: OverviewSummary) -> String? {
        guard case let .failed(context,reason) = phase, context.input == input else { return nil }
        return reason
    }

    func appear(_ input:OverviewSummary, view:UUID) {
        if let old = phase.context, old.view == view && old.input == input { return }
        stop()
        let current = Context(view:view,input:input)
        phase = .ready(current)
        saved.removeAll { $0.input.owner == input.owner && $0.input != input }
        if automatic && !saved.contains(where:{ $0.input == input }) {
            start(current,delayed:true)
        }
    }

    func leave(_ view:UUID) {
        guard phase.context?.view == view else { return }
        stop()
        phase = .hidden
    }
    func stop() {
        if case let .generating(context,_) = phase { phase = .ready(context) }
        worker?.cancel()
        worker = nil
    }
    func clear() {
        stop()
        saved = []
        phase = .hidden
    }
    func setAutomatic(_ value:Bool) {
        preferences?.set(value,forKey:"overviewAutomatic")
        guard value != automatic else { return }
        automatic = value
        stop()
        if !value { saved = [] }
        guard let current = phase.context else { return }
        phase = .ready(current)
        if value && !saved.contains(where:{ $0.input == current.input }) {
            start(current,delayed:false)
        }
    }
    func refresh(_ input:OverviewSummary) {
        guard let current = phase.context, current.input == input else { return }
        stop()
        start(current,delayed:false)
    }

    private func start(_ context:Context, delayed:Bool) {
        let input = context.input
        guard input.canSummarize else { return }
        let id = UUID()
        phase = .generating(context,id)
        worker = Task { [weak self, generate, delay] in
            do {
                if delayed { try await Task.sleep(for:delay) }
                try Task.checkCancellation()
                let result = try await generate(input)
                try Task.checkCancellation()
                guard result.usedAI, !result.lines.isEmpty,
                      result.lines.allSatisfy({ input.sources.contains($0.source) }) else {
                    throw WriterIssue("The model couldn’t select enough details. You can try again.")
                }
                guard let self, case .generating(_,id) = self.phase else { return }
                self.saved.removeAll { $0.input.owner == input.owner }
                self.saved.insert(Entry(input:input,result:result),at:0)
                if self.saved.count > 12 { self.saved.removeLast() }
                self.phase = .ready(context)
                self.worker = nil
            } catch {
                guard let self, case .generating(_,id) = self.phase else { return }
                if error is CancellationError {
                    self.phase = .ready(context)
                } else {
                    let reason = (error as? WriterIssue)?.errorDescription ?? "Apple Intelligence couldn’t finish. You can try again."
                    self.phase = .failed(context,reason)
                }
                self.worker = nil
            }
        }
    }
}
