import SwiftUI
import MendgroveCore

/// Always available, even when the Mac is offline.
struct HelpPanel: View {
    @Environment(Session.self) private var app
    @State private var topic = Topic.start
    init(watches:Bool = false, shortcuts:Bool = false) { _topic = State(initialValue:watches ? .watch : shortcuts ? .keys : .start) }
    private enum Topic: String, CaseIterable {
        case start = "Getting started", files = "Files & scans", imports = "Import health data"
        case watch = "Watch data"
        case measure = "Measurements", calendar = "Care & medication", visits = "Visit prep", models = "Search & AI"
        case move = "Move or restore", keys = "Shortcuts"
        var icon: String {
            switch self {
            case .start: "person.2"
            case .files: "doc.viewfinder"
            case .imports: "square.and.arrow.down"
            case .watch: "applewatch"
            case .measure: "chart.xyaxis.line"
            case .calendar: "calendar"
            case .visits: "list.clipboard"
            case .models: "sparkles"
            case .move: "externaldrive"
            case .keys: "keyboard"
            }
        }
        var page: SectionPage? {
            switch self {
            case .start: .family
            case .files,.imports: .documents
            case .watch: .watch
            case .measure: .trends
            case .calendar: .planner
            case .visits: .prep
            case .models: .assistant
            case .move: .storage
            case .keys: nil
            }
        }
    }
    var body: some View {
        VStack(spacing:0) {
            PanelHeader(title:"Mendgrove Help", context:"Family health records on your Mac")
            HStack(spacing:0) {
                ScrollView {
                    VStack(spacing:4) {
                        ForEach(Topic.allCases,id:\.rawValue) { item in
                            Button { topic = item } label: {
                                HStack(spacing:9) {
                                    Image(systemName:item.icon).frame(width:19).foregroundStyle(Palette.mint)
                                    Text(item.rawValue).font(.system(size:13,weight:topic == item ? .semibold : .regular))
                                    Spacer(minLength:2)
                                }.padding(9).background(topic == item ? Palette.mint.opacity(0.12) : .clear,in:RoundedRectangle(cornerRadius:10))
                            }.clickable().accessibilityAddTraits(topic == item ? .isSelected : [])
                        }
                    }.padding(13)
                }.frame(width:201)
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        Text(topic.rawValue).font(.rounded(23,.bold)).accessibilityAddTraits(.isHeader)
                        instructions
                        if let page = topic.page {
                            if topic == .start && app.isSample && !app.hasUserLibrary {
                                Button("Start my library") { app.present(.start([])) }.buttonStyle(ActionButtonStyle())
                            } else {
                                TextAction("Open \(page.rawValue)",symbol:"chevron.right") { app.dismiss(); app.navigate(page) }
                            }
                        }
                    }.padding(25).frame(maxWidth:.infinity,alignment:.leading)
                }.id(topic).background(Palette.panel)
            }
            PanelFooter(cancel:"Done") {
                HStack(spacing:5) {
                    MendgroveLogo(side:20)
                    Text("Mendgrove " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2")).smallLabel()
                }
            }
        }.frame(width:min(sheetWidth,748),height:min(sheetHeight,626)).background(Palette.canvas)
    }

    @ViewBuilder private var instructions: some View {
        switch topic {
        case .start:
            block("Explore with a sample", "Alex and the other sample profiles are fictional. Try editing a record or making a chart. Sample changes disappear when you leave. Start your own library before entering personal information.")
            block("Add your family", "Start with your own name. In Family, choose Add member for each person you help. Use the profile at the top of the sidebar to switch. Search, documents and charts follow that person.")
            block("Read a health summary", "Open Overview for the selected person. Select Sources below the greeting to check the highlights against saved entries. Look for the date on each source. An older result may be the most recent one on file.")
            block("Keep one library on this Mac", "Each save goes straight to this Mac. Anyone using your Mac login can open all profiles. Archiving hides a profile from the switcher while keeping its records.")
            block("Find something", "Press ⌘K and type a name, clinic, tag or phrase. Search includes text on scanned pages. Choose a result to open its record or source page.")
        case .files:
            block("Bring in originals", "Choose a profile and drag files into Mendgrove or press ⌘I. Import up to 300 files and 512 MiB per batch. Originals are copied, so the source files can stay where they are.")
            block("Review a folder", "Drag a folder here or choose it with ⌘I. Filter the file list, optionally include subfolders and choose a batch for one person. Repeat for the next batch. You can move a misfiled record to another profile later.")
            block("Start with a paper document", "In Documents, choose Scan or paste. If a nearby device appears, choose Scan Documents or Take Photo. You can also paste a copied PDF or photo, or scan in Finder and drag the saved file here.")
            block("Check the report", "Mendgrove reads embedded text and uses Apple Vision for scans. Check the person and date. Compare any suggested measurements to the original before selecting them. Correct mistakes or leave them out.")
            block("Improve a photo", "Choose Straighten to correct perspective on a photographed page. Check the edges, rotate or adjust the contrast and choose Read page. You can correct the searchable text. The original file stays unchanged.")
            block("Return to the source", "Open Documents to zoom, find text, adjust the preview or save an original. Some formats are stored as originals only. Scans and image previews are for record keeping.")
        case .imports:
            block("From Apple Health", "On your iPhone, open Health, tap your picture and choose Export All Health Data. Transfer the ZIP to this Mac. Open Documents → Review data and select the ZIP or its export.xml. Review the person, dates, sources and counts.")
            block("From a lab or portal", "Choose a single FHIR JSON, C-CDA XML, CSV or TSV file to review supported entries. A PDF report goes through document review instead. Check skipped fields and warnings before saving.")
            block("Check what you keep", "Choose the readings you want. Where available, you can save the original export as well. It may contain much more than the selected records. Keep the original separately if you don’t attach it.")
        case .watch:
            block("Bring in a watch export", "Choose the right person. In Watch data choose Import, or drag a supported export into Mendgrove. Review the dates, readings and name before saving. New readings will appear in Measurements, too.")
            block("Garmin activities", "In Garmin Connect on the web, choose Activities → All Activities. Open an activity, choose the gear and export the original FIT or TCX. You can also export the activities list as CSV. Check that units are present.")
            block("Import several activities", "Choose up to 300 FIT or TCX files for the same person, or choose a folder and select just those files. Review all the new readings together. Attaching originals keeps every distinct file. A summary made from several files has no single original.")
            block("Garmin daily data", "For a day of wellness readings, use Account Settings → Account Information in Garmin Connect on the web. Choose the date and export a ZIP. For a longer history, choose your account export ZIP with supported UDSFile and sleepData summaries. Daily summaries take priority in mixed archives. You can also choose one of these JSON files directly.")
            block("Apple Watch", "Use Health on your iPhone. Tap your profile and choose Export All Health Data. Transfer the ZIP to your Mac and select it here. This may include readings from other apps.")
            block("Fitbit", "Choose one person’s Fitbit or Google Health Takeout ZIP, or a dated steps, heart rate or sleep JSON or CSV file. Keep the original filename. Google step and pulse spreadsheets use UTC days. Keep a separate copy of the Takeout ZIP.")
            block("Other watches", "Choose FIT or TCX from a compatible device such as Polar or Suunto. You can also try English Garmin, Oura Trends, WHOOP or Fitbit CSV exports. Fields vary by export. A complete original may contain routes or unrelated data.")
            block("Read the dashboard", "The period ends on the latest recorded day unless you pick another day. A daily bar represents the last exact reading from that source on the day. Blank days are missing. The comparison uses the preceding period of the same length.")
            block("Avoid counting twice", "Mendgrove marks exact copies and checks overlapping daily summaries from the same source. Devices and export formats may report the same activity differently. Choose one source to follow over time.")
        case .measure:
            TextAction("Browse tests & terms",symbol:"book") { app.push(.glossary) }
            block("Start a series", "Choose Add → Measurement. Enter the exact value and unit. Use the same name and source for comparable results over time. Units, sources, lab panels, methods and calculated results have separate charts.")
            block("Log several readings", "Choose Measurements → Log reading. Blood pressure, home readings, lipid panels and custom rows can share a date, source and original document page. Fill in the values you have.")
            block("Compare series", "Choose Compare to align two charts by date. If the units match you can plot both together. Systolic and diastolic pressure from the same source are paired automatically. Check the dates on both results.")
            block("Read the chart", "Select a time span, then point to a date to see the nearest reading. Click it to open the entry. You can also use the table below. Pin a series for quick access on Overview.")
            block("Print a chart", "Use Dates to set the first and last day, or choose a preset period. Choose the printer for a chart PDF or a chart with complete tables of up to 1,200 readings. The report includes the selected periods, independent of history filters. Use Export CSV in History for the filtered table.")
            block("Use the lab’s limits", "Enter limits only when the report supplies them. Type > for a strict lower limit or < for a strict upper limit. The chart shows a common reference when exact readings share the same limits. Results with a qualifier, such as <5, stay in the table and out of arithmetic.")
            block("Interpretation", "A flag is a comparison with the recorded limits. Ask your clinician what a result means for you.")
        case .calendar:
            block("Plan a visit or task", "Add an appointment or task and set a repeat interval if needed. Completing a repeating item creates the next occurrence. Use the family view to see everyone’s open items together.")
            block("Get alerts in Calendar", "Mendgrove doesn’t send notifications. Export an event, open it in Calendar and set an alert there. Changes in either app stay separate.")
            block("Keep a medication list", "Copy the instructions from the label or your clinician. Optional times add check-ins for each day. Mark a dose as taken or skipped to record what happened. An empty check-in is unlogged.")
        case .visits:
            block("Prepare a handout", "Choose a person, then select the records, contacts and questions to bring. Check the preview before saving a PDF or printing. For a shorter summary, choose the emergency option.")
            block("Review changes", "Choose Since last visit to compare measurements and find records since a past visit or completed appointment. A custom date includes the entire first day. Check individual events or choose both readings in a comparison, then add them to your summary.")
            block("Export selected data", "Use CSV for a spreadsheet or JSON for a data file. Reports contain the selected information for one person. Keep a full library backup to preserve the entire family and original files.")
            block("Review before sharing", "Check names, dates, doses, notes and contact details. A saved PDF or data file can be opened by anyone with access to that file.")
        case .models:
            block("Summaries on Overview", "When you open a profile, you’ll see up to three highlights. On supported Macs, Apple Intelligence can choose details and quote a short note. The model sees only selected information for that profile. It can leave things out. Select Sources to check the original records.")
            block("Change automatic summaries", "Use the menu beside Health summary to refresh or stop a summary, or turn off Automatic AI Summaries for all profiles on this Mac. You can still request one summary at a time. This feature never uses an external server.")
            block("Ask Mendgrove", "Press ⌘J to ask a question about the selected person. Try “What changed between my last two lab reports?” or “What was my average sleep in the last 7 days?” Choose a source to check the page or value. The history button revisits recent questions in this session.")
            block("Ask about one document", "Use the document menu to summarize a file or ask about one page. The next question uses the same selection until you change it. Text from photos and scans can be incomplete.")
            block("Read a report", "Choose Summary in Lab results. The counts use each test’s saved reference range. Select the information symbol next to a test for a short explanation. Open Full report to include every result.")
            block("Check an answer", "Values and comparisons come directly from saved readings. When an AI summary is available, you can see quotations beneath it. Show source text to check other matches. Use the menu beside an answer to copy it or review it as a note.")
            block("Write a draft", "Choose Write to select up to 12 records for one person. Review and edit the excerpts and request. Drafting starts when you ask. Check every draft against the sources before saving it as a note.")
            block("Search options", "Choose Options to use just the records, Apple Intelligence, or a local server. English text matching is optional. When Apple offers the language data for download, choose Download to request it. Regular word and phrase searches still work without it.")
            block("Apple Intelligence", "On eligible Macs with macOS 26 or later, enable Apple Intelligence in System Settings. The built-in model can organize notes and prepare questions. OCR and charts work independently.")
            block("Ollama or LM Studio", "Run a model locally, start the server on its default port and refresh the model list in Assistant. Confirm the server uses a downloaded model and has cloud forwarding turned off. Mendgrove connects to the server on this Mac.")
            block("Check the original", "Models can invent details or miss context. Use the assistant to organize information. Consult a clinician for medical decisions.")
        case .move:
            block("Export a complete copy", "In Library & backups, choose Export library. Save the .mendgrove file somewhere you can reach even if this Mac fails. It includes all profiles, originals, archived records and Recently deleted.")
            block("Give someone their records", "Choose selected profiles during export to make a separate restorable library. Check the selected names and trash setting. Contacts, notes and scans are copied as written and can mention other people.")
            block("Choose a password only if needed", "By default, anyone with the backup can open it. If you set a password for the file, keep it somewhere safe. There is no recovery option.")
            block("Restore on either Mac", "Double-click the file or choose Restore library. Verify the family and record counts, then restore as a new library. Switch libraries in Library & backups. Your local copy opens with your Mac login.")
            block("Pick one working copy", "Libraries don’t sync or merge. Export again before moving to the other Mac so you have your latest changes.")
        case .keys:
            shortcut("Search this profile","⌘ K")
            shortcut("Open Assistant","⌘ J")
            shortcut("Ask a question","⌘ Return")
            shortcut("Import files","⌘ I")
            shortcut("Paste a scan or photo","⇧ ⌘ V")
            shortcut("New note","⌘ N")
            shortcut("Log multiple measurements","⇧ ⌘ L")
            shortcut("New measurement","⇧ ⌘ M")
            shortcut("New family member","⇧ ⌘ N")
            shortcut("Overview, Timeline, Measurements","⌘ 1, 2, 3")
            shortcut("Documents, Medications, Health details","⌘ 4, 5, 6")
            shortcut("Care calendar, Family, Visit prep","⌘ 7, 8, 9")
            shortcut("Lab results","⌥ ⌘ L")
            shortcut("Watch data","⌘ 0")
            shortcut("Library & backups","⌘ ,")
            shortcut("Find text in a document","⌘ F")
            shortcut("Show Mendgrove","⌥ ⌘ 1")
            shortcut("Close a panel or go back","Esc")
        }
    }
    private func block(_ title:String, _ content:String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.system(size:14,weight:.semibold)).accessibilityAddTraits(.isHeader)
            Text(content).font(.system(size:13.5)).lineSpacing(2).foregroundStyle(Palette.text).wrapText().textSelection(.enabled)
        }
    }
    private func shortcut(_ title:String, _ keys:String) -> some View {
        HStack { Text(title); Spacer(); Text(keys).font(.system(size:13,weight:.medium)).padding(.horizontal,8).padding(.vertical,4).background(Palette.recessed,in:RoundedRectangle(cornerRadius:6)) }
    }
}
