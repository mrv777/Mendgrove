# Import a watch or scale spreadsheet

Choose one English-language report at a time. Use **Import** to select the UTF-8 CSV or TSV and choose **Review entries**. You can also paste the table with its column headings. Mendgrove reads the file locally. It does not ask for your watch account password.

1. Check the family member. Many watch files contain no name.
2. Check the dates, units, source and skipped values in the review. Compare a few rows with the original export.
3. Review overlaps before saving. If the same workout appears in a FIT, TCX and CSV export, choose one copy. Different file formats or sources may describe the same session differently.

If two readings disagree for the same day and source, Watch data flags the conflict and excludes that day from the affected average. The individual records remain available in Measurements.

Keep the original export. If a column needs a clearer heading, work on a copy and confirm the unit in your source app first. If the spreadsheet has both a measurement name and a value column, Mendgrove uses the [general spreadsheet reader](Imports.md).

## Garmin Connect

On the [Garmin Connect website](https://support.garmin.com/en-US/?faq=W1TvTPW8JZ6LfJSfK512Q8), choose **Activities → All Activities → Export CSV** for a workout summary. Expand the list to include the activities you want before exporting. For scale or cuff readings, choose **Health Stats → Weight** or **Blood Pressure**, select the dates and export the report.

### Workouts

Mendgrove looks for the activity type, date, time and other characteristic [Garmin activity columns](https://forums.garmin.com/apps-software/mobile-apps-web/f/garmin-connect-web/390753/downloading-activities-to-csv-header-data-change/1857003). Their order can vary. This example uses fictional data and explicit units.

~~~csv
Activity Type,Date,Time,Distance (km),Calories,Avg HR,Max HR,Total Ascent (m),Avg Power
Cycling,2025-05-06 08:30:00,01:02:30,19.2,450,130,164,120,170
~~~

- **Time** supplies workout duration in minutes. Use hours, minutes and seconds, such as `01:02:30`. Two-part times are ambiguous. Moving time, elapsed time, laps and pace are omitted.
- The review can include average and peak heart rate in bpm, average power in watts and energy in kcal. An average is kept as the reported summary. The importer creates no additional samples from it.
- Some exports [omit distance units](https://forums.garmin.com/apps-software/mobile-apps-web/f/garmin-connect-web/435086/swim-csv-export-lacks-pool-distance-units). Distance needs `km`, `mi`, `m` or `yd`. Ascent needs `m` or `ft`. Put the unit in the heading or beside the value. The review uses kilometres and metres. Unitless distances and climbs are skipped. Use separate files or per-row labels if sports use different units.

### Weight and blood pressure

Some [Garmin weight reports](https://github.com/delize/garmin-convert-weight/) put a date on its own line above several readings. Keep the heading, including quotes around a date with a comma. A date heading can also carry averages. Mendgrove uses only the date from that line. An unreadable heading clears the previous date.

~~~csv
Time,Weight,Change,BMI,Body Fat,Skeletal Muscle Mass,Bone Mass,Body Water
"Dec 12, 2025",,,,,,,
06:14,72 kg,--,23.1,19%,31 kg,3 kg,55%
~~~

- **Weight** and reported muscle and bone masses need kg or lb. The review uses kg. BMI uses kg/m². Label body fat and body water with %. Change from the last weigh-in is ignored.
- **Blood pressure** uses a complete pair with explicit mmHg. Use separate `Systolic (mmHg)` and `Diastolic (mmHg)` columns, or a `Blood Pressure (mmHg)` column with a slash-separated pair and a pulse or heart rate column. Include a date, or use a **Time** column with date headings as above. An incomplete or unitless pair is skipped, including its associated pulse. The source is labeled **Blood pressure** because several devices use this layout.

## Other supported tables

| Report | Recognized measurements | Details to check |
| --- | --- | --- |
| [Legacy Fitbit Activities or Body](https://forums.garmin.com/apps-software/mobile-apps-web/f/garmin-connect-web/415292/what-is-the-format-for-importing-fitbit-csv-files) | Steps, floors, activity minutes, total and active energy, labeled distance, labeled weight, BMI and fat | Keep one report per file. A single Activities or Body line above its header is okay. Split combined files. Bare weight and distance values do not identify the unit. |
| [Legacy Oura daily trends](https://github.com/marktron/oura-sync) | Activity, sleep and readiness scores, steps, sleep and stages, resting heart rate summaries, overnight HRV and respiratory rate | Requires Date, Readiness Score, Sleep Score and at least one of Activity Score, Total Sleep Duration or Average Resting Heart Rate. Unlabeled sleep durations use [Oura’s seconds convention](https://support.ouraring.com/hc/en-us/articles/360025441594-Export-Share-Your-Oura-Data). Current account exports may have different layouts. |
| [WHOOP physiological cycles](https://support.whoop.com/s/article/How-to-Export-Your-Data?language=en_US) | Recovery, resting heart rate, HRV, blood oxygen, sleep performance, sleep and stages, respiratory rate | Select the physiological cycles CSV. Keep the unit labels. The recorded day comes from the cycle start, which can precede the day you woke up. Workouts and journal CSVs use other layouts. |

Sleep totals are shown in hours, stages in minutes and HRV in milliseconds. A changed daily total from the same source is marked for review so it cannot be silently added to the earlier day.

## When a row is missing

- Prefer `YYYY-MM-DD` or an ISO timestamp. A date such as `03/04/2025` could mean two different days and is skipped. A timed reading with no offset uses the Mac’s local time. Daily summaries retain the date shown in the file.
- Use a decimal point. Thousands separators are accepted only in whole step, floor and calorie counts. A comma inside a comma-separated field needs quotation marks.
- Unsupported columns, placeholders, invalid dates and conflicting units can leave gaps. The review includes warnings. A missing value is never filled in as zero.
- The [structured import limits](Imports.md) apply, including 32 MiB for CSV or TSV and 150,000 review entries. A single workout can produce several entries.
