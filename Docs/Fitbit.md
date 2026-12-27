# Fitbit and Google Health in Mendgrove

## Import one person’s history

1. Follow [Google’s Fitbit export instructions](https://support.google.com/googlehealth/answer/14236615?hl=en). In [Google Takeout](https://takeout.google.com/settings/takeout/custom/fitbit), choose only Fitbit or Google Health when possible. Download a ZIP to your Mac. [Google can divide large exports into several downloads](https://support.google.com/accounts/answer/3024190?hl=en).
2. In **Import health records**, choose the ZIP directly. For a smaller review, select one dated JSON or CSV file with its supplied name. Mendgrove works locally without signing in to your account or connecting to your watch.
3. Check the destination and confirm the records belong to this person. Most samples have no patient name. Never combine different people’s files, even if the accounts used the same device.
4. Open **Review notes** for skipped values, dates and overlap warnings. Choose the daily measurements to keep. The Watch page shows the saved summaries.

**Keep the original separately.** Structured review never attaches or links a recognized Takeout ZIP. It may contain mail, photos, identifiers or records for other people. Mendgrove checks archive metadata and decompresses only selected Fitbit files. No archive entries are extracted to disk. For an individual supported file, **Attach entire file** can preserve the whole original, including unselected samples. Extracted summaries leave out filenames, sleep IDs and account details. A deliberate document import, including **Entire ZIP only** in folder review, keeps all the bytes of the chosen archive.

## Which files work

The reader recognizes one `Takeout/Fitbit/` or `Takeout/Google Health/` folder. A single wrapper folder before `Takeout/` is allowed. The product folder can also sit directly at the ZIP root. The folder and filename identify the physical quantity. Keep the original names. A filename’s date can differ from the dates inside.

| Dated file | Expected columns or fields | Result for each recorded day |
| --- | --- | --- |
| `steps_YYYY-MM-DD.csv` | `timestamp`, `steps` | Sum of distinct recorded minute intervals |
| `heart_rate_YYYY-MM-DD.csv` | `timestamp`, `beats per minute`, optional `confidence` | Mean heart rate in bpm |
| `UserSleeps_YYYY-MM-DD.csv` | `sleep_id`, `sleep_start`, `sleep_end`, `end_utc_offset`, `minutes_asleep`, optional `minutes_awake` | Hours asleep and complete awake minutes |
| `steps-YYYY-MM-DD.json` | `dateTime`, scalar `value` | Sum of distinct recorded minute intervals |
| `heart_rate-YYYY-MM-DD.json` | `dateTime`, `value.bpm`, `value.confidence` | Mean heart rate in bpm |
| `sleep-YYYY-MM-DD.json` | `dateOfSleep`, `minutesAsleep`, optional session and stage details | Hours asleep and complete deep, light, REM and awake minutes when supplied |

**Google Health CSV.** Mendgrove reads step and heart-rate files under `Physical Activity_GoogleData` and sleep sessions under `Health Fitness Data_GoogleData`. Recognized subfolders are Steps, Heart Rate, Heart_Rate, UserSleeps or Sleep for the matching metric. Select direct files by filename. Pasting text alone cannot identify these reports. [Takeout layout examples](https://ownyourwearable.com/tools/fitbit-to-csv/), [public step and sleep field mappings](https://github.com/armixlabs/FitbitToGarminConverter/blob/main/convert_fitbit_to_garmin.py) and [heart-rate field mappings](https://github.com/prusux/TCXactivityFromGoogleHealth/blob/main/generate_tcx.py) describe these export variants. Other layouts may differ. For legacy Activities and Body spreadsheets, see [Watch CSV](WatchCSV.md).

**Fitbit JSON.** Look in `Global Export Data` or `Physical Activity`. Dated sleep files may also appear under `Sleep`, and heart-rate files under `Heart Rate`. The reader expects top-level arrays of objects. [Fitbit community examples](https://community.fitbit.com/t5/Product-Feedback/Able-to-select-which-data-to-export-and-date-range-after-Google-migration/idi-p/5483105) illustrate the older layout. API responses, other JSON structures, separate stage tables, GPS tracks, profiles and exercise files are outside this reader.

## How summaries work

**Recorded days.** Google CSV steps and heart rate use the supplied UTC calendar day. A UTC timestamp such as `2026-03-02T00:01:00Z` can fall on the previous day on your watch. Mendgrove does not read an account profile or guess a time zone from the Mac. Google sleep uses the end timestamp and the recorded wake offset, including half-hour or quarter-hour offsets. Sleep sessions with missing offsets are skipped.

Older Fitbit JSON times use month/day/year and a 24-hour clock. The reader accepts `MM/DD/YY HH:mm:ss` and four-digit years in the 2000s. Mendgrove preserves each sample’s written day without inventing an offset. [A legacy export walkthrough](https://simonaubury.com/posts/202306_duckdb_fitbit/) illustrates samples crossing the filename’s day boundary.

**Heart rate.** An arithmetic mean uses distinct samples with whole bpm values from 1 through 300. Notes include the sample count, minimum and maximum. In JSON and any CSV with a confidence column, only scores 2 and 3 qualify. This filter follows [a published example of Fitbit data preprocessing](https://pmc.ncbi.nlm.nih.gov/articles/PMC9329827/) and is an import convention. A CSV without confidence scores uses all valid bpm samples and flags this in the review. Gaps and uneven intervals can affect the mean. Daily mean and resting heart rate measure different things.

**Steps.** Step files must contain whole counts at minute boundaries. The parser accepts 0 through 1,000,000 per interval as a numeric bound. An explicit zero counts. Missing minutes stay missing.

**Sleep.** The [dated sleep files](https://community.fitbit.com/t5/Product-Feedback/Able-to-select-which-data-to-export-and-date-range-after-Google-migration/idc-p/5641112) can include several days. Mendgrove uses minutes asleep, including separate naps. It skips a day if sessions overlap, lack the times needed to separate them, mix incompatible clocks or disagree about a repeated log. A single JSON session can use its reported sleep date without start and end times. Time in bed alone cannot establish sleep duration. JSON stage minutes appear only when deep, light and REM are complete for every included session and add up to its reported sleep. An awake total requires complete awake minutes.

**Overlapping exports.** In one ZIP, repeated samples with the same timestamp and value count once across files. Two accepted values that disagree at a timestamp suppress that measurement for that day and add a review warning. This includes ambiguous repeated clock times around daylight saving changes. If a ZIP contains newer Google CSV and older JSON for the same metric, Mendgrove uses only the CSV for that metric and warns you to check the date coverage. The two formats can describe different clock systems.

Separate imports cannot reconstruct a complete day from two means or safely add potentially overlapping totals. Exact duplicate summaries stay excluded. A changed value or changed summary detail for the same Fitbit measurement and recorded day is flagged and left unchecked. Keep the source export if you need the individual samples.

## Limits and tests

The [shared ZIP limits](Imports.md) apply. Use one unencrypted classic ZIP under 4 GiB, with up to 10,000 selected Fitbit files and 512 MiB of selected data before compression. Each selected file is limited to 32 MiB. ZIP64, split volumes, links, ambiguous paths, multiple product or account roots and archives mixed with Apple Health, Garmin or FIT/TCX activities are rejected. Nested ZIPs stay closed. Mendgrove verifies the expanded size and CRC-32 of every selected file, including repeated copies. Byte-identical copies of a measurement are processed once.

The parser reads one member at a time and one row at a time, with at most one million rows per file and ten million rows per ZIP. A JSON object can contain up to 4 MiB and 48 nested levels. The review permits 4,096 separate pulse or step dates. A ZIP can have up to 32,768 accepted sleep sessions across 4,096 dates. The overall review limit is 150,000 drafts. A malformed array, unsupported selected spreadsheet, failed integrity check, cancellation or exceeded hard limit stops the read without returning a partial batch. Use supported individual files if the whole ZIP exceeds a limit.

Run these synthetic tests from the package root. The second command exercises 17,280 heart-rate samples spaced five seconds apart.

```sh
./Scripts/swift.sh test --filter 'WearableFitbitTests|StructuredZIPTests'
MENDGROVE_BENCHMARK_LIBRARY=1 ./Scripts/swift.sh test -c release --filter WearableFitbitTests.testSyntheticPulseDayUsesOneSummary
```
