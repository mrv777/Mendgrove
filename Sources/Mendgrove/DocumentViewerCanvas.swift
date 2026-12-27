import AppKit
import PDFKit
import SwiftUI

enum ViewerMagnification { case fit, width, actual, larger, smaller }

@MainActor protocol ViewerViewport: AnyObject {
    func magnify(_ command: ViewerMagnification)
}

@MainActor @Observable final class ViewerZoom {
    @ObservationIgnored weak var target: ViewerViewport?
    var percent = 100

    func show(_ value: CGFloat, from target: ViewerViewport) {
        guard value.isFinite, value > 0 else { return }
        let percentage = Int(min(100_000, value * 100).rounded())
        guard percentage != percent else { return }
        // PDFKit sends scale notifications synchronously while SwiftUI is laying out its view.
        DispatchQueue.main.async { [weak self, weak target] in
            guard let self, let target, self.target === target else { return }
            self.percent = percentage
        }
    }
    func change(_ command: ViewerMagnification) { target?.magnify(command) }
}

struct DocumentPDFCanvas: NSViewRepresentable {
    let reader: DocumentReader
    let pdf: PDFDocument
    let page: Int

    func makeNSView(context: Context) -> ViewerPDF {
        let view = ViewerPDF()
        view.attach(reader: reader, pdf: pdf, page: page)
        return view
    }
    func updateNSView(_ view: ViewerPDF, context: Context) {
        if view.document !== pdf { view.attach(reader: reader, pdf: pdf, page: page) }
        else { view.display(page) }
    }
    static func dismantleNSView(_ view: ViewerPDF, coordinator: ()) {
        view.reader = nil
        view.document = nil
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ViewerPDF, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 460, height: 400))
    }
}

/// PDFView forwards some of its own Objective-C methods to its delegate, including
/// the scale adjustment callback. It must never be appointed as its own delegate.
private final class ViewerPDFLinks: NSObject, PDFViewDelegate {
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        DispatchQueue.main.async { [weak sender] in (sender as? ViewerPDF)?.blockedAction() }
    }
}

final class ViewerPDF: PDFView, ViewerViewport {
    weak var reader: DocumentReader?
    private let links = ViewerPDFLinks()
    private var activePage = 0
    private var pendingPage: Int?
    private var fitting: ViewerMagnification? = .fit
    private var layoutSize = CGSize.zero
    private var updatingScale = false

    func attach(reader: DocumentReader, pdf: PDFDocument, page: Int) {
        self.reader = reader
        reader.zoom.target = self
        displayMode = .singlePageContinuous
        displayDirection = .vertical
        displayBox = .cropBox
        displaysPageBreaks = true
        pageBreakMargins = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        backgroundColor = NSColor(Palette.recessed)
        delegate = links
        document = pdf
        minScaleFactor = 0.02
        maxScaleFactor = 12
        autoScales = false
        let center = NotificationCenter.default
        center.removeObserver(self, name: .PDFViewPageChanged, object: self)
        center.removeObserver(self, name: .PDFViewScaleChanged, object: self)
        center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: self)
        center.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: self)
        activePage = 0
        display(page)
    }

    func display(_ number: Int) {
        guard activePage != number, pendingPage != number else { return }
        pendingPage = number
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard !updatingScale, bounds.width > 1, bounds.height > 1, let document else { return }
        let changed = layoutSize != bounds.size
        layoutSize = bounds.size
        if let number = pendingPage, number > 0, number <= document.pageCount,
           let page = document.page(at: number - 1) {
            activePage = number
            pendingPage = nil
            if let fitting { apply(fitting, to: page) }
            go(to: page)
            reader?.zoom.show(scaleFactor, from: self)
        } else if changed, let fitting, let page = currentPage {
            apply(fitting, to: page)
        }
    }

    func magnify(_ command: ViewerMagnification) {
        guard let page = currentPage else { return }
        switch command {
        case .fit, .width: fitting = command
        default: fitting = nil
        }
        apply(command, to: page)
    }

    private func apply(_ command: ViewerMagnification, to page: PDFPage) {
        // PDFKit returns the unrotated crop bounds, including for landscape scans.
        let size = page.bounds(for: displayBox).applying(page.transform(for: displayBox)).size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        let horizontal = (bounds.width - 38) / size.width
        let vertical = (bounds.height - 30) / size.height
        let value: CGFloat = switch command {
        case .fit: min(horizontal, vertical)
        case .width: horizontal
        case .actual: 1
        case .larger: scaleFactor * 1.25
        case .smaller: scaleFactor / 1.25
        }
        let clamped = min(maxScaleFactor, max(minScaleFactor, value))
        guard !updatingScale, clamped.isFinite else { return }
        if abs(scaleFactor - clamped) > 0.0001 {
            updatingScale = true
            scaleFactor = clamped
            updatingScale = false
        }
        reader?.zoom.show(scaleFactor, from: self)
    }

    @objc private func pageChanged() {
        // Read the final page after AppKit has completed its scroll or layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, let reader, reader.zoom.target === self, reader.rasterPage == nil,
                  reader.tab == .preview, pendingPage == nil, let currentPage, let document else { return }
            let position = document.index(for: currentPage)
            guard position >= 0, position < document.pageCount else { return }
            activePage = position + 1
            reader.move(to: activePage)
        }
    }

    @objc private func scaleChanged() {
        if !updatingScale { fitting = nil }
        reader?.zoom.show(scaleFactor, from: self)
    }

    // Keep links, form submissions and remote-file actions inside the privacy boundary.
    override func perform(_ action: PDFAction) {
        if action is PDFActionGoTo { super.perform(action) }
        else { blockedAction() }
    }
    fileprivate func blockedAction() {
        reader?.recognitionError = "External actions are disabled in the document viewer."
    }
}

