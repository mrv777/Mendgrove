# Import Garmin records

Select the family member first, then choose **Import health records** and **Review entries**. Read the source, dates and warnings before saving. A watch file can lack the owner’s name. Only combine files that belong to one person.

## Choose the export

| What you want | Choose | What to expect |
| --- | --- | --- |
| Daily records and sleep across many months | One [Garmin account export](https://support.garmin.com/en-US/?faq=q22kMdCbU23NUT2Wmspz16) ZIP | Daily and sleep summaries when the archive contains supported JSON. No need to expand the ZIP first. |
| A workout | An original FIT or TCX from [Garmin Connect](https://support.garmin.com/en-US/?faq=W1TvTPW8JZ6LfJSfK512Q8) | Available session details such as duration, distance, energy and heart rate. |
| A collection of workouts | A ZIP of FIT or TCX files, or the loose files selected together | Review the sessions, then select the measurements you want. |
| Wellness data from a particular day | The daily wellness FIT ZIP from Garmin Connect | Daily metrics calculated from available samples. For daily step totals and sleep, prefer the account export. |
| An Activities or Weight spreadsheet | One [supported CSV report](WatchCSV.md) | Review its dates and units. |

Garmin stores original workouts in ZIPs under `DI_CONNECT/DI-Connect-Fitness-Uploaded-Files` in some account exports. To import those, expand the outer archive locally and choose an inner workout ZIP. Mendgrove leaves nested archives closed. When the account ZIP contains recognized daily or sleep summaries, Mendgrove reads those first and leaves all raw FIT and TCX files for a separate import.

**Keep the account ZIP private.** Garmin’s [account export guide](https://support.garmin.com/en-US/?faq=q22kMdCbU23NUT2Wmspz16) explains that it can contain order history, profile details and information from other apps. Structured review saves selected readings and excludes that entire archive. **Entire ZIP only** in file selection is a separate choice that keeps every file. When a smaller workout file is eligible for attachment, consider whether you want its full contents, including any route or device identifiers. The extracted readings omit route coordinates.

## Daily and overnight readings

The reader recognizes arrays in `DI_CONNECT/DI-Connect-Aggregator/UDSFile_*.json` and `DI_CONNECT/DI-Connect-Wellness/*sleepData*.json`. You can also choose a single supported JSON array. Keep the original folder and file names in ZIPs. Account export layouts vary by device and software version.

* Daily rows use the exported calendar date. Available readings can include steps, distance, total and active energy, resting and extreme heart rates, oxygen saturation, respiration and ascent. Stress uses an explicit full-day average. A pair of daytime and overnight averages alone cannot establish that value.
* Sleep uses Garmin’s reported duration when available. Otherwise, a complete set of deep, light and REM durations can supply the total. Awake and unmeasured time stay out of that sum. A missing stage can leave a gap. Unconfirmed or off-wrist records are skipped.
* A night may include sleep score, mean sleep stress, mean respiration, mean heart rate, and mean and minimum oxygen saturation. These stay separate from full-day readings. Stage minutes already contribute to the sleep total. Apple Health splits sleep at recorded midnight, so its daily total can differ from Garmin’s.

## FIT and TCX details

The FIT reader follows Garmin’s [wire format](https://developer.garmin.com/fit/protocol/), [public field profile](https://github.com/garmin/fit-python-sdk/blob/main/garmin_fit_sdk/profile.py) and [activity session definitions](https://developer.garmin.com/fit/file-types/activity). A session’s timer and elapsed time have different meanings. If only elapsed time is available, its label makes clear that it can include pauses. Readings such as power and ascent appear only where supported. A track without a session can yield limited summary values. TCX can supply lap totals or a sampled heart rate when a lap average is unavailable.

For FIT wellness data the reader groups measurements by device label and recorded day. It uses the supplied local offset where available. A warning identifies fallback to this Mac’s time zone. A daily mean gives each distinct sample equal weight. Repeated identical timestamped samples count once. Conflicts at the same timestamp omit the affected series for that day.

Walking and running step counters show the largest value recorded for each activity. A device can reset its counter or omit part of a day. Avoid adding these counters to a daily total. FIT sleep stages alone cannot establish a reliable nightly duration here.

On a shared scale or pressure monitor, explicit FIT profile slots appear as numbered groups for this review only. The numbering can change between files. A slot number cannot identify a family member. Check the readings before confirming the person. A file containing multiple profiles is ineligible for attachment. If a device omitted profile information altogether, separate each person’s files before importing.

## Review and limits

After saving, open **Watch data** to compare sources. Select one source when a watch also sent its data to Apple Health. Different names or formats can describe the same activity. **Review overlaps** lets you examine changed summaries before including them. Saving a revised reading leaves earlier entries in place.

Each FIT or TCX file can be up to 64 MiB. You can select up to 300 loose files and 512 MiB at a time. A supported ZIP can supply up to 10,000 selected members and 512 MiB of selected uncompressed data. For larger or unsupported archives, choose smaller exports or eligible files individually. See [import limits and duplicate handling](Imports.md) for details.
