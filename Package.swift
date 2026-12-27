// swift-tools-version: 5.10
import PackageDescription
import Foundation

// Scripts/jpeg.sh prepares the pinned, macOS 15-compatible static library.
let jpegTurbo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent(".build/jpeg-3.2.1-arm64-macos15").path

let package = Package(
    name: "Mendgrove",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "Mendgrove", targets: ["Mendgrove"])],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "CMendgroveJPEG",
                cSettings: [.unsafeFlags(["-isystem", "\(jpegTurbo)/include"])],
                linkerSettings: [.unsafeFlags(["-Xlinker", "\(jpegTurbo)/lib/libjpeg.a"])]),
        .target(name: "MendgroveCore", dependencies: ["CSQLite", "CMendgroveJPEG"]),
        .executableTarget(name: "Mendgrove", dependencies: ["MendgroveCore"]),
        .testTarget(name: "MendgroveCoreTests", dependencies: ["MendgroveCore"]),
        .testTarget(name: "MendgroveAppTests", dependencies: ["Mendgrove", "MendgroveCore"])
    ]
)