struct DocumentPhotoCanvas: NSViewRepresentable {
    let image: CGImage
    let zoom: ViewerZoom
    var highlight: CGRect?

    func makeNSView(context: Context) -> ViewerScroll {
        let view = ViewerScroll()
        view.display(image, zoom: zoom, highlight: highlight)
        return view
    }
    func updateNSView(_ view: ViewerScroll, context: Context) { view.display(image, zoom: zoom, highlight: highlight) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ViewerScroll, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 460, height: 400))
    }
}

private final class CenteredClip: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var result = super.constrainBoundsRect(proposedBounds)
        guard let documentView else { return result }
        let size = documentView.frame.size
        if result.width > size.width { result.origin.x = (size.width - result.width) / 2 }
        if result.height > size.height { result.origin.y = (size.height - result.height) / 2 }
        return result
    }
}

private final class PanImage: NSImageView {
    private var startingPoint: CGPoint?
    private var startingOrigin: CGPoint = .zero
    var highlight: CGRect? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let highlight else { return }
        let unit = 1 / max(0.01, enclosingScrollView?.magnification ?? 1)
        let rect = highlight.insetBy(dx: -5 * unit, dy: -3 * unit)
        let border = NSBezierPath(roundedRect: rect, xRadius: 4 * unit, yRadius: 4 * unit)
        NSColor.systemOrange.withAlphaComponent(0.12).setFill()
        border.fill()
        NSColor.systemOrange.setStroke()
        border.lineWidth = 2 * unit
        border.stroke()
    }

    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        guard let scroll = enclosingScrollView as? ViewerScroll else { return }
        if event.clickCount == 2 {
            scroll.magnify(scroll.magnification < 0.99 ? .actual : .fit)
            return
        }
        startingPoint = event.locationInWindow
        startingOrigin = scroll.contentView.bounds.origin
        NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = startingPoint, let scroll = enclosingScrollView else { return }
        let point = event.locationInWindow
        let next = CGPoint(x: startingOrigin.x - (point.x - start.x) / scroll.magnification,
                           y: startingOrigin.y - (point.y - start.y) / scroll.magnification)
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: next, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }
    override func mouseUp(with event: NSEvent) {
        startingPoint = nil
        NSCursor.openHand.set()
    }
}

final class ViewerScroll: NSScrollView, ViewerViewport {
    private let photo = PanImage()
    private weak var controls: ViewerZoom?
    private var source: CGImage?
    private var lastSize = CGSize.zero
    private var fit: ViewerMagnification? = .fit
    private var region: CGRect?
    private var focusRow = false
    private var pendingZoom: (scale: CGFloat, center: CGPoint)?

