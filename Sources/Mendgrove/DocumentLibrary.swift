import SwiftUI
import MendgroveCore

struct DocumentStrip: View {
    @Environment(Session.self) var app
    var body: some View {
        VStack(spacing:13) {
            GroupTitle("Recent documents") {
                TextAction("All documents",symbol:"chevron.right") { app.navigate(.documents) }
            }
            HStack(spacing:14) {
                ForEach(Array(app.index.documents.lazy.filter { row in
                    guard let source = row.sourceID else { return true }
                    return app.index.byID[source]?.document?.study == nil
                }.prefix(3))) { row in
                    Button { app.show(row) } label: {
                        HStack(spacing:13) {
                            FileImage(file: row.document, side:55)
                            VStack(alignment:.leading,spacing:5) {
                                Text(row.title).font(.system(size:14,weight:.semibold)).lineLimit(2)
                                Text(row.date.compactDate).smallLabel()
                            }
                            Spacer(minLength:2)
                        }.surface(15,radius:14)
                    }.buttonStyle(.plain).contextMenu { RowContext(row:row) }
                }
            }
        }
    }
}

/// Decode only visible thumbnails off the main actor and discard on library switch.
actor PreviewCache {
    private let images = NSCache<NSString,CGImage>()
    init() {
        images.totalCostLimit = 24 << 20
        images.countLimit = 200
    }
    func read(_ key:String, bytes:Data) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let cached = images.object(forKey:key as NSString) { return cached }
        guard let image = ScanEffects.preview(bytes,maxPixels:320), !Task.isCancelled else { return nil }
        images.setObject(image,forKey:key as NSString,cost:image.bytesPerRow*image.height)
        return image
    }
}

struct FileMark {
    let symbol:String
    let tint:Color
    init(_ file:Document?, category:String? = nil) {
        if file?.study != nil {
            symbol = "square.3.layers.3d"; tint = Palette.indigo
        } else if file?.isMarkdown == true {
            symbol = "book.pages.fill"; tint = Palette.mint
        } else if category?.keyForm == "lab report" {
            symbol = "testtube.2"; tint = Palette.blue
        } else {
            switch file?.fileExtension ?? "" {
            case "xml", "json", "csv", "tsv", "xlsx", "ods":
                symbol = "tablecells.fill"; tint = Palette.green
            case "pdf": symbol = "doc.richtext.fill"; tint = Palette.coral
            case "txt","rtf","text","doc","docx","odt":
                symbol = "doc.text.fill"; tint = Palette.indigo
            case "png","jpeg","jpg","heic","tif","tiff","webp","gif","dcm":
                symbol = "photo.fill"; tint = Palette.violet
            case "fit","tcx","gpx": symbol = "applewatch"; tint = Palette.green
            case "zip": symbol = "doc.zipper"; tint = Palette.orange
            default: symbol = "doc.fill"; tint = Palette.blue
            }
        }
    }
}

extension Record {
    var displaySymbol:String { document == nil ? kind.symbol : FileMark(document,category:detail).symbol }
    var displayTint:Color { document == nil ? kind.tint : FileMark(document,category:detail).tint }
}

struct FileImage: View {
    @Environment(Session.self) var app
    var file: Document?
    var side: CGFloat
    @State private var rendered:(key:String,image:CGImage)?
    var body:some View {
        let key = file.map { $0.id.uuidString + $0.digest } ?? ""
        Group {
            if let rendered,rendered.key == key {
                Image(decorative:rendered.image,scale:1).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:4))
                    .shadow(color:.black.opacity(0.09),radius:6,y:3)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius:10).fill(Palette.panel)
                    VStack(spacing:6) {
                        let mark = FileMark(file)
                        Image(systemName:mark.symbol).font(.system(size:side*0.34)).foregroundStyle(mark.tint)
                        if side > 45 { Text(file?.fileExtension.uppercased() ?? "FILE").font(.system(size:11,weight:.bold)).foregroundStyle(Palette.text).lineLimit(1) }
                    }
                }.frame(width:side*0.85,height:side*1.10).shadow(color:.black.opacity(0.065),radius:6,y:3)
            }
        }.frame(width:side,height:side*1.14).accessibilityHidden(true)
            .task(id:key) {
                guard let bytes = file?.thumbnail else { rendered = nil;return }
                if let image = await app.previewCache.read(key,bytes:bytes), !Task.isCancelled {
                    rendered = (key,image)
                }
            }
    }
}

