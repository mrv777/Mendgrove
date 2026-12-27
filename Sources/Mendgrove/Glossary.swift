import SwiftUI
import MendgroveCore

struct TermExplanation:View {
    let term:HealthTerm
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(alignment:.firstTextBaseline,spacing:12) {
                Label(term.title,systemImage:"book").font(.system(size:13.5,weight:.semibold)).foregroundStyle(Palette.ink).wrapText()
                Spacer(minLength:2)
                TermSource(term:term)
            }
            Text(term.explanation).font(.system(size:13.5)).foregroundStyle(Palette.text)
                .lineSpacing(2).textSelection(.enabled).wrapText()
        }.padding(.horizontal,14).padding(.vertical,12)
            .background(Palette.blue.opacity(0.06),in:RoundedRectangle(cornerRadius:12,style:.continuous))
    }
}

private struct TermSource:View {
    let term:HealthTerm
    var body:some View {
        Link(destination:term.reference) {
            HStack(spacing:4) {
                Text("MedlinePlus")
                Image(systemName:"arrow.up.right").font(.system(size:10,weight:.bold))
            }.font(.system(size:12,weight:.semibold)).foregroundStyle(Palette.mint)
        }.fixedSize().help("Read more about \(term.title.lowercased()) on MedlinePlus in your browser")
            .accessibilityLabel("Read more about \(term.title) on MedlinePlus")
    }
}

struct TermInfo:View {
    let term:HealthTerm
    @State private var shown = false
    var body:some View {
        Button { shown = true } label: {
            Image(systemName:"info.circle").font(.system(size:14,weight:.medium)).foregroundStyle(Palette.mint)
                .frame(width:25,height:25)
        }.clickable().controlHelp("About \(term.title)",term.explanation)
        .popover(isPresented:$shown) { TermExplanation(term:term).frame(width:320).padding(8) }
    }
}

struct TermAnswer:View {
    let term:HealthTerm
    let desk:AskController
    @Environment(Session.self) private var app
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Label("Tests & terms",systemImage:"book").smallLabel()
                Spacer()
                TermSource(term:term)
            }
            Text(term.title).font(.rounded(23,.bold)).textSelection(.enabled)
            Text(term.explanation).font(.system(size:16)).lineSpacing(3).wrapText().textSelection(.enabled)
            Divider()
            Text("This is a general explanation. Your clinician can explain how a result relates to you.").smallLabel().wrapText()
            HStack {
                TextAction("Browse all terms",symbol:"chevron.right") { app.present(.glossary) }
                Spacer(minLength:5)
                TextAction("Ask another question",symbol:"arrow.up") { desk.buttonToken = UUID() }
            }
        }.surface()
    }
}

struct GlossaryPanel:View {
    @Environment(Session.self) private var app
    @State private var query = ""
    var body:some View {
        let terms = HealthTerm.matching(query)
        VStack(spacing:0) {
            PanelHeader(title:"Tests & terms",context:"Short explanations for reading reports. Ask your clinician about your own results.")
            SearchBox(label:"Find a name or abbreviation, such as A1c",query:$query,autoFocus:true)
                .padding(.vertical,14).padding(.horizontal,21)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:10) {
                    if terms.isEmpty {
                        EmptyMessage("magnifyingglass","No matching term","Try the full test name, or look for a shorter abbreviation.") {
                            TextAction("Show all terms") { query = "" }
                        }
                    }
                    ForEach(terms) { term in
                        TermExplanation(term:term)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,21).padding(.bottom,12)
            }.id(query).background(Palette.panel)
            PanelFooter(cancel:app.panels.count > 1 ? "Back":"Done") {
                Text("\(terms.count) of \(HealthTerm.all.count) terms  ·  Reading links open in your browser").smallLabel()
            }
        }.frame(width:min(sheetWidth,665),height:min(sheetHeight,610)).background(Palette.panel)
    }
}
