import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MendgroveCore

/// The pasteboard is read only for an explicit Paste action or the AppKit service callback.
/// Prefer PDF over any image representation so a multipage scan remains intact.
@MainActor enum CaptureReader {
    private static let supported:[UTType] = [.pdf,.heic,.jpeg,.png,.tiff,.heif,.webP,.gif]
    static func accepts(_ type:NSPasteboard.PasteboardType?) -> Bool {
        guard let type else { return false }
        return type.rawValue == UTType.image.identifier || supported.contains(where:{ $0.identifier == type.rawValue })
    }

    static func items(from board:NSPasteboard) throws -> [DocumentInput] {
        guard let list = board.pasteboardItems, !list.isEmpty else { throw LibraryError.invalid("Copy a PDF or photo first.") }
        guard list.count <= 300 else { throw LibraryError.invalid("Choose up to 300 items at a time.") }
        var inputs:[DocumentInput] = []
        var total = 0
        for entry in list {
            let available = entry.types
            let type = supported.first { available.contains(NSPasteboard.PasteboardType($0.identifier)) }
            guard let type, let suffix = type.preferredFilenameExtension,
                  let data = entry.data(forType:NSPasteboard.PasteboardType(type.identifier)), !data.isEmpty else {
                throw LibraryError.invalid("Copy a PDF or an image. For files in Finder, use Import files or drag them here.")
            }
            guard data.count <= VaultStore.maximumAttachmentBytes - total else { throw LibraryError.invalid("Choose up to 512 MiB of originals at a time.") }
            total += data.count
            let title = type == .pdf ? "Scan" : "Photo"
            let index = list.count > 1 ? " \(inputs.count + 1)" : ""
            inputs.append(.capture(name:"\(title) \(Day.key(.now))\(index).\(suffix)",data:data))
        }
        return inputs
    }

    static func paste(_ app:Session) {
        let board = NSPasteboard.general
        if board.availableType(from:[.fileURL]) != nil,
           let urls = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],!urls.isEmpty {
            app.receive(urls)
            return
        }
        do { app.receiveCapture(try items(from:board)) }
        catch { app.fail(error) }
    }
}

/// Let AppKit populate its own device list and handle Continuity Camera pairing.
struct CaptureControl: NSViewRepresentable {
    @Environment(Session.self) private var app
    @Environment(\.isEnabled) private var enabled
    func makeNSView(context:Context) -> ScanButton {
        let button = ScanButton(frame:.zero)
        button.bezelStyle = .rounded
        button.title = "Scan or paste"
        button.image = NSImage(systemSymbolName:"doc.viewfinder",accessibilityDescription:nil)
        button.imagePosition = .imageLeading
        button.imageScaling = .scaleProportionallyDown
        button.controlSize = .large
        button.font = .systemFont(ofSize:13,weight:.medium)
        button.target = button
        button.action = #selector(ScanButton.request(_:))
        button.toolTip = "Scan with a nearby iPhone or iPad, or paste an image or PDF"
        return button
    }
    func updateNSView(_ button:ScanButton,context:Context) {
        button.session = app
        button.isEnabled = enabled
    }

    @MainActor final class ScanButton:NSButton, @MainActor NSServicesMenuRequestor {
        weak var session:Session?
        override var acceptsFirstResponder:Bool { true }
        override func validRequestor(forSendType sendType:NSPasteboard.PasteboardType?,returnType:NSPasteboard.PasteboardType?) -> Any? {
            if sendType == nil, CaptureReader.accepts(returnType), session != nil, isEnabled { return self }
            return super.validRequestor(forSendType:sendType,returnType:returnType)
        }
        func readSelection(from pboard:NSPasteboard) -> Bool {
            guard let session, !session.showSheet, isEnabled else { return false }
            do {
                let incoming = try CaptureReader.items(from:pboard)
                session.receiveCapture(incoming)
                return true
            } catch { session.fail(error);return false }
        }
        override func rightMouseDown(with event:NSEvent) { present(at:event) }
        @objc func request(_ sender:Any?) { present(at:NSApp.currentEvent) }
        private func present(at event:NSEvent?) {
            guard session != nil,isEnabled else { return }
            window?.makeFirstResponder(self)
            let menu = NSMenu(title:"Scan or paste")
            let paste = menu.addItem(withTitle:"Paste Scan or Photo",action:#selector(pasteImage(_:)),keyEquivalent:"")
            paste.target = self
            paste.image = NSImage(systemSymbolName:"doc.on.clipboard",accessibilityDescription:nil)
            menu.addItem(.separator())
            let help = menu.addItem(withTitle:"How to scan with iPhone or iPad…",action:#selector(scanHelp(_:)),keyEquivalent:"")
            help.target = self
            help.image = NSImage(systemSymbolName:"questionmark.circle",accessibilityDescription:nil)
            if let event, event.type == .leftMouseUp || event.type == .rightMouseDown {
                NSMenu.popUpContextMenu(menu,with:event,for:self)
            } else {
                let devices = NSMenuItem(title:"Import from iPhone or iPad",action:nil,keyEquivalent:"")
                devices.identifier = NSMenuItem.importFromDeviceIdentifier
                menu.addItem(devices)
                menu.popUp(positioning:nil,at:NSPoint(x:0,y:bounds.height),in:self)
            }
        }
        @objc private func pasteImage(_ sender:Any?) { if let session { CaptureReader.paste(session) } }
        @objc private func scanHelp(_ sender:Any?) {
            session?.alert = "Choose Scan Documents or Take Photo in the Scan or paste menu when a nearby device appears. Both devices need Wi-Fi and Bluetooth and the same Apple Account with two-factor authentication.\n\nYou can also Control-click inside a folder in Finder, choose Import from iPhone or iPad, then drag the saved scan to Mendgrove."
        }
    }
}
