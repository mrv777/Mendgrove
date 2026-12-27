# CT studies

Use **File → Import CT Study…**. Choose the folder containing a single series of DICOM images, a selection of its slices, or a study ZIP exported by Mendgrove. Select the person first. Check the identifiers, date, number of slices, dimensions and warnings before saving. Keep all original diagnostic media, recovery notes and clinical reports.

![A geometric test stack used for interface verification](Screenshots/Imaging.png)

The illustration shows generated shapes. It contains no patient scan.

## Reading a study

- **Source** displays individual images in scanner instance order. Scroll, use the slider or arrow keys, or click the current number to jump. Use the magnifiers or pinch to zoom. Drag to pan.
- **Front** and **Side** are reformatted views for compatible stacks. They build in memory on first use. A click in an image sets a shared location. The views respect [pixel spacing and image position](https://dicom.nema.org/medical/dicom/current/output/chtml/part03/sect_C.7.6.2.html). The [window and level controls](https://dicom.nema.org/medical/dicom/current/output/chtml/part03/sect_C.11.2.html) change only the preview.
- Use **Note on slice** to link a thought to a specific source image. Open a linked entry from the details pane. The source number returns you to that slice.
- Export one source image or the ZIP from the actions menu. A study ZIP contains the original slice bytes. Separate supporting files and the notes you create travel in the full library backup. Original files can include patient identifiers.

This viewer is for personal reference and organization. Use the original study and an appropriate clinical viewer for interpretation. A passing import cannot establish that an entire acquisition or all its series were supplied.

## Compatibility

Mendgrove accepts a subset of classic CT Image Storage. It reads single-frame Part 10 files with a 16-bit container, MONOCHROME2 pixels and explicit little-endian headers. Native pixel data can contain signed or unsigned 12–16 bit samples. Compressed support covers unsigned 16-bit [JPEG Lossless SV1](https://dicom.nema.org/medical/dicom/2024c/output/chtml/part05/sect_10.2.html) using the [libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo/releases/tag/3.2.1) decoder. Frames follow [DICOM encapsulation](https://dicom.nema.org/medical/dicom/current/output/chtml/part05/sect_A.4.html).

Enhanced multiframe objects, other modalities, arbitrary transfer syntaxes and general PACS folders can require a different reader. Select the folder directly containing `.dcm`, `.dic` or `.dicom` files. The importer checks series identity, patient information, dimensions, unique instances and continuous numbering. The study ZIP reader accepts this app’s stored-entry format. Expand an unrelated vendor archive locally and select a compatible folder.

Limits are 20,000 slices, 128 MiB per slice and 512 MiB per stored archive. Reformatting requires an axis-aligned regularly spaced series and a pixel volume of at most 700 MiB. Opening the app does not create a volume. Ordinary source navigation reads one image at a time.
