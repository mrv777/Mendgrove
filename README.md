![Mendgrove](Design/Brand/Mendgrove.svg)

# Mendgrove for Mac

**Your family’s health records, one timeline per person.** Compare two lab reports, jump to the page a result came from, and print questions for your next visit.

**Apple silicon** · **macOS 15+** · **SwiftUI** · **No account or sync** · **[MIT](LICENSE)**

[Try the sample](#try-the-sample) · [Five-minute tour](Docs/FirstLook.md) · [Import guide](Docs/Imports.md) · [What’s new](CHANGELOG.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Screenshots/Dark.png">
  <img alt="A fictional profile with a sourced health summary, resting heart rate, weight, sleep, and upcoming appointments" src="Docs/Screenshots/Overview.png" width="100%">
</picture>

## Try the sample

This is a source release. Use full **Xcode 26.4+** and **CMake** on an Apple silicon Mac. Run this command in the project directory.

```sh
./Scripts/swift.sh run Mendgrove --sample
```

Press **⌘J** and ask **“What changed between my last two lab reports?”** Select a result to check the dates, units, and reference ranges. Switch profiles in the sidebar to try a different history. The sample family and all screenshots are fictional. Sample changes are temporary.

![An answer comparing two sample lab reports, with links back to the results](Docs/Screenshots/LabAnswer.png)

## Explore the library

| Task | What you can do |
| --- | --- |
| **Find an original** | Drop in [scans, photos, and PDFs](Docs/Scans.md). Search recognized text with **⌘K** or browse a [compatible CT study](Docs/Imaging.md). |
| **Follow a trend** | Compare [lab results](Docs/LabResults.md), pin charts, and explore sleep or activity from [Garmin](Docs/Garmin.md), [Fitbit](Docs/Fitbit.md), [Apple Health](Docs/Imports.md), and [other exports](Docs/WatchCSV.md). |
| **Prepare for care** | Track medication check-ins and family appointments. Review [changes since a visit](Docs/VisitChanges.md) and choose what goes into a [printable handout](Docs/Brief.md). |

<details>
<summary>See watch trends and visit prep</summary>

<img alt="Sample activity, sleep stages, and resting pulse" src="Docs/Screenshots/Watch.png" width="100%">
<img alt="Choosing sample records and questions for a visit" src="Docs/Screenshots/Visit.png" width="100%">

</details>

## Build the app

```sh
./Scripts/package.sh
open dist/Mendgrove.app
```

For a separate app that only opens fictional records, run `./Scripts/package.sh --preview` and open **dist/Preview/Mendgrove Preview.app**. It forgets edits when you quit.

The first build downloads and verifies [libjpeg-turbo](Design/JPEG/LICENSE.md). Review the [build scripts](Scripts) before running them. The wrapper disables the SwiftPM sandbox. The app is signed for local use.

**Your records** stay in a local library. Anyone with your Mac login can read all profiles. Choose **File → Export Library** and set a password to [protect your backup](Docs/Vault.md). Restoring creates a separate local copy without a password.

**[AI is optional](Docs/Assistant.md).** Search and calculations work without it. Supported Macs can use Apple Intelligence for summaries. Ollama and LM Studio receive only reviewed requests, but may log or forward them. Check results against the originals. Mendgrove cannot diagnose or recommend treatment.

[Design](Docs/Design.md) · [Testing](Docs/Testing.md) · [Contributing](CONTRIBUTING.md) · [License](LICENSE) · [Third-party notices](Design/JPEG/Attribution.txt)

**Never post health records or personal screenshots in public issues.**
