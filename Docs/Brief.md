# Share one person's selected records

`Brief` makes a snapshot from a person and the records selected for a specific purpose. It skips deleted records, entries assigned to other people and repeated IDs. It never opens a vault or fetches related records. All three exports are ordinary, unencrypted files. Review the contents and destination before sharing. For a restorable copy of the library and original attachments, use a [Mendgrove backup](Vault.md).

## Create a brief

```swift
var visit = Brief(person: person, records: selection, questions: questions)
visit.includeBirth = false
visit.includeContact = false
visit.includeNotes = true
visit.sample = usingSampleLibrary
let visitPDF = try visit.pdf()
let measurements = visit.csv()
let selectedRecords = try visit.json()

var emergency = Brief(person: person, records: selection, emergency: true)
emergency.sample = usingSampleLibrary
let emergencyPDF = try emergency.pdf()
```

The optional `date` argument defaults to the time the snapshot is created. The methods return `Data` and perform no file writes. Render a large selection off the main actor. The PDF and JSON methods can throw, including when their task has been cancelled.

| Setting | Default | What it controls |
| --- | --- | --- |
| `includeBirth` | On | Date of birth in PDF and JSON, including running headers |
| `includeContact` | On | Profile emergency contact and primary clinician, including phone numbers |
| `includeNotes` | Off | Selected non-document record notes in the visit PDF and JSON, measurement notes in CSV, and record tags in visit JSON |
| `sample` | Off | A fictional sample marker on every PDF page and a flag in JSON. CSV keeps the same ten columns. |

The person's name appears in every populated format. PDF and JSON also include blood type if supplied. Profile notes, photos, internal IDs, file metadata, attachments, OCR pages, document notes and insurance detail fields are excluded. A source page number appears only if the source document is also selected. Default titles derived from a document filename are replaced with a category or generic label.

When a note mentions a selected source file by name, the brief substitutes `[file omitted]` for the name and keeps the surrounding text. Older imports sometimes added the original filename to a measurement note or a record detail. The exporter removes recognizable filename lines while keeping a history label or a date correction. Current imports use a generic format label such as “Imported from CSV.” Review older records if the final line of a note ends in a file extension, since the exporter may mistake it for the original filename.

These controls apply to specific fields. A selected provider entry, a typed question, a source or another free-text field may still contain names, numbers or other personal information. The exporter cannot reliably identify sensitive information someone has typed or pasted into those fields.

## Printable summaries

The visit brief places questions near the top and separates allergies and active medications from ended entries. It shows recorded values, qualifiers, units, reference limits, dates and sources without generating interpretations. Emergency mode accepts only active allergies, medications, conditions and devices. It omits questions, record notes, tags and dose history regardless of the switches. An empty allergy or medication section says that no entries were selected.

The PDF uses US Letter pages, local dates and times, and a running patient header. Measurements repeat their column headings on continuation pages. Long values can move to a full-width line. [Core Text](https://developer.apple.com/documentation/coretext/cttypesetter) lays out wrapped lines with font fallback. The renderer keeps ordinary rows together and lets long rows continue across pages. When only a few lines spill onto a second sheet, it tries closer spacing between rows and headings while preserving type sizes and margins. Guardrails include 1 MiB per typeset field, 30,000 wrapped lines per field and 2,000 pages. If layout cannot complete it throws an error so the selection can be reduced.

## Data portability

CSV includes finite measured values from the selection in input order. With no measurements it contains only the header.

```csv
date,title,value,unit,low,high,qualifier,source,notes,patient
```

The UTF-8 file uses CRLF records, UTC ISO 8601 timestamps and locale-independent numbers. Text fields are quoted and internal quotes are doubled. To reduce [spreadsheet formula injection](https://owasp.org/www-community/attacks/CSV_Injection), text beginning with a formula marker receives a tab inside the quoted cell. This includes full-width markers and leading whitespace. Numeric cells retain negative signs. Mendgrove's CSV importer trims the guard. Spreadsheet handling varies, so import untrusted text columns as text and review the file before redistributing it.

JSON uses the format label `Mendgrove personal records` and version `1`. It includes generation time, sample and emergency flags, one profile, optional questions and a list of selected records. Fields can include original and updated dates, details, structured readings, sources, completion dates, recurrence, medication times and, for visits, recorded dose history. Timestamps use UTC ISO 8601. This schema is intended for readable data exchange. Restore and full-fidelity library transfers use the separate `.mendgrove` format.

## Checks

Run `./Scripts/swift.sh test --filter BriefTests`. The synthetic fixtures cover record isolation, opt-in fields, the emergency filter, CSV reimport and formula-like text, JSON structure, every record kind, PDF margins, page counts, long questions, multilingual notes and unusually precise numbers.
