# Contributing to Mendgrove

Start with the [sample family](README.md#try-the-sample). A useful report describes the profile type, the steps, the expected result, and the Mendgrove and macOS versions. Use fictional examples only. Issues and pull requests are public.

**Keep private records outside the checkout.** Never attach a library, backup, patient export, real scan, log, or personal screenshot. If a file format is hard to reproduce, describe the fields and make a tiny example in a test. Keep any real identifiers, dates, and values out of the example.

## Working on a change

- Keep data rules and format readers in [MendgroveCore](Sources/MendgroveCore). Keep Mac presentation and interaction in [Mendgrove](Sources/Mendgrove).
- Add a regression test with invented inputs. For asynchronous work, check cancellation and switching people. For imports, cover repeated files, units, and missing dates.
- Review the [workflow states](Docs/Workflows.md) and [design notes](Docs/Design.md). Check layout changes in light and dark mode, including the narrow window.

```sh
./Scripts/swift.sh test -Xswiftc -warnings-as-errors
./Scripts/review.sh home assistant watch --narrow
```

Build requirements are in the [README](README.md#try-the-sample). See [verification](Docs/Testing.md) for optional on-device and performance checks.

## Before opening a pull request

Read the full diff and inspect images at full size. Update the [source manifest](Docs/PublicRelease.md) for the files you reviewed. Stage files by name, including the updated manifest. Run `./Scripts/source.py --check-index`. Describe the change and what you tested. Contributions to Mendgrove use the [MIT License](LICENSE). Retain third-party notices.
