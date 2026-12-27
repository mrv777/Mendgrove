import AppKit
import Foundation

// Run on a Mac with xcrun swift Scripts/CheckSymbols.swift. Check every directly
// named symbol and enum return value in the source against the local OS.
let manager = FileManager.default
let root = URL(fileURLWithPath: manager.currentDirectoryPath).appendingPathComponent("Sources")
let files = manager.enumerator(at:root,includingPropertiesForKeys:nil)!
var candidates = Set<String>()
for case let file as URL in files where file.pathExtension == "swift" {
    let source = try String(contentsOf:file,encoding:.utf8)
    for match in source.matches(of: #/(?:systemName:|systemImage:|SymbolTile\(name:|symbol:|icon:|icon =|ViewerIcon\("[^"]+",)\s*"([a-z0-9][a-z0-9.-]*)"/#) {
        candidates.insert(String(match.1))
    }
    for scope in source.matches(of: #/var (?:symbol|icon):\s*String\s*\{([\s\S]*?)\n {0,8}\}/#) {
        for match in scope.1.matches(of: #/"([a-z0-9][a-z0-9.-]*)"/#) { candidates.insert(String(match.1)) }
    }
    for match in source.matches(of: #/"([a-z0-9]+(?:\.[a-z0-9]+)*\.(?:fill|badge|circle|rectangle|magnifyingglass|square|triangle|slash|viewfinder|angled|gearshape|bubble|chevron|arrow|person|grid|clipboard|doc|up|down|left|right|text|cross|forward|backward|arrowpath|dotted|and|vertical|horizontal|photo))"/#) {
        candidates.insert(String(match.1))
    }
}
let missing = candidates.filter { NSImage(systemSymbolName:$0,accessibilityDescription:nil) == nil }.sorted()
print("Checked", candidates.count, "SF Symbols")
if !missing.isEmpty { print("Unavailable",missing); exit(1) }
