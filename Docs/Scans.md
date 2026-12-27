# Reading records on this Mac

Mendgrove's scanner works on the supplied bytes in memory. It uses macOS frameworks and makes no network requests. It does not read adjacent files, follow links inside reports, send text to a generative AI service or overwrite a source document. A preview can still contain names and results visible on the page. Treat it as private.

## What to check

Before saving a reading, compare the selected person, collection date, test, result, qualifier, unit and reference interval with the original page. A suggestion includes its source row and page number. A displayed value like **< 0.01** means the result was reported as below 0.01. A column can be misread or missing, especially on a skewed photo or a scan with faint print.

Use the reference interval from that specific report. Laboratories and patient groups can have different ranges, including separate ranges for children and adults. [MedlinePlus explains reference ranges and comparability](https://medlineplus.gov/lab-tests/how-to-understand-your-lab-results/). The scanner never supplies a range from a lookup table. A labeled inclusive reference such as **≥ 40** or **≤ 100** can supply a lower or upper bound. A recognized reference column can also supply that label. A labeled strict reference such as **< 100** preserves the inequality, so a value of 100 is outside that interval. An unlabeled comparison may be a prior result. Check it in the original row.

Date suggestions require a labeled line for collection, sampling, service, examination, appointment or reporting. The scanner accepts ISO dates, English month names and U.S. month/day/year dates. Numeric slash dates show the assumed U.S. order. Review the date against the original, especially when both numbers could be months. Text suggestions never change a record date automatically. Date suggestions skip mixed rows, dates of birth, expiration dates, print timestamps and unlabeled dates.

## Finding the source

Use **Command-F** in the viewer to search indexed text. **Command-G** moves to the next match and **Shift-Command-G** moves back. Search includes any page text re-read during this session. Choose **Show on page** to locate the selected row in the preview. In a detected table, select a row number for the same comparison. Return to the text or table with the back action above the preview. Original file export always saves the unmodified source.

The outline is a visual guide. Check the numbers, units and column alignment yourself. The viewer uses local PDF text positions or on-device Vision observations. It can repeat text recognition for a scanned page when you ask to locate a match. If the transcript differs, only a unique matching line can supply a position. Ambiguous or missing positions may leave a row without a highlight. Locations stay in memory and are never added to the saved library.

For small print, choose **Fit Width** in the zoom menu. For large images and rendered PDF previews, **Higher Detail** loads a larger rendering when available. It keeps the current point in view. Standard PDF viewing uses PDFKit. Rotation, black and white enhancement, and a highlighted row use temporary rendered copies.

## Straightening a photographed page

Open the photo in **Preview** and choose **Straighten**. Compare the edges, headings and last row with the original. **Undo straighten** returns to the full photo and keeps any rotation or black and white adjustment. Straightening runs only on request and changes neither the saved text nor the original photo.

Use **Read page** to run local text recognition on the adjusted preview. Check the result in **Text** before saving anything. When you ask to locate a row, the viewer restores the crop used to find that row. Saved search text uses the original page as its reference. If the original photo cannot be matched, a highlight may be unavailable.

For best results, photograph one flat sheet against a contrasting surface. Fill most of the frame and leave a narrow border around all four corners. The detector can miss a sheet or crop a margin. It cannot reconstruct missing content, remove glare or flatten a curled page. This option applies to still photos and individual TIFF pages. It is unavailable for PDFs and DICOM.

[Vision document segmentation](https://developer.apple.com/documentation/vision/vndetectdocumentsegmentationrequest) locates the paper on an oriented copy up to 1,536 pixels on the longest side. Mendgrove requires one observation with at least 0.85 confidence, a short image edge of at least 420 pixels, and a sheet covering at least 28% of the frame. It skips nearly straight, clipped and extreme shapes. [Core Image perspective correction](https://developer.apple.com/documentation/coreimage/ciperspectivecorrection) uses the same corners for the preview and recognition. A shared [Core Image context](https://developer.apple.com/documentation/coreimage/cicontext) uses Metal when available, with a software rendering fallback. Apple Vision chooses its own compute devices.

## Correcting search text

Open **Text** and choose **Edit search text**. To start with a fresh transcription, choose **Recognize page** first, then **Review and save**. A new scan remains temporary until you save it. **Show saved text** discards the temporary scan. For images and eligible PDFs, compare the draft with the page beside it. Drag or zoom the preview to check a row.

Choose **Save search text** or press **Command-S** to replace the searchable text on this page. The viewer labels the page **Edited search text** and updates search results and suggested readings. The original attachment and existing linked records stay unchanged. A saved edit can replace an earlier transcription. Check a reading against the original before accepting it. Edited wording may no longer line up with a source highlight.

Edits fit within the first 200 pages and a total of 2,000,000 UTF-8 bytes for each file. The editor rejects an oversized edit without truncating another page. DICOM, encrypted PDFs and copy-restricted PDFs cannot be edited. Temporarily unlocking a PDF for viewing does not enable editing.

The viewer shows linked records 20 at a time for large files. Filter by name or unit, use the arrows to move between groups, or enter a group’s page number. The review action checks suggestions against saved readings from this file. It compares the title, exact value, case-sensitive unit, comparison sign and source page. A saved link without a page applies to the entire document.

## Input formats

| Input | Processing |
| --- | --- |
| PDF | Read selectable text with PDFKit. Group fragments by position to reassemble tabular rows. Use Vision when there is no readable text or a short text layer accompanies page artwork. Blank margins may be trimmed in the copy used for recognition. The full cropped page remains visible in the preview. A password-protected or copy-restricted PDF remains available for storage without extracting text. |
| JPEG, PNG, HEIC, TIFF and other supported raster images | Read orientation and downsample with Image I/O before accurate Vision text recognition. Process multi-page TIFFs in order. For animated and multi-frame images of other types, use the primary frame. |
| Plain text and Markdown | Read UTF-8, including files with a byte-order mark. UTF-16 and UTF-32 need a byte-order mark. CSV, TSV, JSON and XML can also be indexed as text. This step does not interpret them as structured clinical data. |
| DICOM | Keep the original without indexing text or patient metadata. Some files support a single identification image in the viewer. |
| Other binaries | Report that a text preview is unavailable so the caller can retain the original. |

[Vision text recognition](https://developer.apple.com/documentation/vision/vnrecognizetextrequest) uses accurate recognition, automatic language detection and no language correction. [Image I/O](https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex%28_%3A_%3A_%3A%29) honors embedded image orientation. PDF rendering honors page rotation. A sideways photograph without correct orientation metadata can still need manual rotation. For best results, fill the frame, hold the camera parallel to the page and avoid glare.

On macOS 26 or later, the separate table reader uses [RecognizeDocumentsRequest](https://developer.apple.com/documentation/vision/recognizedocumentsrequest) for one requested page. It is never run automatically by ordinary indexing. When the detector returns a clear header, the parser can separate a current result from an older result on the same row. Rows spanning multiple lines and ambiguous result columns are skipped for suggestions. The tables themselves remain available for review.

Both requests leave compute stages unassigned. This [lets Vision choose an available device](https://developer.apple.com/documentation/vision/vnrequest/setcomputedevice%28_%3Afor%3A%29) for each stage. The specific hardware used can vary across Macs, OS releases and workloads.

## DICOM file identification

The still image helps identify a file in the archive. It is unsuitable for diagnosis, measurement or assessing a complete study. A file can represent just one slice. Its displayed contrast, resolution and orientation can differ from a clinical viewer. Export the original to use a dedicated viewer with the complete study. **Keep the file private.** Embedded labels and the original metadata can contain personal information.

The viewer reads a narrow subset of [DICOM Part 10 files](https://dicom.nema.org/medical/dicom/current/output/chtml/part10/chapter_7.html). It requires the DICM prefix, uncompressed Explicit VR Little Endian encoding, defined element lengths, matching identifiers, a supported [single-image storage class](https://dicom.nema.org/medical/dicom/current/output/chtml/part04/sect_B.5.html) and a single grayscale frame. Supported classes include conventional CT and MR, computed radiography, presentation X-rays, single-frame ultrasound and secondary capture. Class membership alone does not guarantee a preview.

Pixels must follow the [Image Pixel Module](https://dicom.nema.org/medical/dicom/current/output/chtml/part03/sect_C.7.6.3.html) with 8 or 16 allocated bits, signed or unsigned samples and MONOCHROME1 or MONOCHROME2 polarity. The renderer accepts one [linear window](https://dicom.nema.org/medical/dicom/current/output/chtml/part03/sect_C.11.2.html), optionally with a positive rescale slope and intercept. Without a window, it maps the full stored sample range to 8-bit gray. Unsupported features include color, compression, non-square pixel spacing, overlays, display shutters, look-up table sequences and multi-frame data. The parser never follows a pixel URL or opens other files.

The preview accepts at most 128 MiB per file, 8 MiB before pixel data and 32,768 top-level elements. A frame may have up to 8,192 pixels per side and 16,777,216 pixels total. The still is limited to 1,800 pixels on its longest edge. Unsupported or incomplete data remains available for original export. The viewer omits enhancement, text recognition, reading extraction and table recognition for DICOM.

## Boundaries

The scanner recognizes a conservative subset of numeric readings with a unit on the same row. A missing suggestion says nothing about the significance of a result. A person can still inspect and transcribe the source. Dates, patient identities, diagnoses and medication schedules are never inferred from the candidates. One-sided result qualifiers remain attached to their values. The parser skips comma-formatted numbers, unmatched range units, reversed intervals and ambiguous rows. It does not combine isolated values across lines or pages.

The following are extraction limits. Storage or import may impose a separate file size limit.

| Resource | Limit |
| --- | --- |
| Input for indexing or thumbnail generation | 256 MiB |
| Pages indexed per PDF | 200 |
| Pages using OCR per document | 40, with selectable PDF text still indexed subject to the other limits |
| Indexed text per document | 2,000,000 UTF-8 bytes |
| Original raster size before downsampling | 125 megapixels and up to 65,536 pixels on each side |
| Longest OCR image edge | 2,400 pixels for PDF pages and 1,800 for photographs |
| Text regions per OCR page | 4,096 |
| Suggested readings per extraction | 500 |
| Suggested dates | 16 distinct page and date pairs, up to 20,000 lines in the first 200 pages or 2,000,000 UTF-8 bytes |
| Text search | First 10,000 matches, with up to 350 highlights around the active result |
| Structured table review per requested page | 30 tables, 1,000 rows, 128 cells per row and 2,000,000 UTF-8 bytes |
| Saved thumbnail | JPEG of the first page or primary frame, up to the requested size or 4,096 pixels on the longest edge |
| Viewer raster | 2,800 pixels on the longest edge or up to 4,600 on request. DICOM identification has a separate limit. |

## Integration and verification

Run the synchronous scanner off the main actor. Process large files sequentially to bound memory. Progress reports completed pages and the planned page count. Empty pages retain their original positions. The total page count may be larger than the indexed page array. Errors such as unsupported input and locked PDFs appear in the warnings. A locked PDF also sets the password-required flag. Cancellation throws between work stages.

The in-memory fixtures cover labeled dates, current and prior readings, inequalities, Markdown, search navigation, row locations, password protection, pagination, cancellation, orientation, PDF scaling and rotation, large raster images, thumbnail metadata, OCR and structured tables. Synthetic DICOM tests check exact pixel values, windowing, signs, polarity, unsupported encodings, truncation, safety limits and isolation from text extraction. Run this from the package root on macOS with Xcode 26 or later.

~~~sh
./Scripts/swift.sh test --filter 'Scan(Reader|DICOM|Date|Search|Correction|Perspective)Tests|LinkedReadingsTests|DocumentViewer(Perspective)?Tests'
~~~

Restricted test runners may block the IOSurface-backed pixel buffers used by Vision and Core Image. The graphics tests probe that Core Video requirement explicitly. Run them on a regular Mac to exercise recognition and perspective correction on synthetic skewed photographs. The structured table test also requires macOS 26.
