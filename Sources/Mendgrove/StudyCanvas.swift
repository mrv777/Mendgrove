import SwiftUI
import MendgroveCore

/// A single AppKit surface preserves pan and zoom while scrolling through
/// slices. The image always uses the physical pixel aspect ratio supplied by
/// the DICOM header. Coordinates returned to the reader are from the top left.
struct StudyCanvas: NSViewRepresentable {
    let reader:StudyReader
    let frame:StudyFrame
    func makeNSView(context:Context) -> StudySurface { StudySurface() }
    func updateNSView(_ view:StudySurface,context:Context) {
        view.update(reader:reader,image:frame.raster,aspect:frame.data.aspect,
                    zoom:reader.zoom,guides:reader.guides ? reader.crosshair : nil,resetID:reader.resetID)
    }
    func sizeThatFits(_ proposal:ProposedViewSize,nsView:StudySurface,context:Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by:CGSize(width:540,height:440))
    }
}

final class StudySurface:NSView {
    private weak var reader:StudyReader?
    private var image:CGImage?
    private var aspect:CGFloat = 1
    private var zoom:CGFloat = 1
    private var pan = CGPoint.zero
    private var guides:CGPoint?
    private var resetID = UUID()
    private var start:CGPoint?
    private var startOffset = CGPoint.zero
    private var scroll:CGFloat = 0
    private var dragged = false
    override var acceptsFirstResponder:Bool { true }
    override var isOpaque:Bool { true }
    private var fitted:CGSize {
        let inset = bounds.insetBy(dx:8,dy:8)
        let height = max(1,min(inset.height,inset.width / max(0.001,aspect))) * zoom
        return CGSize(width:height * aspect,height:height)
    }
    private var imageRect:CGRect {
        let size = fitted
        return CGRect(x:bounds.midX - size.width/2 + pan.x,y:bounds.midY - size.height/2 + pan.y,
                      width:size.width,height:size.height)
    }
    private func clamp() {
        let size = fitted
        let x = max(0,(size.width - bounds.width) / 2 + 8)
        let y = max(0,(size.height - bounds.height) / 2 + 8)
        pan.x = min(x,max(-x,pan.x)); pan.y = min(y,max(-y,pan.y))
    }
    func update(reader:StudyReader,image:CGImage,aspect:Double,zoom:CGFloat,guides:CGPoint?,resetID:UUID) {
        self.reader = reader; self.image = image
        self.aspect = min(1000,max(0.001,aspect)); self.zoom = zoom
        self.guides = guides
        if resetID != self.resetID { pan = .zero; scroll = 0; self.resetID = resetID }
        clamp()
        needsDisplay = true
    }
    override func layout() { super.layout(); clamp(); needsDisplay = true }
    override func draw(_ dirtyRect:NSRect) {
        NSColor(calibratedWhite:0.03,alpha:1).setFill()
        bounds.fill()
        guard let context = NSGraphicsContext.current?.cgContext, let image else { return }
        let target = imageRect
        context.interpolationQuality = .high
        context.draw(image,in:target)
        if let guides {
            let x = target.minX + target.width * guides.x
            let y = target.maxY - target.height * guides.y
            context.setStrokeColor(NSColor(calibratedRed:0.36,green:0.95,blue:0.86,alpha:0.86).cgColor)
            context.setLineWidth(1)
            context.move(to:CGPoint(x:target.minX,y:y)); context.addLine(to:CGPoint(x:x-7,y:y))
            context.move(to:CGPoint(x:x+7,y:y)); context.addLine(to:CGPoint(x:target.maxX,y:y))
            context.move(to:CGPoint(x:x,y:target.minY)); context.addLine(to:CGPoint(x:x,y:y-7))
            context.move(to:CGPoint(x:x,y:y+7)); context.addLine(to:CGPoint(x:x,y:target.maxY))
            context.strokePath()
        }
    }
    override func mouseDown(with event:NSEvent) {
        window?.makeFirstResponder(self)
        start = convert(event.locationInWindow,from:nil)
        startOffset = pan; dragged = false
    }
    override func mouseDragged(with event:NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow,from:nil)
        let dx = point.x - start.x, dy = point.y - start.y
        if !dragged && abs(dx) + abs(dy) < 3 { return }
        dragged = true
        pan = CGPoint(x:startOffset.x + dx,y:startOffset.y + dy)
        clamp(); needsDisplay = true
    }
    override func mouseUp(with event:NSEvent) {
        defer { start = nil }
        guard !dragged else { return }
        let point = convert(event.locationInWindow,from:nil), target = imageRect
        guard target.contains(point) else { return }
        let fraction = CGPoint(x:(point.x-target.minX)/target.width,y:(target.maxY-point.y)/target.height)
        reader?.pick(fraction)
    }
    private func magnify(by factor:CGFloat,at point:CGPoint) {
        let next = min(10,max(1,zoom * factor))
        let scale = next / zoom
        pan.x += (imageRect.midX - point.x) * (scale-1)
        pan.y += (imageRect.midY - point.y) * (scale-1)
        zoom = next; clamp(); reader?.zoom = next; needsDisplay = true
    }
    override func magnify(with event:NSEvent) {
        magnify(by:1+event.magnification,at:convert(event.locationInWindow,from:nil))
    }
    override func scrollWheel(with event:NSEvent) {
        if event.modifierFlags.contains(.option) {
            magnify(by:exp(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.012 : 0.13)),at:convert(event.locationInWindow,from:nil))
        } else if let reader {
            if event.phase == .began { scroll = 0 }
            scroll -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.11 : 1)
            let step = Int(max(-200,min(200,scroll)))
            scroll -= CGFloat(step)
            if step != 0 { reader.position += step * (event.modifierFlags.contains(.shift) ? 5 : 1) }
        }
    }
    override func keyDown(with event:NSEvent) {
        let delta = event.modifierFlags.contains(.shift) ? 10 : 1
        guard let reader else { return }
        switch event.keyCode {
        case 123,125: reader.position -= delta
        case 124,126: reader.position += delta
        case 115: reader.position = 0
        case 119: reader.position = reader.count - 1
        default: super.keyDown(with:event)
        }
    }
}
