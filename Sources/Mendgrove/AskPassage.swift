import SwiftUI
import MendgroveCore

/// Display indexed Markdown as a small reading excerpt. The source, search
/// transcript, quotations and copies remain the original plain text.
struct AskPassage:View {
    let source:AskSource
    @Environment(Session.self) private var app
    @State private var parsed:MarkdownDocument?
    @State private var width:CGFloat = 350

    var body:some View {
        Group {
            if let parsed,!parsed.blocks.isEmpty {
                VStack(alignment:.leading,spacing:1) {
                    ForEach(parsed.blocks) { block in
                        MarkdownBlock(block:block,width:width,size:13.5)
                    }
                }
            } else {
                Text(verbatim:source.excerpt).font(.system(size:14)).lineSpacing(2.5)
                    .foregroundStyle(Palette.ink).wrapText()
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .textSelection(.enabled)
        .onGeometryChange(for:CGFloat.self) { floor($0.size.width) } action: { value in
            if value > 100 { width = value }
        }
        .task(id:source) {
            parsed = nil
            guard source.page != nil,app.index.byID[source.recordID]?.document?.isMarkdown == true else { return }
            let value = source.excerpt
            let item = await Task.detached { try? MarkdownDocument(Self.tablePresentation(value)) }.value
            if !Task.isCancelled { parsed = item }
        }
    }
    /// The passage index omits purely decorative divider rows, which
    /// Markdown needs to distinguish a table from a paragraph. Only restore
    /// the divider for equal-width pipe-delimited rows. Never infer a cell.
    nonisolated static func tablePresentation(_ text:String) -> String {
        var lines = text.components(separatedBy:"\n")
        func columns(_ row:String) -> Int {
            let stripped = row.trim
            guard stripped.hasPrefix("|"),stripped.hasSuffix("|"),!stripped.contains("\\|") else { return 0 }
            return max(0,stripped.filter { $0 == "|" }.count - 1)
        }
        guard let i = lines.firstIndex(where:{ columns($0) >= 2 }),i+1 < lines.count else { return text }
        let count = columns(lines[i])
        guard count <= 12,lines[i...].allSatisfy({ columns($0) == count }),
              lines[i+1].contains(where:{ $0.isLetter || $0.isNumber }) else { return text }
        lines.insert("|"+String(repeating:" --- |",count:count),at:i+1)
        return lines.joined(separator:"\n")
    }
}
