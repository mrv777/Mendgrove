# Reviewing a source release

Start with an app-only checkout. Keep personal records, user libraries, support files, local tools, and build artifacts outside the release. Git history is public too. A clean working tree cannot remove material already committed.

## Review the files

1. Read the changes, including tests, file names, links, and commit identity. Check for identifying paths, real dates or names, credentials, and copied record text. Review every image and its metadata. Use `./Scripts/review.sh` for screenshots so the storage and update screens use an isolated library directory and settings. Use only invented examples from [Samples](../Sources/MendgroveCore/Samples.swift) and the [review fixtures](../Sources/Mendgrove/ReviewExamples.swift).
2. Verify new files individually. For an approved new file, append its SHA-256 and project-relative path to `Scripts/source-files.sha256`. Remove entries for files that no longer exist. The manifest omits itself.
3. Refresh the listed hashes and inspect the diff. The manifest makes changes visible. It cannot tell whether a file is appropriate to publish.

```sh
# Example for a new guide after review
shasum -a 256 Docs/NewGuide.md >> Scripts/source-files.sha256
./Scripts/source.py --refresh
git diff -- Scripts/source-files.sha256
```

## Verify the exact tree

Stage reviewed files by name. Check the index before committing. After committing, verify the published tree and produce a reproducible source ZIP.

```sh
git diff --cached --stat
./Scripts/source.py --check-index
# After the reviewed commit
./Scripts/source.py --check-head
./Scripts/source.py
```

Both Git checks compare the actual Git objects, file modes, and complete path set to the local reviewed bytes. The packager rejects unexpected paths in the project directories, links, unsupported screenshot metadata, and checksum changes. It verifies each ZIP entry and writes `dist/Mendgrove-source.zip.sha256`. The ZIP contains no Git history or file system attributes. Run the [test suite](Testing.md) and [build the app](../README.md#build-the-app) from a clean extraction.

Keep the [MIT License](../LICENSE) and all [imaging notices](../Design/JPEG) with the app. The script signs local builds ad hoc. Before offering a prebuilt download, review Apple’s [Developer ID](https://developer.apple.com/developer-id/) and [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) guidance, then test the distributed copy on each supported macOS version.

## Checking for updates

**Mendgrove → Check for Updates → Choose App** reads the version of another local app without launching it. You can also enter a trusted public repository and click **Check**. This requests [GitHub’s latest release](https://docs.github.com/en/rest/releases/releases#get-the-latest-release) without sending records. Commits, drafts, and prereleases do not count as stable releases. The repository field starts empty.

Updates are manual. Back up the library before replacing the app. Opening the same working library from two different builds can make it hard to tell which version saved the latest changes.
