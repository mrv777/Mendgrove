import Foundation
import MendgroveCore
import Observation

/// An inspected overview and the open snapshot that produced it always move
/// together. A path alone is never enough to enable Restore.
@MainActor @Observable
final class RestoreFlow {
    struct Verified {
        let url: URL
        let overview: BackupOverview
        let source: VaultStore
    }
    enum Phase {
        case choosing
        case inspecting(URL)
        case password(URL, issue: String?)
        case failed(URL, String)
        case ready(Verified, issue: String?)
        case restoring(Verified)
    }
    private(set) var phase:Phase = .choosing
    var password = ""
    @ObservationIgnored private var check:Task<Void,Never>?

    var url:URL? {
        switch phase {
        case .choosing: nil
        case .inspecting(let file), .password(let file,_), .failed(let file,_): file
        case .ready(let verified,_), .restoring(let verified): verified.url
        }
    }
    var issue:String? {
        switch phase {
        case .failed(_,let message): message
        case .password(_,let problem), .ready(_,let problem): problem
        default: nil
        }
    }
    var busy:Bool {
        switch phase {
        case .inspecting, .restoring: true
        default: false
        }
    }
    var restoring:Bool {
        if case .restoring = phase { return true }
        return false
    }
    var summary:BackupOverview? {
        if case .ready(let copy,_) = phase { return copy.overview }
        return nil
    }
    var locked:Bool {
        if case .password = phase { return true }
        return false
    }

    func choose(_ file:URL) {
        guard !busy else { return }
        cancel()
        inspect(file,secret:"")
    }
    func unlock() {
        guard case .password(let file,_) = phase, !password.isEmpty else { return }
        let secret = password
        password = ""
        inspect(file,secret:secret)
    }
    private func inspect(_ file:URL, secret:String) {
        phase = .inspecting(file)
        check = Task {
            var protected = false
            do {
                protected = try await Task.detached(priority:.userInitiated) { try VaultStore.needsPassword(at:file) }.value
                try Task.checkCancellation()
                if protected && secret.isEmpty {
                    phase = .password(file,issue:nil)
                } else {
                    let (overview,snapshot) = try await Repository.overview(source:file,password:secret)
                    if Task.isCancelled { await snapshot.close(); return }
                    phase = .ready(Verified(url:file,overview:overview,source:snapshot),issue:nil)
                }
            } catch {
                guard !Task.isCancelled else { return }
                phase = protected ? .password(file,issue:error.localizedDescription) : .failed(file,error.localizedDescription)
            }
            check = nil
        }
    }

    func cancel() {
        // Once publication has begun it owns its source until completion.
        guard !restoring else { return }
        check?.cancel()
        check = nil
        password = ""
        if case .ready(let copy,_) = phase { Task { await copy.source.close() } }
        phase = .choosing
    }

    func restore(in app:Session) {
        guard case .ready(let copy,_) = phase else { return }
        phase = .restoring(copy)
        Task {
            do {
                try await app.restore(copy.source)
                await copy.source.close()
                phase = .choosing
            } catch {
                phase = .ready(copy,issue:error.localizedDescription)
            }
        }
    }
}
