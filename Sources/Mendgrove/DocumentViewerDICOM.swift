import SwiftUI

/// This canvas intentionally exposes only pan, zoom and exact file export.
struct DocumentDICOMCanvas: View {
    let reader: DocumentReader
    let exporting: Bool
    let export: () -> Void

    var body: some View {
        if let image = reader.bitmap {
            VStack(spacing: 0) {
                DocumentPhotoCanvas(image: image, zoom: reader.zoom)
                    .accessibilityLabel("DICOM file identification image")
                Text("For file identification only. Use a clinical viewer to interpret the complete study.")
                    .smallLabel().multilineTextAlignment(.center).wrapText().padding(12)
                    .frame(maxWidth: .infinity).background(Palette.panel)
            }
        } else {
            EmptyMessage("photo.on.rectangle.angled", "DICOM original preserved",
                         "Mendgrove can preview some single-frame, uncompressed grayscale files. Export this original to open it in a dedicated DICOM viewer.") {
                Button("Export original…", action: export).disabled(exporting)
            }
        }
    }
}
