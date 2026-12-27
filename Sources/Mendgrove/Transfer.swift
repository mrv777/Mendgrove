import SwiftUI
import MendgroveCore

struct TransferPanel:View {
    @Environment(Session.self) var app
    let id:UUID
    @State private var flow = TransferFlow()

    var body: some View {
        let plan = flow.plan
        let target = flow.target
        let scope = Binding(get: { flow.grouped }, set: { flow.prepare(id, withSource: $0, in: app) })
        VStack(spacing:0) {
            PanelHeader(title:"Move to another profile",context:"For records filed under the wrong person.")
            ScrollView {
                VStack(alignment:.leading,spacing:17) {
                    if let row = app.index.byID[id] {
                        HStack(spacing:12) {
                            SymbolTile(name:row.kind.symbol,tint:row.kind.tint)
                            VStack(alignment:.leading,spacing:4) {
                                Text(row.title).font(.headline).lineLimit(3)
                                Text("\(row.date.fullDay) · \(row.kind.label)").smallLabel()
                            }
                            Spacer(minLength:4)
                        }.surface(14,radius:14)
                        HStack(spacing:14) {
                            VStack(alignment:.leading,spacing:9) {
                                Text("From").smallLabel()
                                Label { Text(app.person.name).fontWeight(.medium).lineLimit(2) } icon: { Avatar(person:app.person,size:31) }
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            Image(systemName:"arrow.right").foregroundStyle(Palette.mint).padding(.top,20)
                            LabeledField("Move to") {
                                OptionMenu(target.flatMap { app.library.person($0) }?.name ?? "Choose a person") {
                                    ForEach(app.library.active.filter { $0.id != app.person.id }) { person in
                                        Button("\(person.name) · \(person.relationship)") { flow.select(person.id) }
                                    }
                                }
                            }
                        }
                        if row.sourceID != nil {
                            Toggle("Move the source and all its linked records together",isOn: scope)
                                .toggleStyle(.checkbox)
                                .help("Turn this off to leave the original with this person. A file keeps its own linked entries.")
                        }
                        if let plan {
                            VStack(alignment:.leading,spacing:9) {
                                if plan.detaching {
                                    Label(plan.entries.count > 1 ? "This file and its linked entries will move. The link to the parent study will be removed." : "Only “\(row.title)” will move. Its link to the original will be removed.",systemImage:"link")
                                        .foregroundStyle(Palette.orange).wrapText()
                                } else if plan.grouped {
                                    let count = plan.entries.count-1
                                    Label(count == 0 ? "One original file" : "Original and \(count.formatted()) linked \(count == 1 ? "record":"records")",systemImage:"paperclip").font(.headline)
                                    if let source = plan.source {
                                        Text(source.title).fontWeight(.medium).wrapText()
                                    }
                                    ForEach(plan.entries.dropFirst().prefix(4)) { linked in
                                        Text("•  \(linked.title)  ·  \(linked.date.fullDay)").smallLabel().lineLimit(2)
                                    }
                                    if count > 4 { Text("And \((count-4).formatted()) more").smallLabel() }
                                    if plan.archivedCount > 0 { Text("\(plan.archivedCount) deleted items will stay in Recently deleted under the new profile.").smallLabel().wrapText() }
                                } else {
                                    Label("This record will move with its details and history.",systemImage:"arrow.right").wrapText()
                                }
                                if plan.separatesRecurrence {
                                    Text("Other occurrences stay on the original profile. The repeat link between profiles will end.").font(.callout).foregroundStyle(Palette.orange).wrapText()
                                }
                            }.surface(15,radius:14)
                            if let target,let destination = app.library.person(target) {
                                Label("This removes the selected items from \(app.person.name) and opens \(destination.name)’s profile.",systemImage:"info.circle").smallLabel().wrapText()
                            }
                        } else if flow.issue == nil { ProgressView("Checking linked records…").frame(maxWidth:.infinity) }
                    } else { Text("This record is no longer available.") }
                    if let issue = flow.issue { Text(issue).foregroundStyle(Palette.coral).wrapText() }
                }.padding(22)
            }
            PanelFooter {
                if flow.moving { ProgressView().controlSize(.small) }
                let count = plan?.entries.count ?? 0
                Button(count > 1 ? "Move \(count.formatted()) items" : "Move record") { flow.move(in: app) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!flow.canMove(in: app))
            }
        }.frame(width:529,height:min(sheetHeight,553)).background(Palette.canvas)
            .disabled(flow.moving).interactiveDismissDisabled(flow.moving)
            .onAppear { flow.prepare(id, withSource: flow.grouped, in: app) }
            .onDisappear { flow.cancel() }
    }
}

/// The grouping shown for a move is part of the authorization to commit it.
/// Changing it invalidates the review synchronously, even before SwiftUI redraws.
@MainActor @Observable
final class TransferFlow {
    private struct Request: Equatable {
        let panel, revision, record: UUID
        let withSource: Bool