struct DocumentsPage: View {
    @Environment(Session.self) var app
    @State private var query = ""
    @State private var category: String?
    @State private var asList = false
    @State private var byName = false
    @State private var showLinked = false
    @State private var attachmentCount = 0
    @State private var attachmentCounts: [UUID:Int] = [:]
    @State private var results: [Match] = []
    @State private var displayedIndex:UUID?
    @State private var loading = true
    var categories: [String] { Array(Set(app.index.documents.compactMap(\.detail).filter { !$0.trim.isEmpty })).sorted() }
    var body: some View {
        PageFrame(spacing:18) {
            ScreenHeading("Documents","PDFs, scans, photos and original files for \(app.person.firstName).") {
                if !app.previewOnly {
                    CaptureControl().frame(width:135,height:33)
                    Button { app.chooseFiles() } label: { Label("Import files",systemImage:"square.and.arrow.down") }.buttonStyle(ActionButtonStyle())
                }
            }
            if app.index.documents.isEmpty {
                if app.previewOnly {
                    EmptyMessage("doc.viewfinder","No sample documents","Select another profile to explore its original files.").surface()
                } else {
                    EmptyMessage("doc.viewfinder","Keep the original","Drop files anywhere in the window, or choose Import files. Mendgrove reads PDFs and photos on this Mac so you can search by the words inside.").surface()
                }
            } else {
                HStack(spacing:12) {
                    SearchBox(label:"Search titles and document text",query:$query)
                    OptionMenu(category ?? "All types",icon:"line.3.horizontal.decrease") {
                        Button("All types") { category = nil }
                        Divider()
                        ForEach(categories,id:\.self) { title in Button(title) { category = title } }
                    }.frame(width:155)
                    OptionMenu(byName ? "Name" : "Date",icon:"arrow.up.arrow.down") {
                        Button("Newest first") { byName = false }
                        Button("Name") { byName = true }
                    }.frame(width:116)
                    Picker("Layout",selection:$asList) {
                        Image(systemName:"square.grid.2x2").tag(false).controlHelp("Grid","Show file previews")
                        Image(systemName:"list.bullet").tag(true).controlHelp("List","Show documents in a list")
                    }.labelsHidden().pickerStyle(.segmented).frame(width:83)
                }
                if displayedIndex != app.index.id || (loading && results.isEmpty) { ProgressView().controlSize(.small) }
                else if results.isEmpty {
                    EmptyMessage("doc.text.magnifyingglass","No matching documents","Try another phrase, category, or file name.") {
                        TextAction("Clear filters") { query = "";category = nil }
                    }.surface()
                } else {
                    HStack {
                        Text(results.count == 1 ? "1 document" : "\(results.count) documents").smallLabel()
                        Spacer()
                        if loading { ProgressView().controlSize(.small) }
                        else if attachmentCount > 0 && query.trim.isEmpty && category == nil {
                            Toggle(attachmentCount == 1 ? "Show 1 linked file" : "Show \(attachmentCount) linked files",isOn:$showLinked)
                                .toggleStyle(.checkbox).help("Show individual attachments stored with CT studies")
                        } else if !app.previewOnly { Text("Drop files anywhere to import").smallLabel() }
                    }
                    if asList {
                        LazyVStack(spacing:7) {
                            ForEach(results) { item in
                                Button { app.show(item.record,page:item.page) } label: {
                                    HStack(spacing:12) {
                                        FileImage(file:item.record.document,side:42)
                                        VStack(alignment:.leading,spacing:3) {
                                            Text(item.record.title).font(.headline).lineLimit(1)
                                            Text(item.page != nil ? item.excerpt : item.record.summary).smallLabel().lineLimit(2)
                                        }
                                        Spacer()
                                        if let count = attachmentCounts[item.record.id],!showLinked {
                                            Badge("\(count) linked",tint:Palette.indigo,symbol:"paperclip")
                                        }
                                        if let page = item.page { Badge("Page \(page)",tint:Palette.mint) }
                                        Text(item.record.date.fullDay).smallLabel()
                                        Image(systemName:"chevron.right").foregroundStyle(.tertiary)
                                    }.surface(12,radius:13)
                                }.buttonStyle(.plain).contextMenu { RowContext(row:item.record) }
                            }
                        }
                    } else {
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:208,maximum:360),spacing:14)],spacing:14) {
                            ForEach(results) { item in card(item) }
                        }
                    }
                }
            }
            if !app.previewOnly {
                HStack(alignment:.center,spacing:14) {
                    SymbolTile(name:"square.3.layers.3d",tint:Palette.indigo,size:40)
                    VStack(alignment:.leading,spacing:4) {
                        Text("CT studies").font(.system(size:14,weight:.semibold))
                        Text("Keep one series of DICOM slices together and browse it on this Mac.").font(.system(size:12)).foregroundStyle(Palette.text).wrapText()
                    }
                    Spacer()
                    Button("Import study…") { app.chooseStudy() }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
                }.surface(17,radius:15)
                HStack(alignment:.center,spacing:14) {
                    SymbolTile(name:"tablecells",tint:Palette.mint,size:40)
                    VStack(alignment:.leading,spacing:4) {
                        Text("Import measurements and health records").font(.system(size:14,weight:.semibold))
                        Text("Apple Health ZIP or XML, CSV, TSV, FHIR JSON or C-CDA").font(.system(size:12)).foregroundStyle(Palette.text).wrapText()
                    }
                    Spacer()
                    Button("Review data…") { app.present(.structured(nil)) }.buttonStyle(ActionButtonStyle(filled:false,compact:true))
                }.surface(17,radius:15)
            }
        }
        .task(id: [query,category ?? "",String(byName),String(showLinked),app.index.id.uuidString]) {
            loading = true
            let index = app.index, term = query, type = category, sortByName = byName
            if !term.trim.isEmpty { try? await Task.sleep(for:.milliseconds(140)) }
            guard !Task.isCancelled else { return }
            let group = type == nil && term.trim.isEmpty
            let hide = group && !showLinked
            let work = Task.detached(priority:.userInitiated) { () -> ([Match],[UUID:Int]) in
                var files = index.search(term,kind:.document,limit:.max,documentCategory:type)
                if sortByName { files.sort { $0.record.title.localizedStandardCompare($1.record.title) == .orderedAscending } }
                var counts = [UUID:Int]()
                if group {
                    files.removeAll { item in
                        guard let parent = item.record.sourceID, index.byID[parent]?.document?.study != nil,
                              item.record.document?.study == nil else { return false }
                        counts[parent,default:0] += 1
                        return hide
                    }
                }
                return (files,counts)
            }
            let result = await withTaskCancellationHandler(operation:{ await work.value },onCancel:{ work.cancel() })
            guard !Task.isCancelled else { return }
            results = result.0
            attachmentCounts = result.1
            attachmentCount = result.1.values.reduce(0,+)
            displayedIndex = index.id
            loading = false
        }
    }
    func card(_ item: Match) -> some View {
        let row = item.record
        return Button { app.show(row,page:item.page) } label: {
            VStack(alignment:.leading,spacing:11) {
                ZStack(alignment:.topLeading) {
                    ZStack { FileImage(file:row.document,side:119) }.frame(maxWidth:.infinity).frame(height:169)
                        .background(Palette.recessed,in:RoundedRectangle(cornerRadius:12))
                    if let ext = row.document?.fileExtension, !ext.isEmpty {
                        Text(row.document?.study == nil ? ext.uppercased() : "DICOM").font(.system(size:10,weight:.bold)).foregroundStyle(Palette.text)
                            .padding(.horizontal,6).padding(.vertical,4).background(Palette.panel,in:RoundedRectangle(cornerRadius:6)).padding(8)
                    }
                }.overlay(alignment:.bottomTrailing) {
                    if let count = attachmentCounts[row.id], !showLinked {
                        Label("\(count) linked",systemImage:"paperclip").font(.system(size:11,weight:.semibold))
                            .foregroundStyle(Palette.indigo).padding(.horizontal,10).padding(.vertical,5)
                            .background(Palette.panel,in:Capsule()).padding(8)
                    }
                }
                VStack(alignment:.leading,spacing:6) {
                    Text(row.title).font(.rounded(15,.semibold)).lineLimit(1)
                    Text([row.date.compactDate,row.detail].compactMap { $0 }.joined(separator:"  ·  ")).smallLabel().lineLimit(1)
                    if let page = item.page {
                        Text("p. \(page)  ·  \(item.excerpt)").foregroundStyle(Palette.mint).font(.caption).lineLimit(2)
                    } else {
                        Text(row.source?.or(row.document?.summary ?? "") ?? row.document?.summary ?? "").font(.caption).foregroundStyle(Palette.text).lineLimit(1)
                    }
                }.padding(.horizontal,5).padding(.bottom,5)
            }.surface(10,radius:17)
        }.buttonStyle(.plain).help(row.title).contextMenu { RowContext(row:row) }
    }
}
