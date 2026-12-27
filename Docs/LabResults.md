# Lab results

Choose a person, then open **Lab results**. The newest collection appears first. Choose the date on a report card to browse older collections or a different laboratory. Longer histories can be searched by source or date, including dates like `2026-06-04`.

## Adding a result

- Use **Import** to choose a document or a [supported data export](Imports.md). A file saved as a **Lab report** without linked results appears under **Lab documents without linked results**. Open it to check the source and add linked values.
- Under **Add result**, use **Numeric result** for a number, unit and optional reference limits. Use **Text result** for a qualitative finding such as “Not detected”. Keep the printed test name, method, calculated label, reference text and source page when supplied.
- Choose a value to see its record. Use the document button for the original page or the chart button for measurements over time. In a comparison, each value has its own actions menu. You can also use the row’s contextual menu to edit a result.

## Reading a report

Each report groups the selected person’s results by collection day and source. The day comes from each result’s date in the Mac’s local time zone. A single PDF containing two collection dates can appear in two reports. Results from several files can appear together when they share a day and source. If neither the result nor its document has a source, separately linked documents remain separate. A link to a multi-date document opens its newest collection.

The page includes text lab results and numeric measurements with lab metadata, a **Lab report** document, or a **Lab report**, **FHIR** or **C-CDA** tag. Those clinical feeds can include observations beyond lab panels. Tagged watch imports, watch summaries and deleted records are excluded.

The ring counts individual results. Choose it for a breakdown. Numeric flags use only the limits stored with that result, including strict upper or lower bounds. A value exactly at a strict upper limit is above range. A qualifier such as `<` on the value leaves its status **Qualified**. Text results and numbers without limits receive no high or low flag. A reference bar appears only for unqualified numbers with two distinct limits. The colored middle of the bar represents the supplied interval.

## A quick explanation

Choose **Summary** on a single report to see how many values are high, low, in range or unclassified. The total includes text results. **Not compared** includes results the app cannot place against a numeric limit. Open a result to check its recorded reference, method and original. A flag describes a comparison with one report’s limits. Your clinician can help interpret it in context. [How to read lab results](https://medlineplus.gov/lab-tests/how-to-understand-your-lab-results/)

Choose the information button beside a recognized test or use **Help → Tests & Terms**. The offline glossary explains what the test measures. Its reading links open in your browser. You can also ask “What does eGFR mean?” in [Ask Mendgrove](Assistant.md).

A chart groups results by recorded name, unit and source. Laboratory panel, method and calculation status also separate histories. A shorter history may reflect a change in those details. An old pin without this detail resolves to the matching non-lab series when available, otherwise to the newest matching lab series. Check your pins after upgrading.

## Comparing collections

Choose **Compare**, then choose the desired date and source on each card. Choose **Summary** for a short list of changes across the two reports. The swap button switches the columns. Source dates and labels stay above the results as you scroll. Choose **End comparison** or **Done** to return to one report.

| Control | What it shows |
| --- | --- |
| Both | Tests matched between the selected reports |
| One report | Entries with no matching entry in the other report |
| Check format | Changes in units, numeric versus text format, method, or calculated label |
| Outside range | Rows with at least one number outside its own supplied limits |
| Calculated | Rows where a source labels a result as calculated |
| Text results | Rows containing a qualitative result |

Comparison counts are rows. A pair uses one row and contains two results. Search works across both columns, including printed test names, panels, values, units and methods. Choose a panel to include matches from either source. Expand or collapse panels to focus on the results you need.

The comparison aligns test titles while ignoring differences in case, spacing, width and accents. It preserves punctuation. Repeated tests stay separate. The matching process favors the same panel, result type, units, method and calculation status. A percentage stays separate from an absolute count. A match by name alone cannot establish that two tests used the same specimen or procedure. Check the printed names, methods, limits and original pages before drawing conclusions.

Mendgrove displays each source’s own value and unit. It performs no conversions or cross-lab subtraction. A short spelling list recognizes common forms of the same notation, including `K/mcL` and `x10E3/uL`, `mil/mcL` and `x10E6/uL`, `fl` and `fL`, and variants of the micro symbol. Ambiguous labels such as `Units/L` versus `IU/L` and normalized rates missing the area unit remain flagged. Examples of unit notation appear in the [HL7 common UCUM units](https://terminology.hl7.org/en/ValueSet-ucum-common.html) and [Labcorp blood count listing](https://www.labcorp.com/tests/028142/complete-blood-count-cbc-without-differential).

## Saving or printing selected results

1. Apply the search, panel and result filters. Collapse any panels you want to omit.
2. Choose **PDF**. Review each checked value. You can clear a panel, clear everything, or choose individual values from either report. A filter such as **Outside range** offers both values of a matched row for context.
3. Choose whether to include the profile name and lab names. The profile name starts off and lab names start on.
4. Choose **Preview PDF**, check every page, then **Print** or **Save PDF**. The saved file is unencrypted. Store it somewhere private.

Selecting only one side produces a single-report PDF. Selecting values from both reports produces side-by-side columns. A dash means that no value from that column was included. On same-day comparisons with hidden lab names, A and B identify the left and right columns.

The PDF repeats collection dates and selected source headings. It keeps supplied qualifiers, units, limits, text findings, methods, calculated labels and source page references. **Original 1, p. 4** refers to page 4 of a linked document. The original numbers are local to this PDF. No original files, raw OCR, record notes or file links are attached. The name switches control headings only. Check selected text for identifying information before sharing. Fictional sample exports carry a sample label.

The preview supports up to 5,000 results, 128 KiB per field, 4 MiB of selected result text and 500 US Letter pages. If more than 5,000 values are offered, the selection starts empty. A long finding continues onto additional pages. If a heading is too long to repeat, shorten it or omit the optional name.

## Verification

From the package directory, run `./Scripts/swift.sh test -c release --filter 'LabReportTests|LabExportDraftTests'`. The fixtures are fictional and cover repeated names, same-day sources, 39- and 88-result reports, flags, qualifiers, text findings, unit spellings, source links, profile isolation, selection privacy, pagination and cancellation.
