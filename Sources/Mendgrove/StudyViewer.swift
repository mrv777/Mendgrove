import AppKit
import SwiftUI
import MendgroveCore

struct StudyViewer:View {
    @Environment(Session.self) private var app
    let record:Record
    let document:Document
    let info:StudyInfo
    @State private var reader:StudyReader
    @State private var inspector = true
    @State private var compactControls = false
    @State private var confirmTrash = false
    @State private var jump = false
    @State private var number = ""
    private struct Export: Identifiable {
        let id = UUID()
        let source: StudyExportSource
        let destination: URL
    }
    @State private var exporting: Export?
    private var sheet:CGSize {
        let frame = NSScreen.main?.visibleFrame.size ?? CGSize(width:1280,height:850)
        return CGSize(width:min(1100,max(640,frame.width-85)),height:min(790,max(440,frame.height-120)))
    }
    private var wide:Bool { sheet.width > 820 }
    init(record:Record,document:Document,info:StudyInfo,initialPage:Int) {
        self.record = record; self.document = document; self.info = info
        _reader = State(initialValue:StudyReader(info:info,initialPage:initialPage))
    }
    var body:some View {
        VStack(spacing:0) {
            PanelHeader(title:record.title,context:[record.date.fullDay,info.modality,"\(info.count) slices",document.sizeLabel].joined(separator:"  ·  "),person:app.person)
            toolbar.disabled(exporting != nil)
            Divider()
            HStack(spacing:0) {
                VStack(spacing:0) {
                    canvas
                    slider
                }
                if inspector && wide { Divider(); controls.frame(width:258) }
            }.disabled(exporting != nil)
        }.frame(width:sheet.width,height:sheet.height)
            .background(Palette.panel)
            .overlay {
                if exporting != nil {
                    HStack(spacing:12) {
                        ProgressView().controlSize(.small)
                        Text("Saving original…")
                        Button("Cancel") { exporting = nil }
                    }.padding(14).background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))
                }
            }
            .onExitCommand {
                if exporting != nil { exporting = nil }
                else if reader.building { reader.plane = .source }
                else { app.back() }
            }
            .onDisappear { exporting = nil }
            .task { await reader.open(document,state:app.state) }
            .task(id:reader.request) { [request = reader.request] in await reader.render(request) }
            .task(id:exporting?.id) { [job = exporting] in
                if let job { await write(job) }
            }
            .onChange(of:reader.plane) { _,_ in reader.fit(); jump = false }
            .confirmationDialog("Move this study to Recently Deleted?",isPresented:$confirmTrash,titleVisibility:.visible) {
                Button("Move to Recently Deleted",role:.destructive) { app.trash(record) }
                Button("Cancel",role:.cancel) {}
            } message: {
                Text("Linked notes and documents stay in this profile.")
            }
    }
    private var toolbar:some View {
        @Bindable var reader = reader
        let source = reader.visibleSource
        return HStack(spacing:12) {
            if info.permitsVolume {
                Picker("View",selection:$reader.plane) {
                    ForEach(StudyPlane.allCases) { view in Text(view.rawValue).tag(view).help(view.tooltip) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:207).disabled(!reader.ready)
            } else {
                Label("Source slices",systemImage:"square.3.layers.3d").font(.headline)
            }
            Spacer()
            if info.permitsVolume {
                Button { reader.guides.toggle() } label: { Image(systemName:"scope").foregroundStyle(reader.guides ? Palette.mint : Palette.text) }
                    .help("Show or hide linked guides").accessibilityLabel("Linked guides")
            }
            ControlGroup {
                Button { reader.zoom = max(1,reader.zoom/1.25) } label: { Image(systemName:"minus.magnifyingglass") }.disabled(reader.zoom <= 1).help("Zoom out").accessibilityLabel("Zoom out")
                Button { reader.fit() } label: { Text("\(Int((reader.zoom*100).rounded()))%").monospacedDigit().frame(width:48) }.help("Fit image").accessibilityLabel("Fit image")
                Button { reader.zoom = min(10,reader.zoom*1.25) } label: { Image(systemName:"plus.magnifyingglass") }.disabled(reader.zoom >= 10).help("Zoom in").accessibilityLabel("Zoom in")
            }.controlSize(.regular).disabled(!reader.ready)
            Button { reader.reset() } label: { Image(systemName:"arrow.counterclockwise") }
                .help("Reset view and contrast").accessibilityLabel("Reset view").disabled(!reader.ready)
            Menu {
                if reader.plane != .source {
                    Button("Show Source Slice \(reader.z + info.firstInstance)") { reader.plane = .source }
                } else {
                    Button(source.map { "Add Note at Slice \($0 + info.firstInstance)…" } ?? "Add Note to Source Slice…") {
                        if let source { note(source) }
                    }.disabled(source == nil)
                }
                Button("Edit Study Details…") { push(.edit(record)) }
                Divider()
                Button("Export DICOM ZIP…") { export() }.disabled(reader.data == nil)
                Button(source.map { "Export Source Slice \($0 + info.firstInstance)…" } ?? "Export Source Slice…") {
                    if let source { export(slice:source) }
                }.disabled(source == nil)
                Divider()
                Button("Move to Recently Deleted…",role:.destructive) { confirmTrash = true }
            } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Study actions").accessibilityLabel("Study actions")
            Button { if wide { inspector.toggle() } else { compactControls.toggle() } } label: { Image(systemName:"sidebar.right").foregroundStyle(inspector && wide ? Palette.mint : Palette.text) }
                .help("Contrast and study details").accessibilityLabel("Contrast and study details")
                .popover(isPresented:$compactControls) { controls.frame(width:260,height:420) }
        }.padding(.horizontal,18).padding(.vertical,11).buttonStyle(.borderless)
    }
    private var canvas:some View {
        ZStack {
            Color(white:0.03)
            if let error = reader.error {
                VStack(spacing:13) {
                    Image(systemName:"exclamationmark.triangle").font(.title)
                    Text(error).multilineTextAlignment(.center).wrapText()
                    if reader.plane != .source { Button("Show source slices") { reader.plane = .source } }
                    else if reader.data != nil { Button("Export DICOM ZIP…") { export() } }
                }.foregroundStyle(.white).padding(30).frame(maxWidth:410)
            } else if reader.building {
                VStack(spacing:11) {
                    Image(systemName:"cube.transparent").font(.title)
                    Text("Building additional views").font(.headline)
                    ProgressView(value:Double(reader.progress),total:Double(info.count)).frame(width:244)
                    Text("\(reader.progress) of \(info.count) slices").font(.caption.monospacedDigit())
                    Button("Cancel") { reader.plane = .source }.padding(.top,9)
                }.foregroundStyle(.white)
            } else if let frame = reader.frame, frame.location.plane == reader.plane {
                StudyCanvas(reader:reader,frame:frame)
                    .accessibilityLabel("\(reader.plane.label) \(frame.location.offset + reader.first)")
                VStack {
                    HStack {
                        Text("\(reader.plane.label) \(frame.location.offset + reader.first)")
                        Spacer()
                        Text("C \(frame.window.center.rounded().display)   W \(frame.window.width.rounded().display)")
                    }
                    Spacer()
                    HStack {
                        Text(reader.plane == .source ? "Original plane" : "Reformatted plane")
                        Spacer()
                        Text("Personal viewing only")
                    }
                }.font(.system(size:11,weight:.medium,design:.monospaced)).foregroundStyle(.white.opacity(0.86))
                    .padding(14).shadow(color:.black,radius:2).allowsHitTesting(false)
            } else {
                VStack(spacing:13) {
                    ProgressView().controlSize(.small)
                    Text("Opening study…").font(.body).foregroundStyle(.white)
                }
            }
        }.clipped()
    }

    private var slider:some View {
        HStack(spacing:12) {
            Button { reader.position -= 1 } label: { Image(systemName:"chevron.left") }
                .keyboardShortcut(.leftArrow,modifiers:[]).disabled(reader.position == 0).help("Previous").accessibilityLabel("Previous")
            Slider(value:Binding(get:{ Double(reader.position) },set:{ reader.position = Int($0.rounded()) }),
                   in:0...Double(max(1,reader.count - 1)))
                .accessibilityLabel(reader.plane.label).accessibilityValue("\(reader.position+reader.first)")
                .disabled(reader.count < 2)
            Button { reader.position += 1 } label: { Image(systemName:"chevron.right") }
                .keyboardShortcut(.rightArrow,modifiers:[]).disabled(reader.position >= reader.count - 1).help("Next").accessibilityLabel("Next")
            Button {
                number = String(reader.position + reader.first)
                jump = true
            } label: {
                Text("\(reader.position + reader.first) / \(reader.count + reader.first - 1)").monospacedDigit().frame(minWidth:75)
            }.help("Go to a specific \(reader.plane.label.lowercased())").popover(isPresented:$jump) {
                VStack(alignment:.leading,spacing:8) {
                    Text("Go to \(reader.plane.label.lowercased())").font(.headline)
                    HStack {
                        TextField("Number",text:$number).frame(width:85).textFieldStyle(.roundedBorder)
                        Button("Go") {
                            if let target = Int(number.trim) { reader.position = target - reader.first }
                            jump = false
                        }.keyboardShortcut(.defaultAction).disabled(!(Int(number.trim).map { (reader.first..<(reader.first+reader.count)).contains($0) } ?? false))
                    }
                    Text("\(reader.first) through \(reader.first + reader.count - 1)").smallLabel()
                }.padding(15)
            }
        }.padding(.horizontal,18).padding(.vertical,13).disabled(!reader.ready || reader.building)
    }
    private var controls:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:17) {
                HStack {
                    Text("Contrast").font(.headline)
                    Spacer()
                    Button("Reset") { reader.override = nil }.buttonStyle(.link).disabled(reader.override == nil)
                }
                let defaultWidth = min(1e9,max(1,reader.defaultWindow.width))
                let defaultCenter = reader.defaultWindow.center
                Group {
                    contrast("Center",value:reader.window.center,range:(defaultCenter - defaultWidth)...(defaultCenter + defaultWidth)) {
                        reader.override = StudyWindow(center:$0,width:reader.window.width)
                    }
                    contrast("Width",value:reader.window.width,range:1...max(256,defaultWidth*2.5)) {
                        reader.override = StudyWindow(center:reader.window.center,width:$0)
                    }
                }.disabled(reader.building || !reader.ready)
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    Label("Study details",systemImage:"square.3.layers.3d").font(.headline)
                    if let source = record.source { Text(source).wrapText() }
                    Text(info.dimensions).font(.body.monospacedDigit())
                    if let spacing = info.spacing { Text(spacing).smallLabel().wrapText() }
                    ForEach(document.warnings,id:\.self) { warning in Text(warning).smallLabel().wrapText() }
                    if let note = record.notes { Text(note).smallLabel().wrapText().textSelection(.enabled) }
                }
                if reader.plane == .source {
                    let offset = reader.visibleSource
                    Button { if let offset { note(offset) } } label: {
                        Label(offset.map { "Note on slice \($0 + info.firstInstance)" } ?? "Note on source slice",systemImage:"square.and.pencil")
                    }.buttonStyle(ActionButtonStyle(filled:false,compact:true)).disabled(offset == nil)
                } else {
                    Button("Show source slice \(reader.z + info.firstInstance)") { reader.plane = .source }
                        .buttonStyle(ActionButtonStyle(filled:false,compact:true))
                }
                related
                Divider()
                VStack(alignment:.leading,spacing:9) {
                    Text("Controls").font(.headline)
                    Label("Scroll to move through slices",systemImage:"arrow.up.and.down").smallLabel().wrapText()
                    Label("Pinch to zoom and drag to pan",systemImage:"hand.draw").smallLabel().wrapText()
                    if info.permitsVolume {
                        Label("Click to align all three views",systemImage:"scope").smallLabel().wrapText()
                    }
                    Text("Contrast affects this preview only. Consult the original study in a clinical viewer for interpretation.").smallLabel().wrapText()
                }
                Button { export() } label: { Label("Export DICOM ZIP…",systemImage:"square.and.arrow.up") }.disabled(reader.data == nil)
            }.padding(17).frame(maxWidth:.infinity,alignment:.leading)
        }
    }

    private func contrast(_ name:String,value:Double,range:ClosedRange<Double>,change:@escaping (Double)->Void) -> some View {
        VStack(spacing:5) {
            HStack { Text(name); Spacer(); Text(value.rounded().display).font(.body.monospacedDigit()).foregroundStyle(Palette.text) }
            Slider(value:Binding(get:{ min(range.upperBound,max(range.lowerBound,value)) },set:change),in:range)
                .accessibilityLabel(name)
        }
    }

    @ViewBuilder private var related:some View {
        let links = app.index.records.filter { $0.sourceID == record.id }
        if !links.isEmpty {
            Divider()
            VStack(alignment:.leading,spacing:12) {
                Text("Linked records").font(.headline)
                ForEach(links) { item in
                    HStack(spacing:6) {
                        Button { push(.detail(item.id,item.startingPage)) } label: {
                            Label(item.title,systemImage:item.displaySymbol).font(.system(size:12.5,weight:.medium)).foregroundStyle(Palette.mint).lineLimit(2).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain).help(item.title)
                        Spacer(minLength:0)
                        if let page = item.sourcePage {
                            Button("\(page-1+info.firstInstance)") { reader.z = page-1; reader.plane = .source }
                                .help("Go to source slice").controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func remember() {
        guard let last = app.panels.indices.last else { return }
        app.panels[last] = PresentedPanel(value:.detail(record.id,reader.z+1))
    }
    private func push(_ next:Panel) { remember(); app.push(next) }
    private func note(_ offset:Int) {
        guard reader.visibleSource == offset else { return }
        remember()
        app.new(.note,source:record,page:offset + 1)
    }
    private func export(slice offset:Int? = nil) {
        // The validated archive already knows the filename. Choose the
        // destination while the intended source is still visible.
        guard exporting == nil, let source = reader.exportSource(for:record,in:app,slice:offset != nil),
              source.offset == offset,
              let url = Panels.save(source.filename,type:offset == nil ? .zip : nil),
              reader.exportSource(for:record,in:app,slice:offset != nil) == source else { return }
        exporting = Export(source:source,destination:url)
    }
    private func write(_ job:Export) async {
        func current() -> Bool {
            !Task.isCancelled && exporting?.id == job.id &&
                reader.exportSource(for:record,in:app,slice:job.source.offset != nil) == job.source
        }
        defer { if exporting?.id == job.id { exporting = nil } }
        guard current() else { return }
        do {
            let bytes = try await reader.originalBytes(for:job.source,record:record,in:app)
            guard current() else { return }
            try await OriginalExport.write(bytes,to:job.destination,libraries:app.repo.directory,active:app.state.url)
            if current() { app.celebrate("Exported \(job.destination.lastPathComponent)") }
        } catch {
            if current() { app.fail(error) }
        }
    }
}
