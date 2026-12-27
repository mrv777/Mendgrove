# Verification

Use the fictional family or an empty library for development. Keep real health documents, exports and screenshots outside the project. The scripts assume an Apple silicon Mac. Hardware integration checks run best in a normal GUI session.

## Run the tests

```sh
./Scripts/swift.sh test -Xswiftc -warnings-as-errors
./Scripts/swift.sh test -c release --arch arm64 -Xswiftc -warnings-as-errors
./Scripts/model-tests.py --all --apple-model --hardware
./Scripts/model-tests.py --all --release --apple-model --hardware
```

The first two commands build the corresponding test bundles. Some integration tests are skipped without hardware access and explicit options. The latter two commands check Apple’s on-device model using fictional notes, Vision, pixel buffers and a private temporary pasteboard. They start disposable model service fixtures on loopback ports 11434 and 1234. If a server is already using a port, the helper exits before testing. The fixtures check request formats, citations, model selection and redirect handling. They do not measure the quality of any external model.

Run a larger release workload by setting the following environment values for a single command. This creates temporary synthetic libraries, documents, measurements and imaging archives.

```sh
MENDGROVE_TEST_LARGE=1 MENDGROVE_BENCHMARK_LIBRARY=1 \
MENDGROVE_BENCHMARK_STORAGE=1 MENDGROVE_BENCHMARK_STUDY=1 MENDGROVE_BENCH_PASSAGES=1 \
./Scripts/model-tests.py --all --release --apple-model --hardware
```

For native interface checks, run these from the project root after the debug tests. The window check opens only the built-in example, exercises native menu actions and closes itself. The review script renders fictional screens in a new temporary directory under `.build`. Each run has its own library directory and settings. The image writer keeps only the rendered pixels, geometry and color information.

```sh
.build/debug/Mendgrove --sample --window-check
./Scripts/review.sh home timeline labs compare watch family prep
./Scripts/review.sh pair profiles shared newmember --narrow
./Scripts/review.sh extended profiles family shared --preview --dark
./Scripts/review.sh archive documents markdown study --narrow
./Scripts/review.sh transferlinked storage updates --narrow
./Scripts/review.sh home watch archive study --dark
./Scripts/review.sh home --summary-unavailable --narrow
./Scripts/review.sh home --summary-ai --sources
./Scripts/review.sh home child archive sameday --summary-ai
./Scripts/review.sh assistant asklabs askmetric definition glossary options missing sameday --narrow
./Scripts/review.sh asksteps chart --peek-right
./Scripts/review.sh chart --peek-left --dark
xcrun swift Scripts/CheckSymbols.swift
```

The geometric CT fixture and the review commands are excluded from release builds. The review runner uses saved facts by default. With `--summary-ai` it requests the actual on-device model on the sample profiles. Use `--sources` to inspect the supporting rows and `--summary-unavailable` for a simulated unavailable model. The native window check sends hover phases directly to the rendered chart handler. It verifies the first and last readings, the position of the value card, and clearing outside the plot and on exit. Manually check physical pointer tracking as well. The static previews can force a pointer position or simulate an unavailable model.

### Standalone preview

Run `./Scripts/package.sh --preview` to build **dist/Preview/Mendgrove Preview.app**. It has its own bundle identifier and settings, opens an in-memory sample and does not register for library files. Try adding a fictional person, opening another person’s appointment and switching profiles while browsing Lab results. Quit and reopen to reset the sample edits. Use the regular build to test importing and restoring files.

### Assistant checks

Use the sample household. For records with private information, keep optional model testing separate. To repeat just the local logic tests, run the following command.

```sh
./Scripts/swift.sh test --filter 'Overview|Ask|Answer|DayReadings|Passage|HealthTerm'
```

