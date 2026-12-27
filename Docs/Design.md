# Design and implementation choices

Mendgrove helps families find an original document, see what changed since a visit, and prepare information for one person. The working library stays on the Mac. Export and restore move it to another computer.

## What informed the product

| Reference | Useful pattern | How it appears in Mendgrove |
| --- | --- | --- |
| [Apple Health](https://support.apple.com/en-us/104997) | A small set of personal highlights helps people find familiar measurements. | Overview prioritizes pinned series. When the history consists mainly of one-off lab panels, report cards and the latest-values table take priority. |
| [MyChart family access](https://www.mychart.org/l/en-us/help/proxy/) | Clearly distinguish whose chart is open. | The selected profile stays in the sidebar, toolbar and editing sheets. Search, readings and the assistant operate within that profile. Every profile remains available to this Mac login. |
| [Guava](https://guavahealth.com/faq) and its [family features](https://guavahealth.com/plans) | People need to organize documents from multiple sources and prepare for appointments. | The original, recorded readings, date, lab, units and page link travel together. Visit prep lets the user narrow the selection before sharing. |
| [CareClinic](https://careclinic.io/getting-started/care-team-sharing/) | Shared planning is helpful when several people have appointments or routines. | The family agenda brings together scheduled items and opens the correct person's record. |
| [Research on lab-result display](https://www.jmir.org/2024/1/e53993/) and [MedlinePlus guidance](https://medlineplus.gov/lab-tests/how-to-understand-your-lab-results/) | Lab values need labels, reference intervals and context. | Reported limits, strict signs, calculated labels, qualifiers and original source pages remain visible. Matching tests by name never establishes clinical equivalence. |

![Family profiles and the shared agenda in the sample library](Screenshots/Family.png)

## Mac interaction

Apple’s [sidebar](https://developer.apple.com/design/human-interface-guidelines/sidebars) and [menu](https://developer.apple.com/design/human-interface-guidelines/menus) guidance informed the stable navigation order, current-item checkmarks, searchable commands and native keyboard equivalents. The window uses a SwiftUI split view with a standard Mac toolbar. Choosing the active page again keeps the current work in place.

**Family** is the starting point for another person’s overview. The sidebar switcher keeps a browsing section such as Documents or Lab results open and clears the previous person’s selection. Questions and visit drafts stay with their owner. A search field appears in the switcher when there are more than six active profiles. In the shared calendar, each new appointment or task starts by choosing a person.

Following Apple’s [materials](https://developer.apple.com/design/human-interface-guidelines/materials) and [accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility) guidance, records use a stable opaque backing with restrained accents. The active profile uses a photo or initials. Flags include text. Charts have source tables, and the sleep chart can switch to a keyboard-accessible table. The [icon](https://developer.apple.com/design/human-interface-guidelines/app-icons) uses a heartleaf silhouette across the app, backup document and printed summaries. SwiftUI draws the lake scene locally.

The first screen changes with the available data. A profile with repeated readings gets highlights. A profile with reports gets collections and quick access to recent imaging. A short, single-source history with two or three distinct times can use a side-by-side table. Empty cells remain visible. Each number opens the underlying entry. Document-linked readings carry a warning about print and update times.

The [plain-language guidance in Health Literacy Online](https://odphp.health.gov/healthliteracyonline/create-actionable-content/write-plain-language) informed the short answer headings and the built-in glossary. The glossary uses general descriptions and reading links from [MedlinePlus](https://medlineplus.gov/lab-tests/). Background reading included [cholesterol ratios](https://www.mayoclinic.org/diseases-conditions/high-blood-cholesterol/expert-answers/cholesterol-ratio/faq-20058006), [iron binding measurements](https://www.labcorp.com/tests/001321/iron-and-total-iron-binding-capacity-tibc) and [granulocytes](https://my.clevelandclinic.org/health/body/22016-granulocytes). The app looks for complete known names and checks the specimen where applicable. No personal value is part of the reference URL.

![A report-first overview with a generated imaging test pattern](Screenshots/Reports.png)

[Swift Charts](https://developer.apple.com/documentation/charts) provides chart marks and [selection](https://developer.apple.com/videos/play/wwdc2023/10037/). No point is created for an absent observation. Source and unit are part of each series key. Chart comparisons share a timeline and offer overlaid curves only for matching units. Exact numeric results support descriptive changes and averages. The app provides no clinical interpretation of those changes.

Following [Apple’s guidance on offering help](https://developer.apple.com/design/human-interface-guidelines/offering-help), short tooltips explain icons and less familiar actions. Dates, units, coverage and important qualifications stay visible. Detailed charts use the pointer position to find the nearest original reading, even when the plotted line is sampled for speed. The card moves away from the point. The corresponding readings remain available without hovering.

![A fictional measurement history showing a reported limit](Screenshots/Measurements.png)

## Why native Swift

[Electron](https://www.electronjs.org/docs/latest) bundles Chromium and Node.js for a consistent cross-platform web runtime. [Tauri](https://v2.tauri.app/reference/webview-versions/) uses the platform webview and could be a good fit for a cross-platform team. This project has one native target. SwiftUI, AppKit and Swift Charts give direct access to the Mac window, keyboard, [PDFKit](https://developer.apple.com/documentation/pdfkit/pdfview), drag and drop, printing, the file system, [Continuity Camera](https://developer.apple.com/documentation/appkit/supporting-continuity-camera-in-your-mac-app) and Apple's ML frameworks. The resulting app has no private browser runtime or background web server.

Swift Package Manager builds a small executable and a core module shared with tests. A shell script compiles icons and bundles a standalone arm64 app. Apple silicon is the only supported architecture. The system SQLite and compression libraries handle the library file. A pinned static libjpeg-turbo build adds support for a specific lossless CT transfer syntax.

## Intelligence on Apple silicon

- [Vision](https://developer.apple.com/documentation/vision/vnrequest/setcomputedevice%28_%3Afor%3A%29) can choose among supported compute devices for each stage. The app reports available devices under **Library & backups → On this Mac**. It leaves scheduling to macOS. A listed Neural Engine does not guarantee that every page runs there.
- PDFKit first reads available document text. Vision OCR handles scans and photos. On macOS 26, [document recognition](https://developer.apple.com/documentation/Vision/RecognizeDocumentsRequest) can identify tables for manual review. [Core Image](https://developer.apple.com/documentation/coreimage/cicontext) and Metal support previews and optional corrections.
- Overview builds the saved summary off the main thread. It waits briefly before requesting on-device selection to avoid starting a generation during fast profile switches. Each selection uses one person’s records. The app renders values, comparisons, dates, calendar entries and links from the originals. An excerpt must match an intact sentence from one short note. The summary cache holds at most 12 profiles in memory, is keyed to the profile, day and exact inputs, and clears when a record changes or another library opens.
- On eligible systems, [Foundation Models](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel) supports summaries of matching passages and drafts from selected excerpts. The [Assistant guide](Assistant.md) covers question routing, quotation checks, optional English text matching and other models considered. See [Apple's acceptable use requirements](https://developer.apple.com/support/terms/acceptable-use-requirements-for-the-foundation-models-framework/). Source markers help locate the input. They cannot establish factual correctness.
- For [Ollama](https://docs.ollama.com/faq) or [LM Studio](https://lmstudio.ai/docs/developer/core/server), run a trusted downloaded model and start its server separately. Choose the provider, find its models, select one and review the exact text. The app restricts its model requests to loopback and rejects redirects. A local server can still forward or retain a request. Ollama documents the `OLLAMA_NO_CLOUD=1` option. For Ask, review each request. Closing the assistant clears that server choice.
- [Apple Health data export](https://support.apple.com/en-ca/guide/iphone/iph5ede58c3d/27/ios/27) and vendor files avoid requiring an iPhone companion, live pairing, a vendor API account or a continuously running service. See Apple's [HealthKit availability](https://developer.apple.com/documentation/healthkit/hkhealthstore/ishealthdataavailable%28%29).

## Storage and responsiveness

A profile index groups readings, search fields and references to the history. The app loads original bytes on demand. Document thumbnails use a bounded decoded-image cache. Search, recognition, structured parsing, PDF generation and larger revisions use worker tasks. SQLite writes are transactional, with 512-record metadata blocks and separately stored file chunks. See [the file format](Vault.md) for details. Loading a library creates no CT volume. A compatible volume is built on demand when opening the front or side view.

The optional GitHub update check starts unconfigured. macOS manages Apple model downloads. The app can request optional English language assets after confirmation. Reference links open in the user’s browser. The build wrapper needs the published JPEG source archive on first use. No analytics service is included.
