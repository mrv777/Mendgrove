import Foundation
import NaturalLanguage

/// Availability checks and search never request a download. Only an explicit
/// action in the model settings should call download().
public enum PassageAssets {
    public enum Status: Sendable, Equatable { case unsupported, missing, ready }

    public static func status() async -> Status {
        guard let model = NLContextualEmbedding(language: .english) else { return .unsupported }
        return model.hasAvailableAssets ? .ready : .missing
    }

    public static func download() async throws {
        try Task.checkCancellation()
        guard let model = NLContextualEmbedding(language: .english) else { throw AssetError.unsupported }
        if model.hasAvailableAssets { return }
        do {
            let result = try await model.requestAssets()
            try Task.checkCancellation()
            guard result == .available else { throw AssetError.unavailable }
        } catch {
            try Task.checkCancellation()
            throw AssetError.unavailable
        }
    }

    private enum AssetError: LocalizedError {
        case unsupported, unavailable
        var errorDescription: String? {
            switch self {
            case .unsupported: "The English contextual model is unavailable on this Mac."
            case .unavailable: "Apple couldn’t provide the English model. Check your network or try again later. Word matching still works."
            }
        }
    }
}

/// Keep one model load warm briefly. This actor serializes native inference and
/// never stores questions, excerpts, identifiers or vectors between searches.
actor PassageModel {
    static let shared = PassageModel()
    private var loaded: NLContextualEmbedding?
    private var release: Task<Void, Never>?

    private func scheduleRelease() {
        release?.cancel()
        release = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await self?.unload()
        }
    }

    private func unload() {
        guard !Task.isCancelled else { return }
        loaded?.unload()
        loaded = nil
    }

    /// A very small secondary score, only for candidates already tied on
    /// lexical content. Generic contextual similarity can confuse different tests.
    func bonuses(question: String, excerpts: [String]) throws -> [Double] {
        try Task.checkCancellation()
        guard excerpts.count > 1, excerpts.count <= 12,
              let model = loaded ?? NLContextualEmbedding(language: .english),
              model.hasAvailableAssets else { return [] }
        defer { scheduleRelease() }
        do {
            if loaded == nil {
                try model.load()
                loaded = model
            }
            return try Self.bonuses(question: question, excerpts: excerpts) { line in
                let result = try model.embeddingResult(for: line, language: .english)
                var vector = [Double](repeating: 0, count: model.dimension)
                result.enumerateTokenVectors(in: line.startIndex..<line.endIndex) { token, range in
                    guard !Task.isCancelled else { return false }
                    if token.count == vector.count, line[range].contains(where: { $0.isLetter || $0.isNumber }) {
                        for index in token.indices { vector[index] += token[index] }
                    }
                    return true
                }
                return vector
            }
        } catch {
            try Task.checkCancellation()
            return []
        }
    }

    nonisolated static func bonuses(question: String, excerpts: [String],
                                    vector: (String) throws -> [Double]) throws -> [Double] {
        func unit(_ text: String) throws -> [Double] {
            try Task.checkCancellation()
            let v = try vector(text)
            let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
            return norm.isFinite && norm > 0 ? v.map { $0 / norm } : []
        }
        let query = try unit(String(question.prefix(320)))
        guard !query.isEmpty else { return [] }
        var scores = [Double]()
        for excerpt in excerpts {
            let passage = try unit(excerpt)
            guard passage.count == query.count else { return [] }
            scores.append(zip(query, passage).reduce(0) { $0 + $1.0 * $1.1 })
        }
        try Task.checkCancellation()
        guard let top = scores.max(), let low = scores.min(), top - low >= 0.015 else { return [] }
        // Bound even a confident preference to less than one lexical point.
        return scores.map { min(0.75, max(0, ($0 - low) * 4)) }
    }
}
