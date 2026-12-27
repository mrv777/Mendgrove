import SwiftUI
import MendgroveCore

struct AskIdea:Identifiable {
    var id:String { question }
    let title:String
    let question:String
    let icon:String
    let color:Color
    var record:UUID?
    init(_ title:String,_ question:String,_ icon:String,_ color:Color,record:UUID? = nil) {
        self.title = title
        self.question = question
        self.icon = icon
        self.color = color
        self.record = record
    }

    static func list(index:RecordsIndex,scope:AskScope,now:Date) -> [Self] {
        if !scope.reportIDs.isEmpty {
            return [scope.reportIDs.count == 2 ?
                    Self("Compare","What changed between these two lab reports?","rectangle.split.2x1",Palette.blue) :
                    Self("Key points","Summarize this lab report.","text.alignleft",Palette.mint),
                    Self("Reported limits","Which results were outside the reported range?","testtube.2",Palette.orange)]
        }
        if !scope.isProfile {
            let item = scope.records.count == 1 ? scope.records.first.flatMap { index.byID[$0] } : nil
            let name = scope.page != nil ? "this page" : item?.document != nil ? "this file" : "this selection"
            var options = [
                Self("Key points","Summarize \(name) in plain English.","text.alignleft",Palette.mint),
                Self("Follow-up","What does \(name) say about follow-up?","calendar",Palette.blue)
            ]
            if item?.detail?.keyForm == "lab report" {
                options.append(Self("Reported limits","Which results were outside the reported range?","testtube.2",Palette.orange))
            } else {
                options.append(Self("For a visit","Help me prepare for a visit using \(name).","list.clipboard",Palette.indigo))
            }
            return options
        }
        var entries:[Self] = []
        var discovered = Set<String>()
        for row in index.records.prefix(2000) where LabReportIndex.includes(row,in:index) {
            discovered.insert(Day.key(row.date))
            if discovered.count >= 2 { break }
        }
        if discovered.count > 1 {
            entries.append(Self("Lab results","What changed between my last two lab reports?","testtube.2",Palette.blue))
        } else if !discovered.isEmpty {
            entries.append(Self("Lab results","Summarize my latest lab report.","testtube.2",Palette.blue))
        }
        if let record = index.documents.first(where:{ $0.document?.study == nil && $0.document?.pages.contains(where:{ !$0.isEmpty }) == true }) {
            entries.append(Self("Document","Summarize this file in plain English.","doc.text",Palette.indigo,record:record.id))
        }
        if let values = index.series.first(where:{ $0.rows.count > 1 && $0.title.count < 45 && $0.latest.lab == nil }) {
            entries.append(Self("Measurements","How has my \(values.title.lowercased()) changed?","chart.xyaxis.line",Palette.mint))
        }
        if index.byKind[.visit]?.contains(where:{$0.date <= now}) == true {
            entries.append(Self("Visit prep","What changed since my last visit?","list.clipboard",Palette.violet))
        }
        if discovered.count > 0 {
            entries.append(Self("Reported limits","Which results were outside the reported range?","list.bullet.rectangle",Palette.orange))
        }
        if index.medications.contains(where:\.isOpen) {
            entries.append(Self("Medications","Which medications are marked active?","pills.fill",Palette.violet))
        }
        if !index.upcoming.isEmpty { entries.append(Self("Calendar","What’s coming up on my calendar?","calendar",Palette.coral)) }
        if index.byKind[.immunization]?.isEmpty == false {
            entries.append(Self("Immunizations","What vaccines are on file?","syringe.fill",Palette.indigo))
        }
        if index.byKind[.familyHistory]?.isEmpty == false {
            entries.append(Self("Family history","What does my family history include?","person.2.fill",Palette.violet))
        }
        if entries.count < 4 {
            entries.append(Self("Overview","Summarize my recent records.","text.alignleft",Palette.mint))
        }
        if entries.count < 4 {
            entries.append(Self("For a visit","Help me prepare for my next visit.","list.clipboard",Palette.indigo))
        }
        return Array(entries.prefix(6))
    }
}

struct AskIdeas: View {
    let desk:AskController
    @Environment(Session.self) private var app
    @State private var ideas = [AskIdea]()
    @State private var offset = 0
    struct Key:Hashable { let id:UUID; let scope:AskScope }
    var body:some View {
        VStack(alignment:.leading,spacing:13) {
            GroupTitle(desk.scoped ? "Try a question" : "Ideas for \(app.person.firstName)") {
                if ideas.count > 4 {
                    TextAction("More ideas",symbol:"arrow.triangle.2.circlepath") {
                        offset = (offset+2)%ideas.count
                    }
                }
            }
            let visible = Array((ideas.dropFirst(offset)+ideas.prefix(offset)).prefix(4))
            let cols = [GridItem(.flexible(),spacing:13),GridItem(.flexible())]
            LazyVGrid(columns:cols,alignment:.leading,spacing:13) {
                ForEach(visible) { item in
                    Button {
                        if let id = item.record { desk.reset(scope:AskScope(records:[id])) }
                        desk.send(app,text:item.question)
                    } label: {
                        VStack(alignment:.leading,spacing:8) {
                            HStack(spacing:9) {
                                SymbolTile(name:item.icon,tint:item.color,size:28)
                                Text(item.title).font(.system(size:12.5,weight:.semibold)).foregroundStyle(item.color)
                                Spacer(minLength:6)
                                Image(systemName:"arrow.up.right").font(.system(size:11,weight:.semibold)).foregroundStyle(Palette.text)
                            }
                            Text(item.question).font(.system(size:15,weight:.medium)).lineLimit(2).minimumScaleFactor(0.9)
                                .foregroundStyle(Palette.ink).frame(maxWidth:.infinity,alignment:.leading)
                            if let id = item.record,let row = app.index.byID[id] {
                                Text(row.title+" · "+row.date.fullDay).smallLabel().lineLimit(1)
                            }
                        }.frame(maxWidth:.infinity,minHeight:94,alignment:.topLeading).surface(16,radius:16)
                    }.clickable().help("Ask Mendgrove")
                }
            }
        }.padding(.top,6)
        .task(id:Key(id:app.index.id,scope:desk.scope)) {
            let index = app.index, scope = desk.scope, now = app.now
            let items = await Task.detached(priority:.userInitiated) { AskIdea.list(index:index,scope:scope,now:now) }.value
            if !Task.isCancelled { offset = 0; ideas = items }
        }
    }
}
