import Foundation
import Observation
import MendgroveCore

/// Both model pickers follow the same rules. Selecting a server does not
/// contact it. Only Find models or Refresh starts a loopback request.
@MainActor @Observable
final class ModelDiscovery {
    typealias Fetch = @Sendable (ModelProvider) async throws -> [String]
    private enum Phase {
        case idle
        case checking(UUID)
        case ready([String],selected:String)
        case unavailable(String)
    }
    private var phase = Phase.idle
    @ObservationIgnored private var work: Task<Void,Never>?
    @ObservationIgnored private let fetch: Fetch

    init(fetch:@escaping Fetch = { try await LocalWriter.available($0) }) {
        self.fetch = fetch
    }

    var checking: Bool { if case .checking = phase { true } else { false } }
    var issue: String? { if case .unavailable(let message) = phase { message } else { nil } }
    var models: [String] { if case .ready(let values,_) = phase { values } else { [] } }
    var selected: String {
        get { if case .ready(_,let value) = phase { value } else { "" } }
        set {
            guard case let .ready(values,_) = phase, values.contains(newValue) else { return }
            phase = .ready(values,selected:newValue)
        }
    }

    func reset(keeping current:String? = nil) {
        work?.cancel()
        work = nil
        if let current, !current.isEmpty { phase = .ready([current],selected:current) }
        else { phase = .idle }
    }

    func find(_ provider: ModelProvider) {
        let previous = selected
        reset()
        let id = UUID()
        phase = .checking(id)
        work = Task { [weak self,fetch] in
            do {
                let values = try await fetch(provider)
                guard let self, case .checking(id) = self.phase, !Task.isCancelled else { return }
                if let first = values.first {
                    self.phase = .ready(values,selected:values.contains(previous) ? previous : first)
                } else {
                    self.phase = .unavailable("No chat models found. Start a local chat model and try again.")
                }
            } catch {
                guard let self, case .checking(id) = self.phase, !Task.isCancelled else { return }
                self.phase = .unavailable(error.localizedDescription)
            }
            self?.work = nil
        }
    }
}
