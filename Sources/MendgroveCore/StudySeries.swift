import Foundation
import CoreGraphics
import Darwin

/// A stable display index into the original DICOM ZIP. Ordered by the scanner's
/// instance numbers, independent of filenames and directory enumeration order.
public struct StudyInfo: Codable, Hashable, Sendable {
    public let width, height, firstInstance: Int
    public let modality: String
    public let rowSpacing, columnSpacing, step: Double?
    public let seriesKey: String
    public let order: [Int]
    public var count: Int { order.count }
    public var lastInstance: Int { firstInstance + max(0, count - 1) }
    public var dimensions: String { "\(width) × \(height) × \(count)" }
    public var spacing: String? {
        guard let rowSpacing, let columnSpacing else { return nil }
        let values = [columnSpacing,rowSpacing] + (step.map { [abs($0)] } ?? [])
        return values.map { $0.formatted(.number.grouping(.never).precision(.fractionLength(0...5))) }.joined(separator:" × ") + " mm"
    }
    public var permitsVolume: Bool {
        guard let step, step != 0, let rowSpacing, let columnSpacing, rowSpacing > 0, columnSpacing > 0,
              count > 1, (1...8192).contains(width), (1...8192).contains(height),
              count <= StudyArchive.maximumEntries else { return false }
        return (width * height * count * 2) <= (700 << 20)
    }
    func validate() throws {
        guard (1...8192).contains(width), (1...8192).contains(height), width * height <= 16_777_216,
              (1...StudyArchive.maximumEntries).contains(order.count), (-999_999_999_999...999_999_999_999).contains(firstInstance),
              Set(order) == Set(order.indices), seriesKey.count == 64,
              rowSpacing.map({ $0.isFinite && $0 > 0 }) != false, columnSpacing.map({ $0.isFinite && $0 > 0 }) != false,
              step.map({ $0.isFinite && $0 != 0 }) != false else { throw LibraryError.corrupt }
    }
    fileprivate static func key(_ slice: DICOMSlice) -> String {
        Document.hash(Data((slice.studyUID + "|" + slice.seriesUID).utf8))
    }
}

/// Original files are held in a single uncompressed ZIP. Only the requested
/// frame is decoded for routine viewing. Orthogonal views require an explicit
/// user action and a regular, axis-aligned stack.
public struct StudySeries: Sendable {
    public let info: StudyInfo
    public let archive: StudyArchive
    public init(info:StudyInfo, data:Data) throws {
        try info.validate()
        let reader = try StudyArchive(data)
        guard reader.entries.count == info.count else { throw LibraryError.corrupt }
        self.info = info
        self.archive = reader
    }
    public func slice(at index:Int) throws -> DICOMSlice {
        guard info.order.indices.contains(index) else { throw StudyError.index }
        let data = try archive.data(at:info.order[index])
        let slice = try DICOMSlice(data)
        guard slice.width == info.width, slice.height == info.height,
              slice.instance == info.firstInstance + index, StudyInfo.key(slice) == info.seriesKey else { throw LibraryError.corrupt }
        return slice
    }
    /// Physical ordering for multi-planar views, distinct from instance order.
    public func ascending(_ index:Int) throws -> DICOMSlice {
        guard let step = info.step, info.order.indices.contains(index) else { throw StudyError.index }
        return try slice(at: step > 0 ? index : info.count - 1 - index)
    }
}

public struct StudyImport: Sendable {
    public let info: StudyInfo
    public let data: Data
    public let digest: String
    public let date: Date?
    public let name, patientName, birth: String
    public let warnings: [String]
    public let skipped: Int
    public var series: StudySeries { get throws { try StudySeries(info:info,data:data) } }

