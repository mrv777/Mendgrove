import Foundation
import SwiftUI
import MendgroveCore

/// This scratch space belongs to one open library. Page changes can keep a
/// draft, but switching libraries or quitting always releases it.
@MainActor final class WorkingDrafts {
    var visits: [UUID:VisitDraft] = [:]
    var assistants: [UUID:AssistantDraft] = [:]
    var queries: [UUID:AskHistory] = [:]

    func visit(for id:UUID, index:RecordsIndex) -> VisitDraft? {
        guard var draft = visits[id] else { return nil }
        draft.selected = draft.selected.filter { index.byID[$0]?.personID == id }
        draft.priority = draft.priority.filter { index.byID[$0]?.personID == id }
        return draft
    }

    func assistant(for id:UUID, index:RecordsIndex, requested:Set<UUID>, requestedPage:Int? = nil) -> AssistantDraft? {
        guard let draft = assistants[id],
              (requested.isEmpty && requestedPage == nil) || (requested == draft.selected && requestedPage == draft.page),
              draft.selected == Set(draft.sources.map(\.id)),
              draft.selected.allSatisfy({ index.byID[$0]?.personID == id }),
              draft.sources.allSatisfy({ index.byID[$0.id] == $0 }) else { return nil }
        return draft
    }
}

struct VisitDraft {
    var selected: Set<UUID>
    var priority: Set<UUID>
    var questions: String
    var notes, birth, contacts: Bool
}

/// A server approval is valid only for the exact request the person reviewed.
/// It stays in the open view and never becomes part of a saved draft.
struct ReviewedPrompt: Equatable {
    let person: UUID
    let records: Set<UUID>
    let page: Int?
    let server: ServerChoice
    let question: String
    let excerpts: String
}

struct AssistantDraft {
    var selected: Set<UUID>
    var sources: [Record]
    var provider: ModelProvider
    var question: String
    var goal: WritingTask
    var page: Int?
    var preview: String
    var truncated: Bool
    var output, source, prompt: String
    var saved: UUID?
    var savedContent: String
}

extension EnvironmentValues {
    @Entry var cancelEditor: (() -> Void)? = nil
}

/// The close control, Cancel and Escape take the same path. Saving bypasses it.
private struct DiscardGuard: ViewModifier {
    @Environment(Session.self) private var app
    let changed: Bool
    @State private var confirming = false

    func body(content:Content) -> some View {
        content.environment(\.cancelEditor, {
            if changed { confirming = true }
            else { app.back() }
        })
        .interactiveDismissDisabled(changed || app.saving)
        .confirmationDialog("Discard your changes?",isPresented:$confirming,titleVisibility:.visible) {
            Button("Discard Changes",role:.destructive) { app.back() }
            Button("Keep Editing",role:.cancel) {}
        } message: { Text("The changes you made in this window haven’t been saved.") }
    }
}

extension View {
    func protectEdits(_ changed:Bool) -> some View { modifier(DiscardGuard(changed:changed)) }
}
