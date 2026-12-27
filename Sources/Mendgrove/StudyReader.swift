import Foundation
import CoreGraphics
import Observation
import MendgroveCore

enum StudyPlane: String, CaseIterable, Identifiable, Sendable {
    case source = "Source", front = "Front", side = "Side"
    var id: Self { self }
    var label: String {
        switch self { case .source: "Slice"; case .front: "Row"; case .side: "Column" }
    }
    var tooltip: String {
        switch self {
        case .source: "View individual DICOM slices"
        case .front: "Coronal view, built on this Mac"
        case .side: "Sagittal view, built on this Mac"
        }
    }
}

struct StudyLocation:Hashable,Sendable {
    let plane: StudyPlane
    let offset: Int
}

struct StudyRequest:Hashable,Sendable {
    let location:StudyLocation
    let window:StudyWindow?
}

struct StudyFrame:Sendable {
    let location:StudyLocation
    let data:StudyImage
    let defaultWindow:StudyWindow
    let window:StudyWindow
    let raster:CGImage
}

/// A source file belongs to the currently presented study and profile. The
/// offset is in scanner instance order, not the ZIP's order or a screen row.
struct StudyExportSource:Equatable,Sendable {
    let panelID, personID, indexID, recordID, documentID:UUID
    let offset:Int?
    let filename:String
}

/// The view holds one grayscale frame, one adjacent request at most and the
/// original series. A larger 3D allocation only lives in an opt-in viewer.
@MainActor @Observable
final class StudyReader {
    let info:StudyInfo
    var x:Int
    var y:Int
    var z:Int
    var plane = StudyPlane.source
    var zoom:CGFloat = 1
    var guides = false
    var override:StudyWindow?
    var defaultWindow = StudyWindow(center:0,width:4000)
    var frame:StudyFrame?
    var error:String?
    var data:Data?
    private var originalID:UUID?
    var ready = false
    var building = false
    var progress = 0
    var resetID = UUID()
    @ObservationIgnored var volume:StudyVolume?
    @ObservationIgnored private var series:StudySeries?
    @ObservationIgnored private var buildingID:UUID?

    init(info:StudyInfo, initialPage:Int) {
        self.info = info
        x = info.width / 2; y = info.height / 2
        z = max(0,min(info.count-1,initialPage-1))
    }
    var window:StudyWindow { override ?? defaultWindow }
    var count:Int {
        switch plane { case .source: info.count; case .front: info.height; case .side: info.width }
    }
    var first:Int { plane == .source ? info.firstInstance : 1 }
    var position:Int {
        get { switch plane { case .source: z; case .front: y; case .side: x } }
        set {
            let value = min(count-1,max(0,newValue))
            switch plane { case .source: z = value; case .front: y = value; case .side: x = value }
        }
    }
    var request:StudyRequest? {
        ready ? StudyRequest(location:StudyLocation(plane:plane,offset:position),window:override) : nil
    }
    /// During a scrub the last frame stays on screen until its successor
    /// finishes. Only a fully displayed source slice can receive a note.
    var visibleSource:Int? {
        guard !building, error == nil, plane == .source, let frame,
              frame.location == request?.location, frame.window == window,
              info.order.indices.contains(frame.location.offset) else { return nil }
        return frame.location.offset
    }

    func exportSource(for record:Record, in app:Session, slice:Bool) -> StudyExportSource? {
        guard !app.changingProfile, !app.saving, let top = app.panels.last,
              case .detail(let id,_) = top.value, id == record.id,
              app.person.id == record.personID, let document = record.document,
              app.index.byID[id]?.document?.id == document.id, originalID == document.id, data != nil else { return nil }
        let offset:Int?, filename:String
        if slice {
            guard let visible = visibleSource, let series else { return nil }
            offset = visible
            filename = series.archive.entries[info.order[visible]].name
        } else {
            offset = nil
            filename = document.filename
        }
        return StudyExportSource(panelID:top.id,personID:record.personID,indexID:app.index.id,
                                 recordID:id,documentID:document.id,offset:offset,filename:filename)
    }