    private static let extensions = Set(["dcm","dic","dicom"])
    public static func isSlice(_ file:URL) -> Bool { extensions.contains(file.pathExtension.lowercased()) }
    public static func looksLikeExport(_ url:URL) -> Bool {
        guard url.pathExtension.lowercased() == "zip",
              (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true,
              let stream = try? FileHandle(forReadingFrom:url) else { return false }
        defer { try? stream.close() }
        guard let header = try? stream.read(upToCount:36), header.count == 36 else { return false }
        return header.starts(with:[80,75,3,4]) && header.suffix(6).elementsEqual("DICOM/".utf8)
    }
    public static func prepare(files:[URL], progress:(Int,Int)->Void = { _,_ in }) throws -> Self {
        try Task.checkCancellation()
        if files.count == 1, let url = files.first, url.pathExtension.lowercased() == "zip" {
            let flags = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
            guard flags.isRegularFile == true, flags.isSymbolicLink != true,
                  let size = flags.fileSize, (1...StudyArchive.maximumBytes).contains(size) else { throw StudyError.unsupported }
            let stream = try FileHandle(forReadingFrom:url)
            defer { try? stream.close() }
            guard let data = try stream.read(upToCount:size), data.count == size,
                  (try stream.read(upToCount:1) ?? Data()).isEmpty else { throw StudyError.changed }
            return try Self(data:data,progress:progress)
        }
        var inputs = files, skipped = 0
        if files.count == 1, let folder = files.first, try folder.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true {
            let children = try FileManager.default.contentsOfDirectory(at:folder, includingPropertiesForKeys:nil, options:[.skipsHiddenFiles])
            inputs = children.filter(isSlice)
            skipped = children.count - inputs.count
        }
        guard !inputs.isEmpty, inputs.allSatisfy(isSlice), inputs.count <= StudyArchive.maximumEntries else { throw StudyError.selection }
        // Deterministic order lets a later import match even if Finder
        // returned the files in a different order. Headers are read from the
        // packed bytes after all path checks. This is the data we will save.
        inputs.sort { $0.lastPathComponent.compare($1.lastPathComponent, options:[.numeric,.literal]) == .orderedAscending }
        progress(0,inputs.count)
        return try Self(data:StudyArchive.pack(inputs),skipped:skipped,progress:progress)
    }

    public init(data:Data, skipped:Int = 0, progress:(Int,Int)->Void = { _,_ in }) throws {
        let archive = try StudyArchive(data)
        let base = try DICOMSlice(archive.data(at:0))
        let count = archive.entries.count
        let sampleCount = Int64(count) * Int64(base.width * base.height)
        guard sampleCount <= 2_147_483_648 else { throw StudyError.large }
        var instances = Set<Int>(), uids = Set<String>(), hints = Set<Int>()
        var positions = [(instance:Int, index:Int, z:Double?)]()
        let axial = [1.0,0,0,0,1,0]
        var regular = base.orientation.elementsEqual(axial) { abs($0 - $1) < 0.000001 } &&
            base.spacing.count == 2 && base.position.count == 3 && count > 1
        for entry in archive.entries {
            try Task.checkCancellation()
            try autoreleasepool {
                let slice = entry.index == 0 ? base : try DICOMSlice(archive.data(at:entry.index))
                try base.validateSeries(with:slice)
                guard instances.insert(slice.instance).inserted, uids.insert(slice.instanceUID).inserted else { throw StudyError.duplicate }
                if let total = slice.totalInstances { hints.insert(total) }
                // Force JPEG validation during review instead of finding a
                // corrupt middle slice only after a family backup was created.
                let pixels = try slice.pixels()
                guard pixels.count == base.width * base.height * 2 else { throw StudyError.unsupported }
                if regular {
                    regular = slice.slope == base.slope && slice.intercept == base.intercept &&
                        abs(slice.position[0] - base.position[0]) < 0.00001 && abs(slice.position[1] - base.position[1]) < 0.00001
                }
                positions.append((slice.instance,entry.index,slice.position.last))
            }
            progress(entry.index+1,count)
        }
        positions.sort { $0.instance < $1.instance }
        let first = positions[0].instance
        guard positions.last?.instance == first + count - 1 else { throw StudyError.gap }
        var step:Double?
        if regular, let start = positions.first?.z, let end = positions.last?.z {
            let dz = (end - start) / Double(count - 1)
            if dz.isFinite, abs(dz) >= 1e-6, positions.enumerated().allSatisfy({ offset, item in
                guard let z = item.z else { return false }
                return abs(z - (start + dz * Double(offset))) <= max(1e-5, abs(dz) * 0.001)
            }) { step = dz }
        }
        let info = StudyInfo(width:base.width,height:base.height,firstInstance:first,modality:base.modality,
                             rowSpacing:base.spacing.first,columnSpacing:base.spacing.last,step:step,
                             seriesKey:StudyInfo.key(base),order:positions.map(\.index))
        try info.validate()
        self.info = info
        self.skipped = skipped
        self.data = data
        digest = Document.hash(data)
        name = base.seriesDescription.trim.or("\(base.modality) study")
        patientName = base.name.split(separator:"=").first.map { $0.split(separator:"^").joined(separator:" ") } ?? ""
        func day(_ value:String) -> String {
            guard value.utf8.count == 8 else { return "" }
            return value.prefix(4) + "-" + value.dropFirst(4).prefix(2) + "-" + value.suffix(2)
        }
        date = Day.date(day(base.studyDate))
        birth = day(base.birthDate)
        var messages = [String]()
        if !hints.isEmpty && hints != Set([count]) {
            let label = hints.count == 1 ? "The acquisition lists \(hints.first ?? count) images." : "Image counts differ between headers."
            messages.append("\(label) You selected \(count) slices. Check whether you have the whole series.")
        }
        if count > 1 && step == nil { messages.append("Only source slices are available for this geometry.") }
        if base.name.trim.isEmpty && base.birthDate.isEmpty { messages.append("No name or date of birth was found in the scan.") }
        self.warnings = messages
    }

    public func document(thumbnail:Data? = nil, filename:String = "CT study.zip") -> Document {
        var doc = Document(id:UUID(),filename:filename,digest:digest,size:data.count,pageCount:info.count,
                           pages:[],usedOCR:false,thumbnail:thumbnail,warnings:warnings)
        doc.study = info
        return doc
    }
}

private enum StudyError: LocalizedError {
    case selection, changed, unsupported, duplicate, gap, index, large
    var errorDescription:String? {
        switch self {
        case .selection: "Select one folder containing the CT slices directly, or up to 20,000 .dcm, .dicom or .dic files from one series."
        case .changed: "The selected study changed during import. Select the original again."
        case .unsupported: "Choose a CT series or a study ZIP exported by Mendgrove."
        case .duplicate: "This selection contains duplicate DICOM instances. Choose one complete series."
        case .gap: "The slice numbers skip one or more images. Choose a continuous set from one series."
        case .index: "This slice isn’t in the study."
        case .large: "The expanded series exceeds the size supported for review."
        }
    }
}

public extension StudySeries {
    func image(at index:Int) throws -> StudyImage {
        let slice = try slice(at:index)
        return try StudyImage(slice:slice,pixels:slice.pixels())
    }
    func volume(progress:(Int)->Void = {_ in}) throws -> StudyVolume {
        guard info.permitsVolume, let step = info.step else { throw StudyError.unsupported }
        return try StudyVolume(first:ascending(0),count:info.count,zSpacing:abs(step),
                               load:ascending,progress:progress)
    }
}

public extension StudyImport {
    func thumbnail(maxPixels:Int = 390) throws -> Data? {
        let middle = try series.slice(at:info.count / 2)
        let image = try StudyImage(slice:middle,pixels:middle.pixels())
        let raster = try image.image(window:StudyWindow(middle))
        let cap = min(1024,max(64,maxPixels))
        let w = max(1,Int(min(Double(cap),Double(cap) * image.aspect)))
        let h = max(1,Int(min(Double(cap),Double(cap) / image.aspect)))
        guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                      space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(raster,in:CGRect(x:0,y:0,width:w,height:h))
        return context.makeImage().flatMap { ScanEffects.encode($0) }
    }
}
