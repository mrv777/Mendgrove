import SwiftUI
import MendgroveCore

/// Offline Markdown reading view. The neighboring Text tab retains the original
/// transcript, including markup, and provides search and full-document copying.
struct MarkdownViewer: View {
    let text: String
    @State private var document: MarkdownDocument?
    @State private var failure = false
    @State private var sections = false
    @State private var size = 15

    init(text: String) { self.text = text }

    var body: some View {
        Group {
            if let document, !document.blocks.isEmpty {
                reading(document)
            } else if failure || document != nil {
                ContentUnavailableView(failure ? "Use the Text tab" : "No text to display",
                                       systemImage: "doc.plaintext",
                                       description: failure ? Text("This report is too large for formatted reading.") : nil)
            } else {
                ProgressView("Preparing report…").controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.panel)
        .environment(\.openURL, OpenURLAction { _ in .discarded })
        .task(id: text) {
            document = nil
            failure = false
            sections = false
            let source = text
            let task = Task.detached(priority: .userInitiated) { try MarkdownDocument(source) }
            do {
                let value = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: { task.cancel() }
                try Task.checkCancellation()
                document = value
            } catch {
                if !Task.isCancelled { failure = true }
            }
        }
    }

    private func reading(_ doc: MarkdownDocument) -> some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if !doc.headings.isEmpty {
                        Button { sections.toggle() } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "list.bullet.indent").foregroundStyle(Palette.mint)
                                Text("Sections").fontWeight(.medium)
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.text)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("Jump to a heading")
                        .popover(isPresented: $sections, arrowEdge: .bottom) {
                            MarkdownOutline(headings: doc.headings) { id in
                                sections = false
                                proxy.scrollTo(id, anchor: .top)
                            }
                        }
                    } else {
                        Button { proxy.scrollTo(0, anchor: .top) } label: {
                            Label("Top", systemImage: "arrow.up.to.line")
                        }.buttonStyle(.plain).help("Return to the beginning")
                    }
                    Spacer(minLength: 4)
                    ControlGroup {
                        Button { size -= 1 } label: { Image(systemName: "minus") }
                            .disabled(size <= 12).accessibilityLabel("Smaller text").help("Smaller text")
                        Button { size = 15 } label: {
                            Text("\(Int((Double(size) * 100 / 15).rounded()))%").monospacedDigit().frame(width: 43)
                        }.help("Reset text size").accessibilityLabel("Reset text size")
                        Button { size += 1 } label: { Image(systemName: "plus") }
                            .disabled(size >= 22).accessibilityLabel("Larger text").help("Larger text")
                    }.controlSize(.small)
                }
                .foregroundStyle(Palette.ink).padding(.horizontal, 16).frame(height: 39)
                Divider()
                GeometryReader { bounds in
                    let width = min(760, max(128, bounds.size.width - (bounds.size.width < 500 ? 36 : 58)))
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(doc.blocks) { item in
                                MarkdownBlock(block: item, width: width, size: CGFloat(size))
                                    .id(item.id)
                            }
                        }
                        .frame(width: width, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 7).padding(.bottom, 38)
                        .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

private struct MarkdownOutline: View {
    let headings: [MarkdownDocument.Heading]
    let select: (Int) -> Void
    @State private var search = ""
    @State private var hovered: Int?

