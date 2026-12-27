# Mendgrove library format

**The local library has no password. Anyone who can read that file can open its records.**
The local file includes the key used to check and decode its contents. Different family profiles
share this file and the same access. Keep it in a Mac account you trust.

To carry a copy off the Mac, choose a password when exporting. Keep that password separately.
A protected export gets an independent random key. The local copy remains unprotected, and
there is no account recovery service for a forgotten backup password. Restoring a protected
export makes a new unprotected local copy. The original export keeps its password.

## Copying and restoring

Use the app's backup function for an active library. A write may briefly create a SQLite
rollback journal next to the library. A finished export is a single `.mendgrove` file. Keep the
working library on a local disk and transfer completed exports between machines.

The storage layer writes a private staging file in the destination directory, verifies the
snapshot, closes it and publishes it with a no-replace rename. The destination folder needs
enough space for a full copy and must support exclusive rename. An existing file is preserved.
New files request owner-only access on filesystems supporting POSIX permissions.

The app opens the proposed restore source read-only, validates the library and its attachment
IDs, and verifies the database and all chunks. A successful restore creates a sibling library.
Keep a known-good copy until you have checked the restored records and opened a few originals.

## Giving someone their own copy

In **Library & backups**, choose **Export library**. **Entire library** is the default and
includes all profiles, archived members, original files and Recently deleted.

For a handoff, choose **Selected profiles**. Check the names or use **Current profile only**.
Recently deleted starts off for this option. Turn it on only if the recipient should also
get the selected people’s deleted records and originals. Review the names, counts, password
choice and deleted-item setting before choosing a destination. The recipient can use
**Restore library** to open their own copy. Restoring creates a separate local library.
Changes to either copy stay there. The handoff leaves the source library intact.

**Check the contents before sharing.** Filtering follows the profile that owns each record.
It cannot redact names inside a profile’s contacts, family history, notes, OCR, photos,
scans or attached exports. The selected originals are exact copies. If a document itself
contains information about multiple people, keep that in mind before handing over the file.
Visit prep can share individual records without sending the entire profile.

The handoff keeps measurements even when their source file is excluded. Links to an omitted
source or recurring item are cleared in the copy. Pinned series without any included readings
are dropped. If every selected profile is archived, the first one in library order is made
active in the copy so the recipient can open it. The review shows this change.

Selected copies use fresh record blocks, a new key and new physical object tokens. The writer
constructs an empty database, writes only the chosen profiles and rows, then authenticates,
hashes and reseals the selected originals in 1 MiB pieces. It checks their SHA-256 digests
and verifies the finished database before publishing. This takes more work than an ordinary
whole-library snapshot. Exporting older LND1 data this way writes LND2 in the copy only.
Normal cancellation and write failures discard the private staging file. As with any file
operation, a sudden power loss or forced process termination can interrupt cleanup.

## SQLite container version 1

The container is a SQLite database with application ID `0x4C494E44` (`LIND`), user version 1,
4,096-byte pages, DELETE journaling and full auto-vacuum. A single transaction covers a new
manifest, changed record blocks, added and removed originals, and the updated catalog.
A normal metadata edit leaves the original file boxes intact. Explicit deletion reclaims
space at commit. Filesystem snapshots and existing backups can still hold older data.

| Element | Contents |
| --- | --- |
| `envelope` | One row with ID 1, a key slot and the sealed catalog |
| `pieces` | A 16-byte random storage token, zero-based chunk number and sealed payload per row |
| Unprotected slot | Byte 0x00, 16-byte library ID and 32-byte content key in the clear |
| Protected slot | Byte 0x01, 16-byte library ID, 16-byte salt and the sealed 32-byte content key |
| Catalog | A 24-byte manifest descriptor followed by entries of 16-byte application UUID and 24-byte descriptor |
| Descriptor | A random 16-byte storage token and an unsigned 64-bit original byte count |

Catalog and authentication integers are big-endian. UUIDs use the 16 bytes in `UUID.uuid`.
The engine accepts up to 128 MiB of encoded metadata across the manifest and all record blocks.
The catalog holds up to 100,000 objects including blocks and original files. Each original
can be up to 512 MiB. The app's import limits may be narrower. Every object has 1 MiB chunks
and an exact-size final chunk. A zero-byte object
has one authenticated empty chunk. Backup and verification process the originals one chunk at
a time. Import and viewing APIs currently receive or return an entire individual file as `Data`.

## Record storage and compatibility

The app understands two manifest formats inside the same SQLite container. The current
format starts with the four bytes `LND2` followed by UTF-8 JSON containing the library schema,
people and an ordered list of record blocks. Every descriptor identifies a fresh UUID,
record count, uncompressed byte count and compressed byte count. The blocks use the same
authenticated storage as originals, with a separate object per block. Each holds an LZFSE
stream of a JSON array with up to 512 records in library order. A block usually ends earlier
when notes, OCR and thumbnails reach about 2 MiB. A single large record stays together.
The total uncompressed metadata limit is 384 MiB.

