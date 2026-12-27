import Foundation
import MendgroveCore

/// Files received before library creation follow the same route as files
/// opened later. An explicit study selection and an in-memory scan retain
/// their intent even when the URL alone can't describe it.
enum IncomingRecords {
    case files([URL])
    case study([URL])
    case captures([DocumentInput])

    var count: Int {
        switch self {
        case .files(let files), .study(let files): files.count
        case .captures(let inputs): inputs.count
        }
    }

    var review: Panel? {
        guard count > 0 else { return nil }
        switch self {
        case .captures(let inputs): return .capture(inputs)
        case .study(let files): return .studyFiles(files)
        case .files(let files):
            if files.count > 1 && files.allSatisfy(StudyImport.isSlice) ||
               files.count == 1 && StudyImport.looksLikeExport(files[0]) {
                return .studyFiles(files)
            }
            if files.count > 300 || files.contains(where:{
                $0.hasDirectoryPath || (try? $0.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true
            }) { return .folder(files) }
            if files.count > 1 && files.allSatisfy({ ["fit","tcx"].contains($0.pathExtension.lowercased()) }) {
                return .watchFiles(files)
            }
            let formats = ["csv","tsv","json","xml","ccda","cda","zip","fit","tcx"]
            if files.count == 1 && formats.contains(files[0].pathExtension.lowercased()) { return .structured(files[0]) }
            return .files(files)
        }
    }
}