        @MainActor func matches(_ app: Session) -> Bool {
            app.phase == .ready && app.panels.last?.id == panel && app.index.id == revision &&
                app.index.byID[record]?.personID == app.person.id
        }
    }

    private enum Phase {
        case idle
        case preparing(Request)
        case ready(Request, TransferPlan, issue: String?)
        case moving(TransferPlan)
        case failed(String)
    }
    private var phase = Phase.idle
    private(set) var grouped = true
    private(set) var target: UUID?
    @ObservationIgnored private var preparation: Task<Void, Never>?

    var plan: TransferPlan? {
        switch phase {
        case .ready(_, let value, _), .moving(let value): value
        default: nil
        }
    }
    var issue: String? {
        switch phase {
        case .ready(_, _, let message): message
        case .failed(let message): message
        default: nil
        }
    }
    var moving: Bool { if case .moving = phase { true } else { false } }

    func select(_ id: UUID) {
        guard !moving, target != id else { return }
        target = id
        if case let .ready(request, plan, _) = phase {
            phase = .ready(request, plan, issue: nil)
        }
    }

    func prepare(_ id: UUID, withSource: Bool, in app: Session) {
        guard !moving else { return }
        cancel()
        grouped = withSource
        guard let panel = app.panels.last, case .transfer(id) = panel.value else { return }
        let request = Request(panel: panel.id, revision: app.index.id, record: id, withSource: withSource)
        guard request.matches(app) else { phase = .failed(LibraryError.stale.localizedDescription); return }
        phase = .preparing(request)
        let data = app.library
        preparation = Task {
            let job = Task.detached(priority: .userInitiated) {
                try TransferPlan(in: data, id: id, withSource: withSource)
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: { job.cancel() }
                guard !Task.isCancelled, case .preparing(request) = phase else { return }
                guard request.matches(app) else { throw LibraryError.stale }
                phase = .ready(request, result, issue: nil)
            } catch {
                guard !Task.isCancelled, case .preparing(request) = phase else { return }
                phase = .failed(error.localizedDescription)
            }
            preparation = nil
        }
    }

    func cancel() {
        guard !moving else { return }
        preparation?.cancel()
        preparation = nil
        phase = .idle
    }

    func canMove(in app: Session) -> Bool {
        guard case .ready(let request, _, _) = phase, let target,
              target != app.person.id, app.library.person(target)?.archived == false else { return false }
        return request.matches(app) && request.withSource == grouped
    }

    func move(in app: Session) {
        guard canMove(in: app), case let .ready(request, plan, _) = phase, let target else { return }
        phase = .moving(plan)
        Task {
            do {
                let next = try await Task.detached(priority: .userInitiated) { try plan.moving(to: target) }.value
                guard request.matches(app) else { throw LibraryError.stale }
                let name = next.person(target)?.name ?? "profile"
                if await app.commit(next, selecting: target, toast: "Moved to \(name)", expected: request.revision) {
                    phase = .idle
                    guard app.panels.last?.id == request.panel else { return }
                    app.dismiss()
                    app.navigate(plan.record.document == nil ? .timeline : .documents)
                } else {
                    phase = .ready(request, plan, issue: nil)
                }
            } catch {
                phase = request.matches(app) ? .ready(request, plan, issue: error.localizedDescription)
                                             : .failed(LibraryError.stale.localizedDescription)
            }
        }
    }
}