An edit replaces changed blocks together with the manifest and any changed originals.
Unchanged blocks keep their IDs. The first record ID in each block helps the writer find
the same rows after a purge. Appending records fills a short final block. A profile-only
change can leave every block intact.

The reader fetches the manifest, record blocks, inventory and revision in one transaction.
It checks the declared sizes before allocating decompression buffers and decodes up to four
blocks concurrently, preserving their order. Library validation checks people, records and links.
The remaining inventory must match the original files by UUID and size. This rejects a block
being used as an original. The app checks an original's digest when opening it.

Earlier `LND1` libraries store all metadata in one compressed JSON object with an uncompressed
length and SHA-256 checksum. Opening, previewing and restoring preserve that representation.
The first successful edit upgrades the local library to `LND2` atomically. Keep a backup
from before the upgrade if you still need to open it with a release that understands only `LND1`.

## Protection and validation

Protected exports derive a 256-bit wrapping key with CommonCrypto PBKDF2-HMAC-SHA256,
600,000 iterations and a new random salt. Version 1 uses NFC-normalized UTF-8 passphrases,
at least 12 characters and at most 1,024 bytes. Whitespace is preserved. A blank or
whitespace-only password is invalid for a protected export. The work factor follows
[OWASP's PBKDF2 guidance](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html#pbkdf2).

Each [CryptoKit AES-GCM box](https://developer.apple.com/documentation/cryptokit/aes/gcm/sealedbox)
contains a fresh 12-byte nonce, ciphertext and 16-byte tag. Additional authenticated data uses
the following UTF-8 prefixes immediately followed by the listed binary values.

| Prefix | Authenticated context |
| --- | --- |
| `Linden/v1/key` | Slot mode, library ID and salt |
| `Linden/v1/catalog` | Complete key slot |
| `Linden/v1/piece` | Library ID, storage token, object size, chunk number as UInt64 |

An explicit export setting always creates a new content key, including conversion between
protected and unprotected files. Passing `nil` to the storage API preserves the existing
protection with the [SQLite online backup API](https://sqlite.org/backup.html). Both paths check
every object before publication. Replacing a password in place also rotates the content key,
which may require additional space comparable to the size of the library during the transaction.

Opening checks the exact schema, catalog, inventory and app manifest. A covering index keeps
originals off the startup path. Opening an attachment authenticates each chunk before returning
its bytes. Full verification additionally checks SQLite integrity and authenticates every
original. Independent connections compare the current file identity, SQLite data version and
sealed catalog before writing, so a stale session must reopen after an external change.
Within one store, `readWithRevision()` returns the manifest and a session-local revision UUID.
Pass that value as `expectedRevision` on every edit. A successful commit returns the next UUID.
Competing drafts based on an older revision fail before any database writes. Reopening a
library creates a new session and invalidates draft tokens from previous sessions.

The SQLite wrapper restricts statement and row sizes, disables trusted schemas and mapped
I/O, rejects virtual tables, triggers, views and extra schema objects, and binds all content
as parameters. See [SQLite guidance on untrusted files](https://sqlite.org/security.html).

Protection does not hide the SQLite layout, approximate file sizes, number of chunks or
filesystem metadata. It cannot detect replacement with an entire earlier valid snapshot.
For unprotected libraries the checks help detect accidental damage. Someone holding an
unprotected file can also change its contents and recompute the checks. Only restore files
from sources you trust. This design has not undergone an independent security audit.

## Reproducing the storage tests

Run `./Scripts/swift.sh test --filter LibraryBackupTests` to check selected copies, independent restore,
mixed-profile blocks, deleted links, archived profiles, legacy migration and failure cleanup.
The fixtures contain synthetic records only.

Run from the package root. The third command uses a 208 MiB synthetic original plus 33 bytes
to exercise the last partial chunk. The fourth also exercises 2,000 small files and reports
storage sizes and elapsed times. It excludes the interface, OCR and app-level data decoding.

The last command exercises the repository and index with 10,000 and 100,000 synthetic entries.
Workloads cover four people with documents, one linked Health-style import and one home log.
It reports medians over three passes using the local filesystem cache. A one-row edit must
replace exactly one block. The save timing includes validation, the storage transaction and
index refresh. The open timing includes full metadata decoding and a fresh index.
The separate encoding timing covers preparing the changed block and manifest after validation.

```sh
./Scripts/swift.sh test --filter VaultStoreTests
./Scripts/swift.sh test --filter SegmentTests
MENDGROVE_TEST_LARGE=1 ./Scripts/swift.sh test -c release --filter VaultStoreTests.testSlicedBuffersAndLargeOriginal
MENDGROVE_BENCHMARK_STORAGE=1 ./Scripts/swift.sh test -c release --filter VaultStoreTests.testEditsLeaveOriginalChunksUntouched
MENDGROVE_BENCHMARK_LIBRARY=1 ./Scripts/swift.sh test -c release --filter SegmentPerformanceTests
```
