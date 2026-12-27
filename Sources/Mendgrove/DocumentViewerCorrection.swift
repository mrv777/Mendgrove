import AppKit
import MendgroveCore
import SwiftUI

/// Hold the page and revision fixed while a search in the viewer finishes.
struct ViewerCorrection: Sendable, Identifiable {
    let id = UUID()
    let recordID: UUID
    let revision: UUID
    let page: ViewerPage
    let bytes: Data
    let saved: String
    let initial: String
    let capacity: Int
    let temporary: Bool
    let compare: Bool

    func prepare(_ text: String, in snapshot: LoadedLibrary) async throws -> (library: Library, readings: [ScanCandidate]) {
        guard snapshot.index.id == revision, var row = snapshot.index.byID[recordID],
              let document = row.document else { throw LibraryError.stale }
        let updated = try ScanCorrection.replacing(text, on: page.number, in: document, original: bytes)
        try Task.checkCancellation()
        row.document = updated
        var library = snapshot.library
        library.upsert(row)
        return (library, ScanReader.candidates(in: updated.pages))
    }
}

struct ViewerCorrectionSheet: View {
    @Environment(Session.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: ViewerCorrection
    let reader: DocumentReader
    @State private var draft: String
    @State private var image: CGImage?
    @State private var zoom = ViewerZoom()
    @State private var previewDone = false
    @State private var busy = false
    @State private var discard = false
    @State private var issue: String?

    init(request: ViewerCorrection, reader: DocumentReader) {
        self.request = request
        self.reader = reader
        _draft = State(initialValue: request.initial)
    }

    private var size: CGSize {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        return CGSize(width: min(request.compare ? 914 : 640, max(560, screen.width - 105)),
                      height: min(592, max(360, screen.height - 155)))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SymbolTile(name: "square.and.pencil", tint: Palette.mint, size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Edit search text · Page \(request.page.number)").font(.rounded(18, .semibold))
                    Text("Saving updates this page’s searchable text. The original file and linked records stay unchanged.")
                        .smallLabel().wrapText()
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 20).padding(.vertical, 16)
            Divider()
            HStack(spacing: 0) {
                if request.compare {
                    comparison
                    Divider()
                }
                VStack(spacing: 0) {
                    HStack {
                        Text(request.temporary ? "New scan · Unsaved" : "Search text")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        let excess = draft.utf8.count - request.capacity
                        if excess > 0 {
                            Text("\(excess) bytes over 2 MB limit").font(.caption).foregroundStyle(Palette.orange)
                        } else if excess > -100_000 {
                            Text("\(-excess) bytes left").smallLabel()
                        }
                    }.padding(.horizontal, 16).frame(height: 39).background(Palette.canvas)
                    Divider()
                    PlainTranscriptEditor(draft: $draft)
                }.frame(maxWidth: .infinity)
            }
            Divider()
            HStack(spacing: 12) {
                if let issue {
                    Text(issue).font(.callout).foregroundStyle(Palette.orange).wrapText()
                } else if draft.isEmpty && !request.saved.isEmpty {
                    Text("Saving clears the search text on this page.").smallLabel().wrapText()
                } else if app.isSample {
                    Text("Changes stay in this sample session.").smallLabel().wrapText()
                }
                Spacer(minLength: 0)
                if busy { ProgressView().controlSize(.small) }
                Button("Cancel") {
                    if draft != request.initial { discard = true } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                .confirmationDialog("Discard your changes to this page?", isPresented: $discard, titleVisibility: .visible) {
                    Button("Discard changes", role: .destructive) { dismiss() }
                    Button("Keep editing", role: .cancel) {}
                }
                Button("Save search text", action: save)
                    .buttonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                    .disabled(draft == request.saved || draft.utf8.count > request.capacity)
            }.padding(.horizontal, 20).padding(.vertical, 15)
        }
        .frame(width: size.width, height: size.height)
        .background(Palette.panel).disabled(busy)
        .interactiveDismissDisabled(busy || draft != request.initial)
    }

    private var comparison: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(request.page.adjusted ? "Adjusted preview" : "Original page").font(.callout.weight(.semibold))
                Spacer()
                ControlGroup {
                    Button { zoom.change(.smaller) } label: { Image(systemName: "minus") }
                        .help("Zoom out").accessibilityLabel("Zoom out")
                    Button("Fit") { zoom.change(.fit) }.help("Fit page")
                    Button { zoom.change(.larger) } label: { Image(systemName: "plus") }
                        .help("Zoom in").accessibilityLabel("Zoom in")
                }.controlSize(.small).disabled(image == nil)
            }.padding(.horizontal, 16).frame(height: 39).background(Palette.canvas)
            Divider()
            ZStack {
                Palette.recessed
                if let image {
                    DocumentPhotoCanvas(image: image, zoom: zoom)
                } else if previewDone {
                    Text("Page preview unavailable").smallLabel()
                } else { ProgressView().controlSize(.small) }
            }.clipped()
        }.frame(width: floor(size.width * 0.49))
        .task {
            let preview = await reader.comparisonImage(for: request.page)
            guard !Task.isCancelled else { return }
            image = preview
            previewDone = true
        }
    }

    private func save() {
        guard !busy, reader.canUseText else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                let updated = try await request.prepare(draft, in: app.state)
                guard await app.commit(updated.library, toast: "Search text saved", expected: request.revision) else {
                    issue = app.alert ?? "Couldn’t save the text. Please try again."
                    return
                }
                reader.savedText(page: request.page.number, readings: updated.readings)
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}

/// Disable typographic substitutions that could silently change values or units.
private struct PlainTranscriptEditor: NSViewRepresentable {
    @Binding var draft: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        let text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($draft) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textContainerInset = NSSize(width: 14, height: 14)
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainer?.widthTracksTextView = true
        view.isHorizontallyResizable = false
        view.string = draft
        view.delegate = context.coordinator
        view.layoutManager?.allowsNonContiguousLayout = true
        view.setAccessibilityLabel("Edit search text")
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
