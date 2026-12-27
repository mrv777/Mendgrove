import SwiftUI
import MendgroveCore

struct HealthPage: View {
    @Environment(Session.self) var app
    @State private var kind: Kind?
    var profile: Person { app.person }
    var body: some View {
        PageFrame(spacing:18) {
            ScreenHeading("Health details","Medical history, care contacts and important information.") {
                Button { app.present(.report(true)) } label: { Label("Emergency card",systemImage:"staroflife.fill") }
                    .buttonStyle(ActionButtonStyle(filled:false))
                Menu {
                    ForEach(Kind.health) { value in
                        Button { app.new(value) } label: { Label(value.label,systemImage:value.symbol) }
                    }
                } label: { Label("Add record",systemImage:"plus") }
                    .menuStyle(.borderlessButton).fixedSize().padding(.horizontal,13).padding(.vertical,9).background(Palette.mint.opacity(0.09),in:Capsule())
            }
            VStack(alignment:.leading,spacing:16) {
                HStack(spacing:13) {
                    Avatar(person:profile,size:53)
                    VStack(alignment:.leading,spacing:4) {
                        Text(profile.name).font(.rounded(21,.bold)).lineLimit(2)
                        Text([profile.relationship,profile.age].compactMap { $0 }.joined(separator:"  ·  ")).foregroundStyle(Palette.text)
                    }
                    Spacer()
                    TextAction("Edit profile",symbol:"pencil") { app.present(.person(profile)) }
                }
                Divider()
                LazyVGrid(columns:[GridItem(.adaptive(minimum:155),spacing:18,alignment:.topLeading)],alignment:.leading,spacing:13) {
                    info("Date of birth",profile.birthDate?.fullDay ?? "")
                    info("Blood type",profile.bloodType)
                    info("Primary clinician",profile.doctor,phone:profile.doctorPhone)
                    info("Emergency contact",profile.emergencyName,phone:profile.emergencyPhone)
                }
                if !profile.notes.trim.isEmpty { Text(profile.notes).wrapText().textSelection(.enabled) }
            }.surface()
            if let kind {
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        TextAction("All categories",symbol:"chevron.left") { self.kind = nil }
                        Spacer()
                        Button { app.new(kind) } label: { Label("Add \(kind.label.lowercased())",systemImage:"plus") }
                            .buttonStyle(ActionButtonStyle(compact:true))
                    }
                    GroupTitle(kind.plural)
                    details(kind)
                }.surface()
            } else {
                HStack(alignment:.top,spacing:15) {
                    section(.allergy)
                    section(.condition)
                }
                VStack(alignment:.leading,spacing:13) {
                    GroupTitle("History & contacts")
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:252),spacing:12)],spacing:12) {
                        ForEach(Kind.health.filter { ![.allergy,.condition].contains($0) }) { type in
                            Button { kind = type } label: {
                                HStack(spacing:11) {
                                    SymbolTile(name:type.symbol,tint:type.tint,size:37)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(type.plural).font(.system(size:14,weight:.semibold)).lineLimit(1)
                                        let entries = app.index.byKind[type] ?? []
                                        Text(entries.first?.title ?? "No records").smallLabel().lineLimit(1)
                                    }
                                    Spacer()
                                    Text("\((app.index.byKind[type] ?? []).count)").smallLabel()
                                    Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                                }.surface(15,radius:14)
                            }.buttonStyle(.plain).contextMenu { Button("Add \(type.label.lowercased())…") { app.new(type) } }
                        }
                    }
                }
            }
        }
    }
    func info(_ name: String,_ value: String,phone: String = "") -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(name).smallLabel()
            Text(value.or("Not recorded")).font(.system(size:14,weight:.medium))
                .foregroundStyle(value.trim.isEmpty ? Palette.text : Palette.ink)
                .wrapText().textSelection(.enabled)
            if !phone.trim.isEmpty { Text(phone).foregroundStyle(Palette.text).textSelection(.enabled) }
        }
    }
    func section(_ type: Kind) -> some View {
        let rows = app.index.byKind[type] ?? []
        let active = rows.filter(\.isOpen)
        return VStack(alignment:.leading,spacing:9) {
            GroupTitle(type.plural) {
                Button { app.new(type) } label: { Image(systemName:"plus.circle.fill").foregroundStyle(type.tint).font(.system(size:17)) }
                    .buttonStyle(.plain).controlHelp("Add \(type.label.lowercased())")
            }
            if active.isEmpty { Text("No active records entered.").foregroundStyle(Palette.text).padding(.vertical,17) }
            else {
                ForEach(Array(active.prefix(3))) { row in RecordCell(row:row,hideDate:true) }
            }
            if rows.count > 3 || active.count != rows.count {
                TextAction("See all (\(rows.count))",symbol:"chevron.right") { kind = type }
            }
        }.surface(17)
    }
    @ViewBuilder func details(_ type: Kind) -> some View {
        let rows = app.index.byKind[type] ?? []
        if rows.isEmpty {
            EmptyMessage(type.symbol,"No \(type.plural.lowercased()) recorded","Use Add to include details and connect a source document.")
        } else {
            LazyVStack(spacing:0) {
                ForEach(rows) { row in
                    HStack {
                        RecordCell(row:row)
                        if type.isOngoing && !row.isOpen { Badge("Inactive") }
                    }
                    if row.id != rows.last?.id { Divider() }
                }
            }
        }
    }
}