    private var matches: [MarkdownDocument.Heading] {
        search.isEmpty ? headings : headings.filter { $0.title.plain.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Jump to section").font(.headline)
                Spacer()
                Button("Top") { select(0) }.buttonStyle(.link)
            }.padding(.horizontal, 6)
            if headings.count > 8 {
                TextField("Find a heading", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if let first = matches.first { select(first.id) } }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if matches.isEmpty { Text("No matching headings").foregroundStyle(.secondary).padding(8) }
                    ForEach(matches) { item in
                        Button { select(item.id) } label: {
                            Text(verbatim: item.title.plain)
                                .font(.system(size: 13, weight: item.level <= 2 ? .semibold : .regular))
                                .multilineTextAlignment(.leading).lineLimit(3)
                                .padding(.leading, CGFloat(min(item.level - 1, 3)) * 11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .background(hovered == item.id ? Palette.mint.opacity(0.12) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(item.title.plain)
                            .onHover { over in hovered = over ? item.id : nil }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 302, height: min(370, 78 + CGFloat(headings.count) * 40))
    }
}

struct MarkdownBlock: View {
    let block: MarkdownDocument.Block
    let width, size: CGFloat

    var body: some View {
        content
            .foregroundStyle(Palette.ink)
            .frame(width: width, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        switch block.kind {
        case .heading(let heading):
            let level = heading.level
            let headingSize = size * (level == 1 ? 1.79 : level == 2 ? 1.36 : level == 3 ? 1.16 : 1.03)
            MarkdownLine(line: heading.title, size: headingSize, weight: level == 1 ? .bold : .semibold, rounded: true)
                .padding(.top, block.id == 0 ? 11 : level < 3 ? 19 : 13)
                .padding(.bottom, 3)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let line):
            MarkdownLine(line: line, size: size).padding(.top, 8).padding(.bottom, 4)
        case .list(let marker, let depth, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker).monospacedDigit().font(.system(size: size, weight: .medium))
                    .foregroundStyle(Palette.mint).frame(minWidth: 13, alignment: .trailing)
                MarkdownLine(line: text, size: size)
            }
            .padding(.leading, CGFloat(depth) * size + 2).padding(.vertical, 4)
        case .quote(let title, let line):
            VStack(alignment: .leading, spacing: 5) {
                if let title {
                    Text(verbatim: title).font(.system(size: size - 1, weight: .semibold))
                        .foregroundStyle(Palette.mint)
                }
                if !line.plain.isEmpty { MarkdownLine(line: line, size: size) }
            }
            .padding(.horizontal, 15).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.mint.opacity(0.065))
            .overlay(alignment: .leading) { Rectangle().fill(Palette.mint).frame(width: 3) }
            .clipShape(RoundedRectangle(cornerRadius: 7)).padding(.vertical, 9)
        case .code(let text):
            Text(verbatim: text)
                .font(.system(size: size * 0.9, design: .monospaced)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.recessed, in: RoundedRectangle(cornerRadius: 8)).padding(.vertical, 9)
        case .rule:
            Divider().padding(.vertical, 14)
        case .table(let table):
            MarkdownTable(table: table, width: width, size: max(12, size - 1.5)).padding(.vertical, 10)
        }
    }
}

private struct MarkdownLine: View {
    let line: MarkdownDocument.Line
    let size: CGFloat
    var weight: Font.Weight = .regular
    var rounded = false

    private var styled: Text {
        if line.spans.isEmpty { return Text(verbatim: line.plain) }
        var result = AttributedString()
        for span in line.spans {
            var text = AttributedString(span.value)
            if span.strong { text.inlinePresentationIntent = .stronglyEmphasized }
            if span.emphasis { text.inlinePresentationIntent = (text.inlinePresentationIntent ?? []).union(.emphasized) }
            if span.struck { text.strikethroughStyle = .single }
            if span.code {
                text.font = .system(size: size * 0.92, weight: .medium, design: .monospaced)
                text.backgroundColor = Palette.recessed
            }
            result.append(text)
        }
        return Text(result)
    }

    var body: some View {
        styled.font(.system(size: size, weight: weight, design: rounded ? .rounded : .default))
            .lineSpacing(rounded ? 2 : max(2, size * 0.24))
            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
    }
}

private struct MarkdownTable: View {
    let table: MarkdownDocument.Table
    let width, size: CGFloat

    var body: some View {
        let widths = table.widths(available: width, fontSize: size)
        let total = widths.reduce(0, +)
        if total > width + 0.5 {
            VStack(alignment: .leading, spacing: 6) {
                Label("Scroll for all \(widths.count) columns", systemImage: "arrow.left.and.right")
                    .font(.caption).foregroundStyle(Palette.text)
                ScrollView(.horizontal) {
                    rows(widths).frame(width: total).padding(.bottom, 10)
                }
            }
        } else {
            rows(widths)
        }
    }

    private func rows(_ widths: [Double]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(table.rows.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(widths.indices, id: \.self) { col in
                        let alignment = table.alignments[col]
                        MarkdownLine(line: table.rows[index][col], size: size, weight: index == 0 ? .semibold : .regular)
                            .monospacedDigit()
                            .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
                            .padding(.horizontal, 9)
                            .frame(width: widths[col], alignment: alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
                    }
                }
                .padding(.vertical, 8)
                .background(index == 0 ? Palette.mint.opacity(0.095) : index.isMultiple(of: 2) ? Palette.recessed.opacity(0.48) : .clear)
                .overlay(alignment: .top) { if index > 0 { Divider() } }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line) }
    }
}
