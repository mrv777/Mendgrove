import Foundation

/// SAX parsing keeps large exports off the heap. Only a bounded prolog is
/// inspected and skipped, so even Apple's embedded DTD is never evaluated.
final class StructuredXML: NSObject, XMLParserDelegate {
    static let prologLimit = 128 * 1024
    private let drafts = ImportDrafts()
    private var healthOnly = false
    private var health: StructuredHealth?
    private var cda: StructuredCDA?
    private var failure: Error?
    private var depth = 0
    private var nodes = 0

    static func read(_ url: URL) throws -> StructuredResult {
        guard let stream = InputStream(url: url) else { throw ImportIssue.xml }
        stream.open()
        defer { stream.close() }
        var prefix = [UInt8](repeating: 0, count: prologLimit)
        let count = stream.read(&prefix, maxLength: prefix.count)
        guard count > 0 else { throw ImportIssue.xml }
        let offset = try rootOffset(Data(prefix.prefix(count)))
        guard stream.setProperty(NSNumber(value: offset), forKey: .fileCurrentOffsetKey) else {
            throw ImportIssue("Copy this XML file to a local folder and try again.")
        }
        return try parse(stream, healthOnly: false)
    }

    /// The stream starts at the root element. The caller checks the prolog first.
    static func parse(_ stream: InputStream, healthOnly: Bool) throws -> StructuredResult {
        let parser = XMLParser(stream: stream)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.shouldProcessNamespaces = true
        let reader = StructuredXML()
        reader.healthOnly = healthOnly
        parser.delegate = reader
        let success = parser.parse()
        try Task.checkCancellation()
        if let failure = reader.failure { throw failure }
        guard success, reader.depth == 0, reader.nodes > 0, parser.parserError == nil else {
            throw ImportIssue("Malformed XML near line \(parser.lineNumber). No entries were imported.")
        }
        try reader.health?.finish()
        return try reader.drafts.result()
    }

    static func rootOffset(_ bytes: Data) throws -> Int {
        var i = bytes.starts(with: [239, 187, 191]) ? 3 : 0
        var hasDTD = false
        func skip(_ marker: String) throws -> Int {
            guard let range = bytes[i...].range(of: Data(marker.utf8)) else { throw ImportIssue.xml }
            return range.upperBound
        }
        while i < bytes.count {
            try Task.checkCancellation()
            if [9, 10, 13, 32].contains(bytes[i]) { i += 1; continue }
            if bytes[i...].starts(with: "<?".utf8) { i = try skip("?>"); continue }
            if bytes[i...].starts(with: "<!--".utf8) { i = try skip("-->"); continue }
            if !hasDTD && bytes[i...].starts(with: "<!DOCTYPE HealthData".utf8) {
                let end = try skip("]>")
                guard let dtd = String(data: bytes[i..<end], encoding: .utf8),
                      dtd.contains("["), !dtd.contains("<!ENTITY"), !dtd.contains("SYSTEM"),
                      !dtd.contains("PUBLIC"), !dtd.contains("%") else {
                    throw ImportIssue("XML entity declarations and external references are unsupported.")
                }
                i = end
                hasDTD = true
                continue
            }
            guard i + 1 < bytes.count, bytes[i] == 60,
                  (65...90).contains(bytes[i + 1]) || (97...122).contains(bytes[i + 1]) else {
                throw ImportIssue.xml
            }
            return i
        }
        throw ImportIssue.xml
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributesDict: [String: String]) {
        guard failure == nil else { return }
        do {
            depth += 1
            nodes += 1
            if nodes & 255 == 0 { try Task.checkCancellation() }
            guard depth <= 64, nodes <= 60_000_000, attributesDict.count <= 128,
                  name.utf8.count <= 512 else { throw ImportIssue.limit }
            if depth == 1 {
                switch name {
                case "HealthData": health = StructuredHealth(drafts: drafts)
                case "ClinicalDocument" where !healthOnly: cda = StructuredCDA(drafts: drafts)
                case "ClinicalDocument": throw ImportIssue("The ZIP must contain an Apple Health export.xml file.")
                default: throw ImportIssue.xml
                }
            } else if let health {
                try health.start(name, attributes: attributesDict, depth: depth)
            } else if let cda {
                try cda.start(name, attributes: attributesDict)
            }
        } catch {
            failure = error
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard failure == nil else { return }
        do {
            if depth > 1 { try health?.end(name, depth: depth) }
            if depth > 1 { try cda?.end(name) }
            depth -= 1
        } catch {
            failure = error
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard failure == nil else { return }
        do {
            if Task.isCancelled { throw CancellationError() }
            try cda?.characters(string)
        }
        catch {
            failure = error
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        failure = ImportIssue.xml
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String,
                publicID: String?, systemID: String?) {
        failure = ImportIssue.xml
        parser.abortParsing()
    }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        failure = ImportIssue.xml
        parser.abortParsing()
        return nil
    }
}