    func display(_ image: CGImage, zoom: ViewerZoom, highlight: CGRect? = nil) {
        guard source !== image || region != highlight else { return }
        if source == nil {
            contentView = CenteredClip()
            drawsBackground = false
            contentView.drawsBackground = false
            hasHorizontalScroller = true
            hasVerticalScroller = true
            autohidesScrollers = true
            scrollerStyle = .overlay
            minMagnification = 0.01
            maxMagnification = 10
            allowsMagnification = true
            photo.imageScaling = .scaleAxesIndependently
            photo.setAccessibilityLabel("Document image. Drag to pan or double-click to change zoom.")
            documentView = photo
            NotificationCenter.default.addObserver(self, selector: #selector(didMagnify),
                                                    name: NSScrollView.didEndLiveMagnifyNotification, object: self)
        }
        zoom.target = self
        controls = zoom
        let size = CGSize(width: image.width, height: image.height)
        // A higher-resolution rendering replaces the same image in place. Keep
        // the inspected point in the center instead of jumping to the page top.
        if let source, region == highlight, source.width != image.width || source.height != image.height {
            let x = size.width / CGFloat(source.width), y = size.height / CGFloat(source.height)
            let visible = contentView.bounds
            pendingZoom = (magnification / x, CGPoint(x: x * visible.midX, y: y * visible.midY))
        } else {
            pendingZoom = nil
        }
        source = image
        region = highlight
        photo.frame = CGRect(origin: .zero, size: size)
        photo.image = NSImage(cgImage: image, size: size)
        photo.highlight = highlight.map {
            let y = photo.isFlipped ? 1 - $0.maxY : $0.minY
            return CGRect(x: $0.minX * size.width, y: y * size.height,
                          width: $0.width * size.width, height: $0.height * size.height)
        }
        focusRow = highlight != nil && pendingZoom == nil
        lastSize = .zero
        fit = .fit
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard source != nil, lastSize != bounds.size, bounds.width > 1, bounds.height > 1 else { return }
        lastSize = bounds.size
        if let next = pendingZoom {
            pendingZoom = nil
            fit = nil
            magnify(next.scale, at: next.center)
        } else if focusRow, let region = photo.highlight {
            // Show the row with neighboring context, keeping small results legible.
            fit = nil
            focusRow = false
            let width = max(region.width, photo.frame.width * 0.38)
            let scale = min((bounds.width - 50) / width, (bounds.height - 40) / region.height, 1.5)
            magnify(scale, at: CGPoint(x: region.midX, y: region.midY))
        } else if let fit {
            magnify(fit)
        }
    }

    private func magnify(_ scale: CGFloat, at center: CGPoint) {
        setMagnification(max(minMagnification, min(maxMagnification, scale)), centeredAt: center)
        let visible = contentView.bounds
        let origin = CGPoint(x: center.x - visible.width / 2, y: center.y - visible.height / 2)
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: origin, size: visible.size)).origin)
        reflectScrolledClipView(contentView)
        controls?.show(magnification, from: self)
    }

    func magnify(_ command: ViewerMagnification) {
        let size = photo.frame.size
        guard size.width > 0, size.height > 0 else { return }
        let width = (bounds.width - 30) / size.width
        let height = (bounds.height - 30) / size.height
        let next: CGFloat
        fit = nil
        switch command {
        case .fit: fit = .fit; next = min(width, height, 1)
        case .width: fit = .width; next = width
        case .actual: next = 1
        case .larger: next = magnification * 1.25
        case .smaller: next = magnification / 1.25
        }
        let center = contentView.bounds
        setMagnification(max(minMagnification, min(maxMagnification, next)), centeredAt: NSPoint(x: center.midX, y: center.midY))
        if fit != nil {
            let visible = contentView.bounds
            let origin = CGPoint(x: (size.width - visible.width) / 2, y: size.height - visible.height)
            contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: origin, size: visible.size)).origin)
            reflectScrolledClipView(contentView)
        }
        controls?.show(magnification, from: self)
        if region != nil { photo.needsDisplay = true }
    }

    @objc private func didMagnify() {
        fit = nil
        controls?.show(magnification, from: self)
    }
}