- Open Overview for two people and inspect the source links, including a lab report and a pair of readings. Switch people while a summary is pending. Change a record and check the summary again. Turn off automatic summaries, request a single refresh and verify the preference is unchanged.
- For a short fictional note, try “A follow-up visit was requested. No appointment was booked.” Check that the qualification stays with the selected sentence. Dates, numbers and medical instructions should stay out of automatic note excerpts.
- Ask for two lab reports, the most recent reading and an earlier value. Inspect the result, reported limits, scope, dates and linked source pages. Try a different panel, unit or method.
- Check a selected document page, change profiles, switch back and start a new question. Change a sample record while a result is open. Confirm that previous answers are invalidated.
- Use the same query with a note reporting a fact and a later note asking about that fact. Check that questions, missing information and unsupported claims cannot be taken as proof. A valid quote can still be incomplete. Read the original.
- Check the model settings on a compatible Mac, with generation off and with the sample missing-model state. The missing-state preview uses a fixture. The model was already present on the verification Mac. A fresh asset download was not exercised.

## Representative local results

Mendgrove 1.2.2 passed 539 debug tests and 536 release tests with hardware and local server fixtures enabled. The release suite ran from a clean extraction of the source archive. The native window check covered profile switching, opening another person’s appointment, creating a family appointment from the File menu and inspecting both ends of a chart.

Mendgrove 1.2.1 passed 531 debug tests and 528 release tests with hardware and local server fixtures enabled. Three debug tests cover the synthetic CT viewer and isolation of the screenshot tool. The release tests ran from a fresh extraction of the reviewed source package on Apple silicon with macOS 26 and Xcode 26.6. These are two local runs with synthetic data, before and after the final review of record transfers and search. The second run overlapped another build. Timing varies with the processor, filesystem cache, and other work on the Mac.

| Synthetic operation | First run | Final run |
| --- | ---: | ---: |
| Open three different 100,000-record libraries, median by dataset | 0.50–1.29 s | 0.84–2.06 s |
| Save one change in those libraries, median by dataset | 186–320 ms | 279–499 ms |
| Search 1,000 documents with 5,000 pages, first query | 95 ms | 105 ms |
| Repeat searches of those documents | 7–9 ms | 7–8 ms |
| Find three passages among 100,000 sensor rows and two notes, per question | 26–29 ms | 28–34 ms |
| Search a 12-page report with 122 KB of text | 21 ms | 21 ms |
| Compute an average from 100,000 readings | 177 ms | 172 ms |
| Parse and summarize one million wellness readings | 0.81–0.83 s | 0.73–0.75 s |
| Index a 20,000-file synthetic study archive | 82 ms | 107 ms |
| Export and verify a protected copy of a synthetic 286 MB library | 1.43 s | 3.13 s |

The on-device Overview test with a fictional visit and reminder took 7.4 and 7.7 seconds. Both runs returned two linked highlights, including an exact sentence from the visit. With AI off, the same screen displayed saved highlights. In a separate release measurement with 100,000 fictional watch readings, selecting saved highlights took a median 0.27 ms over 25 passes once the Overview data was ready. This excludes indexing, layout and model time.

The structured question test returned a quotation about bringing a walking log. In separate runs, the freeform writing model sometimes omitted the requested source numbers. The app warns when it cannot find the numbers and lists the original inputs for review. These tests do not measure clinical accuracy.

## Before distributing

- Create and reopen a new library, add another profile, import a small fictional report, inspect a linked reading and move a grouped record. Export all profiles and then just one. Restore each as a new library and confirm the previous copy remains available.
- Exercise canceled exports, a wrong backup password, a disconnected drive, a locked PDF and an unavailable Apple model. Try keyboard navigation and VoiceOver on the intended macOS versions. Verify physical printing and Continuity Camera with the devices you intend to support.
- Check the app and the copy extracted from the ZIP with `codesign --verify --deep --strict`. The packaging script checks both. Verify the app on each target OS and test the public download process separately before a public binary release. See [public release guidance](PublicRelease.md).

This run did not use a real watch export, a physical scanner, a paired phone, a physical printer or a second Mac. It did not certify clinical accuracy, accessibility conformance or distribution through Gatekeeper.
