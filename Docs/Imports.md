# Reviewing structured health records

Choose one export at a time. Check the person, source, date, unit, result, comparison sign and reference limits before saving. Keep the original export, especially if it contains scans, clinical narratives, device details or a mix of household members. These readers extract a supported subset and do not replace the original.

All parsing occurs on this Mac. The readers return drafts. They never contact a patient portal, fetch a linked file, load external XML entities, call an AI service, write to the vault or edit the source. A file stored in a cloud-synced folder may still be downloaded or synced by macOS.

## Choosing a folder or large batch

Drag a folder into Mendgrove or use **⌘I** to select files and folders. Confirm the destination profile at the top. This first step lists names, relative paths, types and sizes. Files start unchecked. Mendgrove waits until you continue to the next review before reading the selected contents. It checks that the files and parent folders still match the listing first. A change can require refreshing the list.

* Leave **Include subfolders** off to list just the top level. Turning it on or refreshing with **⌘R** clears the selection. Use **⌘F** to search names, relative paths or types. You can also filter by file category.
* Select individual files or use **Select batch**. Each batch holds at most 300 files and 512 MiB of originals together. **⌘A** selects the current batch when neither the search field nor the batch number is being edited. Changing filters or batches preserves individually selected files. **Use this batch** replaces that selection. **View selection** shows all selected files together. Verify that each belongs to the displayed person.
* Move between batches with **⌘[** and **⌘]**, or enter a batch number. To continue after saving, reopen the same folder with the same subfolder setting and filters, then choose the next batch. Files are sorted by relative path. Changing the source can move batch boundaries. Document review checks for identical file contents already saved for this person.
* For a single CSV, TSV, XML, C-CDA, FIT, TCX, JSON or ZIP, choose **Review entries** to parse supported data or **Original only** to keep the file. **Entire ZIP only** retains the whole archive including unrelated files. For a selection of FIT or TCX files, choose **Review watch data** or **Originals only**. Other mixed selections go to document review. Structured exports in that batch are kept as originals. Select each one separately to import its entries. The folder list never expands archives.

**Skipped items** explains why a file or folder was left out. A skipped folder counts once. Hidden items, links, Finder aliases, apps, packages, backup libraries, database sidecars, empty or oversized files and nested volumes are excluded. Mendgrove skips recognized project and imaging-study directories, including folders with source manifests or a DICOMDIR index. Choose individual files from those directories when needed. Folder discovery recognizes common PDFs, photos, documents, individual DICOM files and data exports. Explicitly selected regular files can use other extensions.

The listing is bounded to 20,000 visited items including the selected roots, 2,000 folders and 12 MiB of displayed file paths. A subfolder depth limit of 12 excludes deeper folders. For a larger collection, choose smaller subfolders separately. The selection and batch position last only for this review.

## Measurements from a spreadsheet

For [watch and scale spreadsheets](WatchCSV.md), choose one English-language report per UTF-8 CSV or TSV. Supported layouts include selected Garmin Connect Activities and Weight reports, blood pressure rows labeled in mmHg, legacy Fitbit Activities and Body reports, legacy Oura Trends and WHOOP physiological cycles. Garmin workout distance and ascent need explicit units in the column heading or cells. Workout duration comes from the Time column. Summary rows and entries with unknown dates are skipped.

Save a UTF-8 CSV with a header row and one numeric measurement per row. This fictional example uses all the standard columns.

```csv
date,title,value,unit,low,high,qualifier,source,notes,patient
2025-05-03,Height,158.4,cm,,,,Example Clinic,Annual visit,Robin
2025-07-04,Sample marker,3.2,mg/L,2,6,,West Lab,"First draw, morning",Robin
2025-08-01,Sample marker,1.5,mg/L,2,6,<,West Lab,Below detection limit,Robin
```

