# Disk-backed clipboard content (experimental)

This branch rewrites the payload and image lifetime while keeping the existing SwiftUI views, keyboard routing, search modes, pin ordering, rich-text formats, and multi-file paste behavior. SwiftData remains the metadata repository. It no longer owns original clipboard bytes after a successful payload write. This is a first implementation, not a validated replacement application.

## Ownership

- `HistoryItemContent`: type, SHA-256 payload key and byte count. `value` is a compatibility accessor that reads the file for the duration of a consumer operation. It does not cache data in the model. A failed write retains inline data rather than discarding the only copy.
- `PayloadStore`: immutable content-addressed files, atomic writes, mode 0700 directory / 0600 files, no raw-byte cache. Equal bytes share a file. Garbage collection runs after a saved database update and retains files referenced by any content, including pinned items.
- History/decorators: titles and metadata only. Initializing the entire list does not load preview text. Existence checks and deduplication use metadata/fingerprints. Once a consumer does read the text, the decorator caches it keyed by the item's content types, payload keys and sizes, so repeated preview, editor and menu-bar-title reads do not re-read the payload on the main thread.
- `ImageDecoder`: ImageIO downsamples directly to the required pixel size on a serial queue. Thumbnails do not capture the original `NSImage` in a drawing closure. Image work carries an `ImageDecoder.Source`, either a payload file URL or the inline bytes kept after a failed write, never a decoded original. Sizes are fitted in points: a Retina pasteboard TIFF stores 2x pixels tagged 144 DPI, and `dimensions` still reports pixels, as the preview's dimensions row always did. `HistoryItem` caches those dimensions per payload key, because list rows and accessibility labels ask on every view update. Offscreen rows and closed previews/panels release images and reset cancelled task handles.
- OCR: the existing serial Vision queue now receives an `ImageDecoder.Source` and uses an autorelease pool. It uses a file URL whenever a payload exists, so pending operations hold no clipboard bytes and do not own the history item.
- Session modification lookup: weak references, pruned when history items are deleted or replaced.
- Copy: all selected formats are loaded before the system pasteboard is cleared. Missing files abort the copy and automatic paste.
- A payload filename is the SHA-256 of its contents. Anyone who can read the payload directory can therefore test whether a known string was ever copied, which was not possible while the bytes sat inside the SQLite file. The directory is mode 0700 and its files 0600.

There is no global image cache. Only presented rows and the selected preview retain decoded images. Memory can still temporarily rise when the user copies/exports a large item, opens a large text preview, or Vision allocates its own working memory. This branch does not claim a fixed upper bound for the entire process.

## Migration and rollback

The original `Maccy/Storage.sqlite` is preserved. On first launch, SQLite's backup API snapshots committed data, including WAL pages, to `Maccy/Storage-v3.sqlite`. Its journal mode is normalized before the file is renamed. SwiftData performs the additive/renaming schema migration on the new database. Legacy `value` is mapped to `inlineValue` using `originalName`, then externalized in batches of 50 contents, each batch in its own short-lived model context so the migration never holds the whole history in memory. A file write completes before its database reference is saved; interruption leaves either an inline value to retry or an unreferenced file for garbage collection.

Rollback to the original binary uses the untouched original database. Entries captured only by this branch are in the new database and are not reflected in the original. Do not delete the payload directory while retaining the new database. Keeping the original database means the migrated history occupies disk twice until a user removes it; the size shown in settings counts only the new database and the payload directory.

The SwiftData migration is **not verified on this machine**: its Command Line Tools installation lacks the SwiftData/Foundation macro plugins. Do not install this over a daily-use app until the full checks below pass.

## Validation

Run `scripts/test-backend.sh`. With full Xcode this enables production-model persistence tests (`MACCY_PERSISTENCE_TESTS=1`); with Command Line Tools it tests the production filesystem, snapshot and ImageIO sources through symlinks in `BackendHarness`.

Six independent core tests pass locally: payload round-trip/deduplication/GC, invalid keys, I/O failures, WAL-aware snapshot with source preservation, independent downsampled images, and EXIF orientation/aspect ratio. SwiftData persistence tests are authored but not run. The changed app sources pass Swift syntax parsing and the Xcode project passes plist validation; these checks do not establish that the app typechecks or behaves correctly.

Required before use: run the opt-in persistence suite; build and run the existing Maccy and UI suites with full Xcode; exercise old history migration, formatted/plain text, multiple files, Universal Clipboard, pins, edit, search, Paste Stack, and close/reopen; measure the complete app across a long workload, including OCR. No installed application or real history database was changed during development.

A synthetic ownership benchmark is available:

```sh
swiftc -parse-as-library -O -D BACKEND_TESTING Maccy/MemoryCore/PayloadStore.swift scripts/MemoryBenchmark.swift -o /tmp/maccy-memory-benchmark
/tmp/maccy-memory-benchmark inline
/tmp/maccy-memory-benchmark disk
```

For 64 generated payloads of 4 MiB each (256 MiB total), separate fresh processes measured approximately 259.1 MiB physical footprint with inline retention versus 7.3 MiB with disk references. These are backend ownership measurements, not a measured reduction for the full Maccy app.

Design references: [CopyQ on-demand item data](https://copyq.readthedocs.io/en/latest/faq.html#how-can-i-reduce-copyq-memory-usage), [Ditto](https://github.com/sabrogden/Ditto). No GPL implementation code was copied.
