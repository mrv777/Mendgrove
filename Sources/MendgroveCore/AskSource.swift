import Foundation

/// The reading and its comparable history are resolved in the same pass as
/// the answer. Never reconstruct the series from the sparsely sampled quotes.
public struct AnswerChart:Sendable {
    public let key:MetricKey
    public let name:String
    public let source:String
    public let result:Record?
    public let trend:Trend
    public let samples:[Record]
}

/// A small excerpt of a saved record. A page number belongs to this record's own document.
/// Measurement links to supporting files are resolved separately in the current profile.
public struct AskSource: Sendable, Hashable {
    public let recordID: UUID
    public let page: Int?
    public let excerpt: String

    public init(recordID: UUID, page: Int? = nil, excerpt: String) {
        self.recordID = recordID
        self.page = page
        self.excerpt = excerpt
    }
}

/// A local calculation or quotation with its supporting records.
public struct AnswerFact: Sendable, Hashable {
    public let text: String
    public let sources: [AskSource]
    public let metric: MetricKey?
    public struct Statistic: Sendable, Hashable {
        public let label: String
        public let value: String
        public let detail: String
    }
    public var statistic: Statistic?
    public var sourceCount: Int?

    public init(text: String, sources: [AskSource], metric: MetricKey? = nil) {
        self.text = text
        self.sources = sources
        self.metric = metric
    }
}