* Only `title` and `value` are required. Column order is flexible. Common alternatives include `test name`, `result`, `units`, `collection date`, `ref low`, `ref high`, `lab`, `patient name` and `patient ID`. If two headers map to the same field, rename or remove the extra column. Unknown columns are counted and ignored.
* Comma, tab and semicolon delimiters are supported. Quote fields that contain the delimiter or a line break. Double a literal quote inside a quoted field. Leading and trailing whitespace is trimmed.
* Use decimal points without thousands separators. Scientific notation is supported. Put `<`, `<=`, `>` or `>=` in the qualifier column or immediately before the number. A number with a comparison sign is a limit, so avoid treating it as an exact reading.
* Supply the reporting lab’s low and high limits when available. A simple numeric interval in `reference range` also works. Ambiguous ranges stay in notes. Invalid values, conflicting signs, missing names and incorrectly sized rows are skipped with counts. A malformed quote stops the whole read.
* Use `YYYY-MM-DD` or a timestamp such as `2025-03-17T08:45:00-05:00`. Slash dates use US month/day/year with a warning. Date-only values use local noon. A timestamp with an offset preserves the instant and may display on a different date after travel. Missing and incomplete dates remain unset. Unreadable date text goes into notes.

## Apple Health

On iPhone, use [Export All Health Data in Health](https://support.apple.com/en-ca/guide/iphone/iph5ede58c3d/27/ios/27). Transfer the archive privately to the Mac. Choose `export.zip` in **Import health records**, or select an already extracted `apple_health_export/export.xml`. Apple’s [HealthKit availability guide](https://developer.apple.com/documentation/healthkit/setting-up-healthkit) explains the limits on direct Mac access.

Mendgrove reads exactly one regular file named `apple_health_export/export.xml` or `export.xml`. It checks the archive headers, streams the selected entry through the Mac’s built-in [zlib](https://zlib.net/manual.html) or reads stored bytes, and verifies its final size and CRC-32 before showing drafts. It creates no temporary XML file and never expands other entries. The checksum detects corruption and cannot establish who created the export. Use a trusted source.

The review excludes ECG CSVs, workout routes, separate clinical files and attachments. **Attach entire ZIP** saves the original archive, including those files and any unselected records. Leave this off to save only the selected entries. Check that everything in an archive belongs to this person before attaching it.

The primary XML records are streamed. Health exports generally do not identify the account holder by name. Always confirm the person. Apple’s [blood pressure correlations](https://developer.apple.com/documentation/healthkit/hkcorrelationtypeidentifier/bloodpressure) can carry both values inside a single entry. Mendgrove recovers pairs with matching times, sources and units, links the companion value in each note and suppresses matching top-level copies in either order. Systolic and diastolic readings remain separate chart series. Incomplete or conflicting pairs are skipped. Other nested records can repeat primary values and are skipped. Ring summaries, metadata, clinical attachments and most category records are outside this reader.

**Workout sessions** use the recorded start timestamp and offset, source name and activity. [Apple workout duration](https://developer.apple.com/documentation/healthkit/hkworkout/duration) can account for pauses. Mendgrove uses the supplied duration and converts explicit milliseconds, seconds or hours to minutes. It never infers the duration by subtracting timestamps. Missing or ambiguous start times and unknown duration units are skipped.

When available, the review includes the workout’s total distance and active energy. Direct [workout statistics](https://developer.apple.com/documentation/healthkit/hkworkout/allstatistics) can fill absent totals and supply average and peak heart rate or average running and cycling power. These measurements retain their exported units. Multiple competing statistics for one measurement are skipped. A second session with the same source, sport and start instant is skipped with a warning. Routes, events, nested sessions and split statistics stay out of the workout table. Daily records can include the same activity. Avoid adding workout values to daily totals.

| Record type | Drafts |
| --- | --- |
| Weight, height, body temperature, blood pressure, resting pulse, body composition and most other point readings | Individual values at the recorded time |
| Steps, movement distances, activity energy, exercise time, daylight and dietary quantities | Daily sums |
| Heart rate, heart rate variability, respiratory rate, oxygen saturation, walking speed and selected exercise signals | Daily arithmetic means with sample count, minimum and maximum in notes |
| Blood glucose | Individual readings through 24 per source, unit and day. Above 24, a daily arithmetic mean with count and extremes |
| Environmental and headphone sound levels, sound reduction and underwater depth | Highest recorded value for each day |
| [Stand or roll hours](https://developer.apple.com/documentation/healthkit/hkcategorytypeidentifier/applestandhour) | Distinct hours Apple marks as qualifying, by source and recorded offset. Standing time in minutes is a separate measurement |
| [Sleep](https://developer.apple.com/documentation/healthkit/hkcategoryvaluesleepanalysis) | Total hours asleep by calendar day. Core, Deep and REM sleep also appear in minutes when explicitly labeled. Awake and in-bed records are excluded |

Summaries key on the exact quantity type, source name, unit and recorded civil date. Individual readings retain the recorded timestamp in notes. Summaries record the source day in notes and use local noon for display. The review checks this recorded day on later imports, even if the Mac’s time zone has changed. Earlier imports without a recorded day fall back to the displayed date.

Amounts spanning midnight count toward their start date except sleep. Sleep uses elapsed time between the two instants and splits consecutive dates at midnight using the start offset. Sleep periods longer than 24 hours or with ambiguous boundaries are skipped. Travel and offset changes near midnight can still affect how elapsed time is assigned to each day.

Overlapping sleep intervals from one source count once toward the total. A broad asleep period can include shorter stages. The total already includes those minutes and may cover more time than the available stage labels. If two different stages overlap, Mendgrove keeps total sleep for that day and omits its stage breakdown for that source. Garmin supplies its own sleep date, so one night may appear under different days across sources.

Apple’s [percentage unit](https://developer.apple.com/documentation/healthkit/hkunit/percent%28%29) uses fractions from 0 to 1. A value of 0.97 with unit `%` is displayed as 97%. These conversions are marked. Invalid fractions are skipped. Other units retain their exported spelling.

A phone and watch can record the same walk. Different source names stay separate, and devices with the same name may overlap. No source-priority or overlap correction is applied to quantities. A daily mean gives every recorded sample equal weight. This can differ from Apple’s own totals and averages.

## Garmin Connect and other watches

See [Import Garmin records](Garmin.md) for how to choose between account exports, daily wellness files and individual workouts.

Mendgrove reads exported files locally. It has no watch pairing, sign-in, background sync or automatic cloud access. Export one person’s data at a time. In **Import health records**, select an individual file or ZIP. Check the profile, source, time, units and warnings before saving.

* For [Garmin Connect](https://support.garmin.com/en-US/?faq=W1TvTPW8JZ6LfJSfK512Q8), choose an original FIT activity, a TCX activity, a daily wellness ZIP of FIT files, or a copy of the account export. For [Polar Flow](https://support.polar.com/en/export-training-sessions-flow?category=settings&product_id=96346), choose FIT or TCX. [Suunto](https://us.suunto.com/pages/what-type-of-files-can-i-export-from-the-suunto-app) offers FIT workouts. Other devices may write compatible files. Available fields vary by device, software and export.
* Drag several FIT and TCX files from the same person together to analyze a collection without first making a ZIP. Each file can be up to 64 MiB. A batch can hold up to 300 files or 512 MiB in total. Identical files count once. The reader combines samples across files by recorded day and device. Check the warnings for conflicting readings, time zone assumptions and missing fields. A corrupt file stops the whole batch.
* **Attach originals** in a batch keeps every distinct file in Documents, including any sessions or fields you leave unchecked. Mendgrove reuses matching files already in this profile. Readings link to the single file they came from when possible. A daily summary that combines data from multiple files has no single link. Keep originals separately if you leave that option off.
* A FIT or TCX activity contributes the workout measurements it contains and Mendgrove supports. A file with distance, duration or heart rate can yield several chartable readings. For wellness FIT files, the reader groups supported samples by source and recorded day. When an offset is unavailable, the Mac’s time zone determines the day. A daily mean gives equal weight to individual samples. A walking or running counter is the highest recorded value for that activity. Check it separately from a daily step total.
* Garmin account ZIPs can include daily and sleep JSON under `DI_CONNECT`. Mendgrove recognizes `DI-Connect-Aggregator/UDSFile_*.json` and `DI-Connect-Wellness/*sleepData*.json` inside that directory. A wrapper folder is allowed. Recognized daily or sleep arrays can also be chosen as individual JSON files. The review uses the exported calendar date. A sleep total uses the reported duration when available or combines deep, light and REM sleep when all three are present.
* When daily or sleep summaries are present in an account ZIP, Mendgrove reads those summaries and skips FIT and TCX files to prevent overlap. Select an activity file or activity ZIP separately to review workouts. Nested archives stay closed. A ZIP combining Apple Health with a Garmin account or other watch data must be separated before review. Structured review excludes the whole Garmin account archive because it can include unrelated files.
* In a FIT or TCX ZIP, Mendgrove checks each selected member’s size and CRC-32 before decoding it. Byte-identical copies count once. Different files describing the same workout can still overlap, especially across different export formats or devices. Choose one source per workout. Watch files can lack a patient name. Never combine unnamed records from different people into one archive.
* For [Fitbit or Google Health](https://support.google.com/googlehealth/answer/14236615?hl=en), choose one person’s Takeout ZIP directly or a [supported dated JSON or CSV file](Fitbit.md). Keep the supplied filenames. Review steps, heart rate and sleep. Google step and heart-rate spreadsheets use UTC days. Sleep spreadsheets use the recorded wake offset. Older JSON keeps the calendar day in the data. Across files in a ZIP, identical samples count once and conflicting values suppress that measurement for the affected day. If both formats cover a metric, only its newer CSV files are used. Structured review keeps the full Takeout archive outside the library because it may include unrelated account data.

The extracted measurements leave out route coordinates. **Attach entire file** or **Attach entire ZIP** preserves the full export, which can include locations, account identifiers and records you did not select. Leave it off to save only reviewed entries. A wearable original linked through structured review has no searchable text preview. Export that document to retrieve its original bytes.

After you save an Apple Health or watch import, **Watch data** opens automatically. A standalone blood pressure spreadsheet opens **Timeline** instead. The same rules apply to a pasted watch or blood pressure report.

## FHIR R4 JSON

Choose a JSON [Bundle](https://hl7.org/fhir/R4/bundle.html) or a single R4 resource. The reader resolves exact in-file [references](https://hl7.org/fhir/R4/references.html) and uses names and IDs for review. Missing subjects remain unidentified. In a mixed file, unidentified resources are reviewed separately, with each panel’s components kept together. Duplicate reference targets stop the import. Conflicting names and different patient references can prevent attaching the full file, including identities found on skipped resources. A paginated Bundle contributes only the current file.

* [Observation](https://hl7.org/fhir/R4/observation.html) quantities, integer results, components such as blood pressure, comparators and simple matching reference ranges become measurements. A distinct [quantity code](https://hl7.org/fhir/R4/datatypes.html#Quantity) is retained in notes. Conflicting unit codes or systems prevent automatic use of a reference interval. Multiple, qualified or inconsistent ranges are described in notes. String, coded and Boolean answers become notes. Missing, conflicting or unsupported values are counted and skipped.
* [MedicationRequest](https://hl7.org/fhir/R4/medicationrequest.html), MedicationStatement, AllergyIntolerance, Condition, Immunization, Encounter, Procedure and DiagnosticReport conclusion text have selected fields extracted. Check the original for complete dosing, schedules and context. An order alone does not establish that someone takes a drug.
* Recognized cancelled, refuted, negated, erroneous and unperformed records are skipped. Historical medicines, resolved conditions and selected uncertain entries become notes. Unsupported modifier rules are rejected or skipped. Review the original status and date field before saving.
* This subset does not implement full FHIR validation, terminology conversion, portal sync, attachments, patient matching, NDJSON or version-history reconciliation.

## C-CDA XML

Choose a `.xml`, `.ccda` or `.cda` ClinicalDocument. The reader supports selected numeric [result observations](https://hl7.org/cda/us/ccda/StructureDefinition-ResultObservation.html) and vital signs in structured entries with recognized sections or templates. It reads the patient name, provider, measurement time, value, unit, reported interpretation and simple limits when present. It skips negated, nonnumeric and alternate-subject observations. It does not interpret narrative tables or infer dates from the document creation time.

## Duplicate handling and limits

Review one person at a time. Confirm the owner of unnamed, shared or mismatched patient labels. If entries need a date, set one for the selected undated entries or exclude them. Medication, condition and allergy drafts are saved as history notes unless you explicitly mark them active. Check each status before doing so. Imported records use a generic source-format label. Only a retained document stores the original filename. Earlier imports may contain filenames in their saved notes.

The table shows up to 250 rows per page. Selection applies across every page. A search narrows the visible records and leaves the existing selection in place. **Only matches** selects new matching records across all pages and clears earlier selections outside the filter. Review the selected count before saving.

The review excludes matching rows within the current group and against this person’s library, including Recently deleted. Measurement matching uses title, source, timestamp, value, unit, comparison sign and reference limits. For clinical and spreadsheet imports, different notes or observation IDs can distinguish otherwise identical results. An incoming spreadsheet row with no notes still matches a saved reading with richer notes. Other records also compare the note text. Review date corrections trigger a fresh check. Different or revised clinical results can still appear as new entries. Separate files by person when names are missing, shared or inconsistent.

Apple Health and watch exports can overlap. If a later export changes a daily total, mean, maximum or retained sample count for the same source, measurement and unit, the review marks the affected day as **Overlap**. This also covers conflicting watch summaries in one file and Apple Health glucose exports that switch between individual readings and a daily mean. A changed workout measurement from the same source and sport with the same start time is also flagged, even if its unit changed.

These rows start unchecked and bulk inclusion skips them. Use **Review overlaps** and open the row details to compare. Including an overlap requires confirmation. Earlier records remain unchanged. Keeping both can show two results for the same day or session. Two summaries with identical saved values and details can match even if the underlying samples differ.

CSV and JSON inputs are limited to 32 MiB. XML is limited to 4 GiB and a 128 KiB prolog. XML and JSON nesting are capped at 64 levels. A review permits up to 150,000 drafts and 96 MiB of draft text, with smaller limits on individual fields, excessively complex files and retained sleep or glucose samples. Exceeding a hard limit cancels the read without returning a partial batch. Split large exports by date, type or person when needed.

Numeric readings and reference limits support zero and finite magnitudes from `1e-100` through `1e100`. Unrepresentable decimal values are skipped with a warning. Check the original for skipped results or limits.

The [classic ZIP](https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT) reader accepts a single unencrypted archive under 4 GiB with stored or DEFLATE entries, at most 65,534 entries and 16 MiB each of local and central headers. Each selected member must fit within 250 times its compressed size plus 1 MiB. ZIP64, split archives, unsafe paths, symbolic links, conflicting names, unsupported metadata and inconsistent headers are rejected. For an unsupported archive from a trusted source, choose an individual file within its limits.

Individual FIT and TCX files are limited to 64 MiB. A watch ZIP permits up to 10,000 selected members, at most 64 MiB each (32 MiB for Fitbit) and 512 MiB uncompressed in total. Members are read one at a time. A failed size or integrity check on any selected member stops the entire import. Watch JSON arrays are processed one row at a time with limits of 1 million rows per member, 4 MiB per row and 48 levels of nesting within each row. [Fitbit Takeout limits](Fitbit.md) also cap the total number of samples, days and sleep sessions.

Optional original attachments are limited to 512 MiB. Mendgrove excludes mixed-patient originals, spreadsheet originals with skipped rows, Garmin account ZIPs and Google Takeout ZIPs from structured review. It can link an eligible matching document already saved for this person. Keeping a local copy of the export separately remains useful for future imports.

The synthetic tests in `Tests/MendgroveCoreTests/Structured*Tests.swift` exercise the readers without any personal records. Run `./Scripts/swift.sh test --filter Structured` from the package folder.