    func originalBytes(for source:StudyExportSource, record:Record, in app:Session) async throws -> Data {
        try Task.checkCancellation()
        guard exportSource(for:record,in:app,slice:source.offset != nil) == source, let data else { throw LibraryError.stale }
        guard let offset = source.offset else { return data }
        guard let series else { throw LibraryError.stale }
        let target = info.order[offset]
        let work = Task.detached(priority:.userInitiated) { try series.archive.data(at:target) }
        let bytes = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        guard exportSource(for:record,in:app,slice:true) == source else { throw LibraryError.stale }
        return bytes
    }

    var sliceName:String { "\(plane.label) \(position + first)" }
    var crosshair:CGPoint {
        let a = (Double(x) + 0.5) / Double(info.width)
        let b = (Double(y) + 0.5) / Double(info.height)
        let p = (Double(z) + 0.5) / Double(info.count)
        let r = (info.step ?? 0) > 0 ? 1 - p : p
        switch plane {
        case .source: return CGPoint(x:a,y:b)
        case .front: return CGPoint(x:a,y:r)
        case .side: return CGPoint(x:b,y:r)
        }
    }
    func pick(_ point:CGPoint) {
        guard info.permitsVolume, point.x.isFinite,point.y.isFinite else { return }
        func offset(_ fraction:CGFloat,_ length:Int) -> Int { min(length-1,Int(max(0,min(1,fraction)) * CGFloat(length))) }
        let index = offset(point.y,info.count)
        let value = (info.step ?? 0) > 0 ? info.count - 1 - index : index
        switch plane {
        case .source:
            x = offset(point.x,info.width); y = offset(point.y,info.height)
        case .front:
            x = offset(point.x,info.width); z = value
        case .side:
            y = offset(point.x,info.height); z = value
        }
        guides = true
    }
    func fit() { zoom = 1; resetID = UUID() }
    func reset() {
        x = info.width/2; y = info.height/2; z = info.count/2
        override = nil; fit(); guides = false
    }

    func open(_ document:Document, state:LoadedLibrary) async {
        guard !ready else { return }
        error = nil
        do {
            let bytes = try await state.original(document)
            try Task.checkCancellation()
            originalID = document.id
            data = bytes
            let info = self.info, z = self.z
            let task = Task.detached(priority:.userInitiated) {
                let series = try StudySeries(info:info,data:bytes)
                let slice = try series.slice(at:z)
                return (series,StudyWindow(slice))
            }
            let (series,window) = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
            try Task.checkCancellation()
            self.series = series
            defaultWindow = window
            ready = true
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func prepareVolume(_ series:StudySeries) async throws {
        guard volume == nil else { return }
        let id = UUID(), count = info.count
        building = true; progress = 0; buildingID = id
        defer { if buildingID == id { building = false; buildingID = nil } }
        let update:@Sendable (Int)->Void = { [weak self] value in
            guard value % max(count/100,1) == 0 else { return }
            Task { @MainActor [weak self] in
                if self?.buildingID == id { self?.progress = value }
            }
        }
        let job = Task.detached(priority:.userInitiated) { try series.volume(progress:update) }
        let loaded = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
        try Task.checkCancellation()
        if buildingID == id { volume = loaded }
    }

    func render(_ requested:StudyRequest?) async {
        guard let series,let requested,requested == request else { return }
        error = nil
        do {
            let location = requested.location
            if location.plane != .source { try await prepareVolume(series) }
            try Task.checkCancellation()
            let cached = frame?.location == location ? frame : nil
            let volume = volume, scanner = defaultWindow
            let task = Task.detached(priority:.userInitiated) { () throws -> StudyFrame in
                try Task.checkCancellation()
                let image:StudyImage, setting:StudyWindow
                if let cached {
                    image = cached.data; setting = cached.defaultWindow
                } else if location.plane == .source {
                    let slice = try series.slice(at:location.offset)
                    image = try StudyImage(slice:slice,pixels:slice.pixels())
                    setting = StudyWindow(slice)
                } else {
                    guard let volume else { throw CancellationError() }
                    setting = scanner
                    image = try location.plane == .front ? volume.coronal(row:location.offset) : volume.sagittal(column:location.offset)
                }
                let window = requested.window ?? setting
                let raster = try image.image(window:window)
                return StudyFrame(location:location,data:image,defaultWindow:setting,window:window,raster:raster)
            }
            let value = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
            try Task.checkCancellation()
            guard requested == request else { return }
            defaultWindow = value.defaultWindow
            frame = value
        } catch {
            if !Task.isCancelled && requested == request { self.error = error.localizedDescription }
        }
    }
}
