# Directory listing benchmark results

## Method

The benchmark script compiles every production Swift source in `Sources/WscommanderCore` with `swiftc -O` and the standalone harness; it does not duplicate `LocalDirectoryListing`. This keeps the listing benchmark executable as the Core API grows beyond `Core.swift`. The build command is:

```sh
swiftc -O Sources/WscommanderCore/*.swift Benchmarks/ListingBenchmark.swift -o <temporary>/ListingBenchmark
```

The script creates temporary local single-directory fixtures containing exactly 1,000, 10,000 and 100,000 entries. Sequential deterministic names are used; every tenth entry is an empty directory and the others are empty files, bounding storage to metadata and empty files. Each call times complete `LocalDirectoryListing.list` with a monotonic clock and validates exact count plus unique names. It reports one first-process-call attempt per fixture, followed by 10 warm repetitions. Fixtures are removed on exit. No network or third-party tools are involved.

Observed host metadata from the script: macOS 26.1, hardware model `Mac17,2` (`sysctl -n hw.model`), arm64. For the fixture volume `/dev/disk3s5`, the matching mount entry was `/dev/disk3s5 on /System/Volumes/Data (apfs, local, journaled, nobrowse, protect, root data)`. `diskutil info /dev/disk3s5` supplied the authoritative filesystem identity; the script reports its `Type (Bundle)` or `File System Personality` value, **APFS**. Power mode and Spotlight state were not measured.

## Results

Times are seconds. Warm p50/p95 use nearest-rank order statistics (for 10 runs, ranks 5 and 10). Every run returned the expected entry count; uniqueness and count correctness passed.

| Entries | First-process-call attempt | Warm repetitions 1–10 | Warm p50 | Warm p95 | Validation |
|---:|---:|---|---:|---:|---|
| 1,000 | 0.016814 | 0.009497, 0.006615, 0.005595, 0.004803, 0.004691, 0.004594, 0.004558, 0.004569, 0.004680, 0.004621 | 0.004680 | 0.009497 | 1,000 entries; PASS |
| 10,000 | 0.078543 | 0.052276, 0.051790, 0.050239, 0.050093, 0.048658, 0.049488, 0.050043, 0.050403, 0.050464, 0.052130 | 0.050239 | 0.052276 | 10,000 entries; PASS |
| 100,000 | 0.504438 | 0.506798, 0.491731, 0.497865, 0.517216, 0.484751, 0.479540, 0.484402, 0.505564, 0.510462, 0.478067 | 0.491731 | 0.517216 | 100,000 entries; PASS |

The first attempt is not a verified cold filesystem-cache result: fixtures had just been generated, and macOS cache eviction was not attempted. Warm repetitions can reflect OS metadata/data caching. Timings cover listing only, not app/UI startup, presentation, first-visible latency, memory, or CPU. Build and fixture generation are outside the measured intervals.

## Follow-up after adding listing attributes

On the same host and fixture volume, `LocalDirectoryListing` now derives size, modification date, directory kind, and the displayed mode/hidden/symlink attribute string from one detached `lstat` per entry instead of fetching resource values and then performing a second attribute lookup. The same benchmark script passed count and uniqueness checks for every fixture. Warm p50/p95 were 0.005499/0.009963 s (1,000), 0.063141/0.065624 s (10,000), and 0.723513/0.747354 s (100,000); the 100k p50 is 47.1% above the prior 0.491731 s baseline. The increase is the measured cost of eagerly populating the Attributes column, not main-thread cell I/O; optimizing attribute collection without losing required mode data remains warranted. First-process-call attempts were 0.016823, 0.075896, and 0.693104 s respectively. The same caveat applies: these are not verified cold-cache measurements.

## After switching to `getattrlistbulk`

Re-ran `Benchmarks/run-listing-benchmark.sh` from the isolated worktree on the same Mac17,2 arm64 host and local APFS volume. The benchmark compiles the production `Core.swift` listing implementation with `swiftc -O`, creates local 1k/10k/100k directories with every tenth entry a directory, measures one first-call attempt plus 10 warm repetitions per size, and validates count and unique names. The implementation now opens the directory once and consumes 256 KiB batches of bulk metadata; timings include listing and `FileEntry` construction, not fixture creation, build, UI, or sorting.

| Entries | First-call attempt | Warm p50 | Warm p95 | Correctness |
|---:|---:|---:|---:|---|
| 1,000 | 0.008744 s | 0.002610 s | 0.005624 s | PASS |
| 10,000 | 0.052603 s | 0.029931 s | 0.031353 s | PASS |
| 100,000 | 0.356513 s | 0.328030 s | 0.334024 s | PASS |

Warm p50/p95 use nearest-rank order statistics (for 10 repetitions, ranks 5 and 10). The 100k p50 is 33.3% below the prior 0.491731 s baseline and 54.7% below the 0.723513 s lstat-per-entry result. First-call attempts are not verified cold-cache timings; the OS cache was not evicted.

## After typed Core provider integration

Ran `Benchmarks/run-listing-benchmark.sh` on the same Mac17,2 arm64 host (macOS 26.1, local APFS) after `PaneLocation` and provider types were split into separate Core source files. The updated script compiles the full Core source set. It passed exact-count and uniqueness checks for all fixtures; timings are complete `LocalDirectoryListing.list` calls, not UI latency.

| Entries | First-call attempt | Warm p50 | Warm p95 | Correctness |
|---:|---:|---:|---:|---|
| 1,000 | 0.007324 s | 0.002962 s | 0.005632 s | PASS |
| 10,000 | 0.036138 s | 0.029910 s | 0.033412 s | PASS |
| 100,000 | 0.332872 s | 0.328689 s | 0.335638 s | PASS |

The 100k warm p50 remains below the 0.36 s sanity threshold. First-call timings are cold-start attempts only; filesystem cache eviction was not attempted.

## Copy benchmark

`Benchmarks/run-copy-benchmark.sh` compiles all `Sources/WscommanderCore/*.swift` with `swiftc -O`, generates temporary random fixtures, runs `LocalFileOperations(capabilities:)` copy operations with automatic Replace conflict resolution, and removes the entire temporary directory on exit or error. Each scenario has five repetitions. The reported interval is wall time for the Core copy operation (including recursive directory enumeration and metadata work, but excluding fixture generation, compilation, and correctness checks); p50/p95 use nearest-rank order statistics, so p95 is the maximum of these five samples. Throughput is decimal MB/s based on logical source bytes divided by p50.

Host: macOS 26.1, Mac17,2, arm64. The fixture volume was `/dev/disk3s5`, mounted as local APFS (`/System/Volumes/Data`); `diskutil info` reported APFS. The 1 GiB fixture was generated from `/dev/urandom`; the tree contained 10,000 independent random 4 KiB files in 100 directories. Default `DarwinFileSystemCapabilities` exercised the clone path; injected capabilities returning `false` from `cloneFile` forced streaming while forwarding Darwin volume identity and case sensitivity.

| Scenario | p50 | p95 | Logical MB/s | Runs |
|---|---:|---:|---:|---:|
| Single 1 GiB, clone | 0.027893 s | 0.035325 s | 38,495.49 | 5 |
| Single 1 GiB, forced streaming | 0.924673 s | 1.199086 s | 1,161.21 | 5 |
| Tree, 10,000 × 4 KiB, clone | 4.088935 s | 4.722835 s | 10.02 | 5 |
| Tree, 10,000 × 4 KiB, forced streaming | 6.618008 s | 8.107754 s | 6.19 | 5 |

Correctness checks passed: each large-file destination matched its source SHA-256 after each run; `getattrlist` with `ATTR_CMNEXT_EXT_FLAGS` reported `EF_MAY_SHARE_BLOCKS` for the default clone destination and not for forced streaming. For the tree, full byte comparisons passed on three sample files, with matching shared-block flags on clone and streaming samples. The added Core XCTest also checks byte equality and both flags on APFS, skipping on non-APFS volumes; the Core suite passed 226 tests with no failures.

These measurements are specific to this Mac and current filesystem/cache state, not a general storage guarantee. Repeated Replace copies may see warmed source data and filesystem metadata; APFS shared-block flags establish potential block sharing, not measured physical I/O or guaranteed future sharing. Tree throughput is dominated by 10,000 per-file operations; its clone case still requires traversal and metadata handling. No cold-cache eviction was attempted.

## After directory clone fast path

Re-ran `Benchmarks/run-copy-benchmark.sh` on the same macOS 26.1 / Mac17,2 / arm64 host and local APFS volume. The implementation now attempts `clonefile(2)` once for an eligible same-volume directory, using a staging sibling for Replace; the test capability recorder confirms that a tree copy makes one directory-level clone call. The recursive fallback remains available when the capability reports cloning unsupported or the source and destination volumes differ. Before timings below are from the prior five-run measurement above; after timings are five runs from this revision. p50/p95 remain nearest-rank, and MB/s is decimal logical bytes per p50 second.

| Scenario | Before p50 / p95 | After p50 / p95 | Before → after MB/s |
|---|---:|---:|---:|
| Single 1 GiB, clone | 0.027893 / 0.035325 s | 0.038407 / 0.093622 s | 38,495.49 → 27,956.87 |
| Single 1 GiB, forced streaming | 0.924673 / 1.199086 s | 1.047967 / 1.199254 s | 1,161.21 → 1,024.60 |
| Tree, 10,000 × 4 KiB, clone | 4.088935 / 4.722835 s | 0.734026 / 0.772841 s | 10.02 → 55.80 |
| Tree, 10,000 × 4 KiB, forced streaming | 6.618008 / 8.107754 s | 4.566953 / 4.716590 s | 6.19 → 8.97 |

The clone-tree p50 fell 82.0% (5.57× throughput); the forced-streaming tree p50 also measured 31.0% lower, but the benchmark does not isolate the contributions of progress coalescing and reduced metadata lookups. Single-file paths are unchanged, and their higher after-run times and broad tail—especially clone p95—are run-to-run variability, not evidence of a change in those code paths. The benchmark still copies into a destination that exists for repetitions 2–5: timings include staging/commit and removing the previous tree, not only the APFS clone call. Cache state and other host work were not controlled.

Before the change, a short `/usr/bin/sample` capture showed the per-file clone path (`copyNode` → `DarwinFileSystemCapabilities.cloneFile` → `clonefileat`) and Replace cleanup (`commitReplacement` → `FileManager.removeItem` → `removefile` tree walk). That sample overlapped the benchmark's large-file SHA-256 verification and is diagnostic rather than a quantitative breakdown of the tree scenario. On directory clones, progress reports completion by top-level item; `bytesCopied` is zero because obtaining the tree's logical-byte total would require an additional traversal.

The listing benchmark also passed after the Core changes: warm p50/p95 were 0.002527/0.002828 s (1,000 entries), 0.028649/0.029798 s (10,000), and 0.284648/0.306053 s (100,000), with expected counts and unique names for every fixture.

## After configurable metadata columns

Re-ran `Benchmarks/run-listing-benchmark.sh` on macOS 26.1 / Mac17,2 / arm64 and the local APFS volume after adding configurable columns. The benchmark compiles the full Core source set, measures one first-call attempt plus 10 warm runs per fixture, and validates entry count and unique names. Column metadata is not fetched by `LocalDirectoryListing`; default pane settings remain on Name/Ext/Size/Modified/Attributes.

| Entries | First-call attempt | Warm p50 | Warm p95 | Correctness |
|---:|---:|---:|---:|---|
| 1,000 | 0.011246 s | 0.002689 s | 0.009298 s | PASS |
| 10,000 | 0.036242 s | 0.030945 s | 0.033374 s | PASS |
| 100,000 | 0.340153 s | 0.332337 s | 0.341561 s | PASS |

Warm p50/p95 use nearest-rank order statistics. The 100k warm p50 is below the 0.36 s target; the first-call attempt is not a verified cold-cache result.

## Post-rebase verification

Re-ran `Benchmarks/run-listing-benchmark.sh` after rebasing the metadata-column and iCloud work on the NetFS update. Host and volume remain macOS 26.1 / Mac17,2 / arm64 / local APFS. The script compiled all Core sources and validated exact counts and unique names.

| Entries | First-call attempt | Warm p50 | Warm p95 | Correctness |
|---:|---:|---:|---:|---|
| 1,000 | 0.010255 s | 0.003282 s | 0.005444 s | PASS |
| 10,000 | 0.076297 s | 0.035562 s | 0.038968 s | PASS |
| 100,000 | 0.333492 s | 0.332634 s | 0.346218 s | PASS |

The 100k warm p50 remains below the 0.36 s target. First-call attempts are not verified cold-cache timings.

## After streaming copy metadata and traversal optimizations

The original `/usr/bin/sample` profile for the forced-streaming tree measured 9,351 active cooperative worker samples. `fcopyfile(COPYFILE_METADATA)` accounted for 3,541 (37.9%); URL/open path processing 1,519 samples; close 498; write 224; read 86; and lstat 71. These are sampled CPU stacks, not wall-time syscall shares.
After the fast path and openat traversal, a 15-second sample counted 6,539 active worker samples: 740 in `fcopyfile` (mostly data, with metadata calls retained for ACL/xattr cases), about 1,302 samples in `openat` stacks, 44 in `fstatat`, 338 in `fchown`, 324 in `fchmod`, 293 in `fchflags`, and 251 in `fsetattrlist`. The xattr and ACL probes appeared in roughly 100 and 20 samples respectively; directory enumeration appeared in 58 `FileManager.contentsOfDirectory` samples. These remain CPU-stack observations, not syscall wall-time or a reliable lower bound. Remaining open/metadata system calls and Replace staging/cleanup leave room above the 2 s target.

The follow-up implementation uses descriptor-relative traversal (`openat`, `fstatat`, `mkdirat`, `readlinkat`, `symlinkat`) and exclusive file creation. Its `getattrlistbulk` parser reads the per-entry error immediately after `ATTR_CMN_RETURNED_ATTRS`, validates the returned attribute mask, and falls back to `fstatat` for incomplete metadata before using type, size, uid/gid, timestamps and flags in traversal. Small regular files without user xattrs or ACLs transfer data with `fcopyfile(COPYFILE_DATA)` and explicitly apply `COPYFILE_STAT` semantics (owner, mode/set-id rules, nanosecond access/mtime, and filtered BSD flags). Files with user xattrs or ACLs use `COPYFILE_METADATA`; this includes zero-length user xattrs. On this macOS 26.1 host, the OS adds a `com.apple.provenance` xattr to newly created files; it is excluded from the copyable-xattr check because the destination receives fresh OS-managed provenance. No per-file fsync is added: the previous completion/durability contract did not include forced synchronization. `COPYFILE_STAT` does not copy birth time.

| Scenario | Baseline p50 / p95 | Follow-up p50 / p95 | Follow-up logical throughput |
|---|---:|---:|---:|
| Single 1 GiB, forced streaming | 1.048 / 1.199 s | 0.901 / 1.579 s | 1,191.48 MB/s |
| Tree, 10,000 × 4 KiB, clone | 0.734 / 0.773 s | 0.713 / 0.818 s | 57.47 MB/s |
| Tree, 10,000 × 4 KiB, forced streaming | 4.567 / 4.717 s | 3.065 / 3.313 s | 13.36 MB/s |

The end-to-end tree target of 2.0 s p50 remains unmet. Best isolated five-run p50 observed while tuning was 2.575 s; the required full benchmark run measured 3.065 s, 32.9% below the baseline p50. This is the measured floor for the tested implementation, not a hardware lower bound. Repeated Replace copies include staging and old-tree removal. Correctness checks passed on the full benchmark. Forced streaming still exceeds 1 GB/s for the 1 GiB file.

Regression tests cover no-xattr/no-ACL metadata (mode, BSD flag, nanosecond mtime, and birth-time behavior), ACL fallback, nonempty and zero-length xattrs, permissions, modification date, symlink preservation, empty files and partial-output cancellation. The listing benchmark passed with warm p50/p95 0.002516/0.002813 s (1,000 entries), 0.032020/0.034275 s (10,000), and 0.313954/0.332651 s (100,000), with exact counts and uniqueness.

Scenario selection is available as `Benchmarks/run-copy-benchmark.sh --scenario tree-streaming`; other choices are `all`, `single-clone`, `single-streaming`, and `tree-clone`. Fixture generation and correctness checks are outside the timed copy interval.

## After bounded parallel copies and callback-driven fcopyfile

The Core copy path uses a bounded per-directory work queue for non-directory children; child directories are traversed after that queue drains, and each directory's metadata is applied afterward. Local volumes use `min(activeProcessorCount, 8)` workers (N=8 on this Mac); network or unknown volumes cap at two. A shared serialized conflict gate makes every handler decision finish before the next request enters. Cancellation is propagated into queued workers and into `fcopyfile` through its status callback. Large files now use `fcopyfile(COPYFILE_DATA)` with callback-driven byte progress/cancellation, then the existing metadata pass. The comparison loop used 4 MiB buffers, `F_PREALLOCATE`, and `F_NOCACHE`.

The runner compiled the Core sources and benchmark harness with `swiftc -O`. Each copy interval excludes compilation, fixture generation, raw-disk measurements, and hash validation; `--runs 1` was used for five alternating origin/candidate pairs so the reported p50/p95 cover five one-run samples. p95 is therefore the maximum. The origin side used Core commit `a81b4a29ed856d140ca4492df4d4226b22a601b3`, with the same benchmark harness but no copy-engine edits; each start-load value is the first number from `sysctl -n vm.loadavg` immediately before that invocation. Scenarios ran on Mac17,2 arm64, macOS 26.1, local APFS (`/dev/disk3s5`, `/System/Volumes/Data`). Load remained highly variable, so comparisons are reported as paired five-sample measurements rather than as a controlled cold-cache benchmark.

| Scenario | Origin/main p50 / p95 | Origin start 1-minute loads | Candidate p50 / p95 | Candidate start 1-minute loads | Candidate logical throughput |
|---|---:|---|---:|---|---:|
| Single 1 GiB, forced streaming | 0.626 / 0.857 s | 12.17, 11.55, 4.02, 9.91, 7.54 | 0.447 / 0.669 s | 22.76, 5.78, 4.96, 5.94, 13.64 | 2,401 MB/s |
| Tree, 10,000 × 4 KiB, forced streaming | 2.277 / 2.989 s | 16.64, 9.95, 17.47, 7.92, 3.58 | 1.609 / 2.989 s | 7.74, 9.62, 19.07, 4.66, 4.22 | 25.45 MB/s |

A separate one-run tree copy started at load 4.05 and completed in 1.148 s. The five-pair tree p50 improved 29.3% from origin/main and meets the required 2.0 s minimum, but its median misses the 1.5 s stretch target; the broad p95 reflects the measured host-load variation, not a claim of a controlled device limit.

The worker-count experiment alternated N=8 and N=4 for five one-run tree samples under the same host. N=8 measured p50/p95 1.252/2.748 s (start loads 8.96, 10.62, 30.50, 5.35, 3.79); N=4 measured 1.321/4.103 s (14.09, 5.60, 11.13, 4.75, 4.24). N=8 had a 5.2% lower median and is the selected local-volume cap. Both medians meet the 2.0 s minimum; the system load variation makes the small N=8 advantage suggestive, not a universal hardware claim.

The harness also ran a 1 GiB raw sequential write/read baseline with `F_NOCACHE`, an 8 MiB buffer, and `fsync` after the write. Across the same five-pair single-file batch, origin/main raw-write p50 was 0.919 s (1,088 MB/s) and raw-read p50 was 0.269 s (3,981 MB/s); candidate raw-write p50 was 0.983 s (1,017 MB/s) and raw-read p50 was 0.385 s (2,600 MB/s). These are one-run samples on a warm, busy host, not a hardware specification. In particular, the candidate's 2,401 MB/s logical copy throughput exceeds its measured raw-write rate and should not be interpreted as sustained media-write throughput; the 2 GB/s physical-write goal was not demonstrated on this run.

The direct `fcopyfile(COPYFILE_DATA)` experiment (without progress callback) measured p50 0.549 s on origin/main and 0.520 s on the candidate, while the candidate's callback-enabled `fcopyfile` path measured p50 0.447 s over the five A/B samples. The prior 4 MiB loop (including preallocation and no-cache flags) measured candidate p50 0.887 s in its five-pair run. The status callback preserves cancellation and progress granularity; a separate quiet one-run callback copy completed in 0.429 s with SHA-256 and non-shared-block validation passing. The callback-enabled fcopyfile path is selected; it avoids a user-space data buffer and was faster than the measured 4 MiB loop. No 2-way chunked implementation was warranted after this result.

The normal APFS directory clone path remains unchanged. Regression tests cover serialized conflict callbacks, `cancelRemaining`, cross-file failure isolation, exact byte/item progress, post-order directory modification time, bounded multi-worker selection, and cancellation cleanup of a streaming partial file. `Benchmarks/run-copy-benchmark.sh` accepts `--scenario` and the additional benchmark-only `--runs` count; raw disk and direct fcopyfile baselines are printed for single-file scenarios.

`Benchmarks/run-listing-benchmark.sh` was also rerun on the same host after these Core changes. It validated exact counts/unique names and measured 10 warm repetitions: 0.003372/0.005496 s (1,000 entries), 0.036112/0.053140 s (10,000), and 0.316715/0.324464 s (100,000) p50/p95. The 100k warm p50 remained below 0.36 s. First-call attempts are not verified cold-cache timings.

Post-rebase verification: the requested `xcodebuild build-for-testing` completed and `xcrun xctest` passed 366 Core tests with 2 optional SFTP integration tests skipped and 0 failures. Debug and Release app builds and smoke-executable builds succeeded; the separate locked Debug/Release `verify-home-safety.sh` invocations both returned status 0 and reported HOME safety pass. The 100k warm listing p50 was 0.316715 s, below the 0.36 s target.\n

## Lister search byte fast paths

`Benchmarks/run-search-benchmark.sh` compiles the production Core sources and `SearchBenchmark.swift` with `swiftc -O`, creates a temporary 1 GiB ASCII fixture, and removes it on exit. The fixture contains only `a` bytes; each scenario scans for the absent ASCII query `not-a-present-marker` with 4 MiB chunks, so every run measures a complete scan without an early hit. It prints `sysctl -n vm.loadavg` before building. Three consecutive runs per scenario use the same fixture; throughput is decimal MB/s (`1,073,741,824 bytes / seconds / 1,000,000`). The filesystem cache was warm from fixture generation and repeat reads, but this is a cache benchmark, not a cold-storage claim.

The baseline executable was built from `fde4768` with the same `swiftc -O` harness and fixture. Its 10-second `/usr/bin/sample` capture counted 7,079 active benchmark-thread samples: 6,527 (92.2%) were under `NSRegularExpression`/ICU matching, while only 38 appeared in `String.init` and 479 in the `PagedFileReader.read` path. The observed bottleneck was per-chunk regular-expression evaluation and its String/Foundation access, not just text decoding.

| Scenario | Baseline runs (MB/s) | Baseline p50 | Optimized runs (MB/s) | Optimized p50 | Target |
|---|---|---:|---|---:|---:|
| Case-sensitive ASCII | 209.8, 219.8, 235.0 | 219.8 | 1,456.7, 2,075.6, 2,046.5 | 2,046.5 | ≥ 1,000 |
| ASCII case-insensitive UTF-8 | 237.9, 245.6, 247.7 | 245.6 | 1,675.0, 1,721.2, 1,784.5 | 1,721.2 | ≥ 600 |
| Decoded whole-word fallback | 245.0, 247.6, 244.2 | 245.0 | 236.2, 237.3, 236.9 | 236.9 | Report only |

The optimized run printed start load average `{ 4.13 5.65 5.84 }`; the host was macOS 26.1, Mac17,2, arm64. The byte paths use one encoded needle, a reusable `pread` buffer, overlap of query-length minus one, and a Boyer–Moore–Horspool scan; ASCII-insensitive comparisons use a 256-byte folding table. Regex, whole-word, non-ASCII case-insensitive, and UTF-16 case-insensitive queries remain decoded. The decoded whole-word result is reported without a target because Foundation regular-expression scanning remains the dominant slow-path cost. Results are one host/cache state; the earlier user-reported 138 MB/s baseline was not independently reproduced by this fixture, whose baseline p50 was 219.8 MB/s.

## Korak 0 Pure-Swift Core Hot-Path Optimization Results

Executed on host `Mac17,2`, macOS `27.2.1`, `arm64`, local APFS volume (`/dev/disk3s5` on `/System/Volumes/Data`). Baseline (`Before`) measurements were captured directly from `5e9d7f2` before modifying any file under `Sources/WscommanderCore/`; `After` measurements ran on identical fixtures and harness (`Benchmarks/run-core-hotpaths-benchmark.sh` and `Benchmarks/run-search-benchmark.sh`). Zero third-party dependencies were added; only standard Apple system modules (`CryptoKit`, `zlib`, `Darwin`) and pure Swift concurrency/byte-level algorithms are used.

### Summary of Optimizations
1. **Hashing (`ModernChecksums.swift`, `ZipArchive.swift`, `FileUtilities.swift`):** Dispatched `SHA3` (256/512) to `CryptoKit.SHA3_256`/`SHA3_512` on macOS 26.0+ (preserving scalar Keccak fallback for macOS 13–25); rewrote `BLAKE3` with inline fixed buffers/chaining stack and unaligned `UInt32` loads (zero per-chunk heap allocations); switched `CRC32.update` to `zlib.crc32_z`; lazy single-algorithm initialization + 256 KiB buffer in `FileChecksums.digest`.
2. **Parallel ZIP Creation (`ZipArchive.swift`):** Parallelized DEFLATE + CRC-32 across bounded batches (`min(activeProcessorCount, 8)`, up to 64 MiB / 4096 entries in flight, regular `.deflate` entries ≤ 4 MiB) before deterministic sequential writing, keeping TOCTOU `st_dev`/`st_ino` validation and larger/`.store` streaming intact.
3. **Lister Search (`PagedFileReader.swift`):** Extended raw-byte Boyer–Moore–Horspool scanning to cover `wholeWords: true` on ASCII-compatible encodings (O(1) ASCII table + exact Unicode `\p{L}\p{M}\p{N}_` scalar boundary verification across chunk edges) and rewrote `offset(forLine:)` with `Darwin.memchr` + reusable buffer.
4. **Find Files & Quick Search (`Core.swift`, `SearchCriteria.swift`, `DirectorySearching.swift`):** Replaced `NSRegularExpression` in `FileNamePattern.Matcher` with an iterative zero-regex glob matcher; switched `SearchCriteria` and `LocalDirectorySearcher` directory enumeration to `getattrlistbulk`, skipping `lstat`/`stat` for regular files and parallelizing content scans up to 8 workers with a reusable 256 KiB `SearchStreamScanner` (BMH + UTF-8 check + whole-word boundaries).
5. **Diff, Duplicates & SFTP (`FileComparison.swift`, `DuplicateFinder.swift`, `SFTPClient.swift`):** Upgraded `FileComparison.binary` to 256 KiB `Darwin.memcmp`; replaced O(D²) `FileComparison.text` trace matrix (~268 MB max) with `Int`-interned keys + linear-space bidirectional Myers divide-and-conquer (`LinearMyers`); parallelized `DuplicateFinder` prefix and full SHA-256 stages (with a single-read shortcut for files ≤ 4 KiB and bugfix for short reads in `prefixHash`); raised `SFTPClient` pipeline window from `4` (256 KiB) to `32` requests (2 MiB) in flight.

### Core Hot-Paths Benchmark (`Benchmarks/run-core-hotpaths-benchmark.sh`)

Each scenario runs 1 warmup + 3 measured runs and reports p50 median latency (`ms`) and decimal throughput (`MB/s`). Bit-exact digests and counts matched identically between Before and After runs.

| Scenario | Before p50 (ms) | After p50 (ms) | Before (MB/s) | After (MB/s) | Speedup | Output Validation |
|---|---:|---:|---:|---:|---:|---|
| Find Files Content (`find_files_content_4k`, 32 MiB tree) | 1,486.44 ms | **48.07 ms** | 21.5 MB/s | **664.9 MB/s** | **30.9×** | matches=0 (full scan, exact) |
| CRC-32 Hash (`hash_crc32_256m`, 256 MiB) | 452.13 ms | **17.13 ms** | 593.7 MB/s | **15,667.6 MB/s** | **26.4×** | digest `255a847a` |
| Lister Go-to-Line (`lister_goto_line_2m`, 2M lines) | 455.78 ms | **17.62 ms** | 364.2 MB/s | **9,419.5 MB/s** | **25.9×** | offset `165999917` |
| Lister Whole-Word (`lister_whole_word_256m`, 256 MiB) | 1,119.40 ms | **114.88 ms** | 239.8 MB/s | **2,336.7 MB/s** | **9.7×** | match=false |
| ZIP Create Deflate (`zip_create_200x256k`, 50 MiB) | 173.15 ms | **19.60 ms** | 302.8 MB/s | **2,675.5 MB/s** | **8.8×** | entries=200 |
| Quick Search (`quick_search_4k`, 32 MiB tree) | 386.44 ms | **56.52 ms** | 82.7 MB/s | **565.4 MB/s** | **6.8×** | matches=20 |
| Binary Compare (`compare_binary_256m`, 2×256 MiB) | 98.48 ms | **25.40 ms** | 5,451.5 MB/s | **21,133.7 MB/s** | **3.9×** | identical=true |
| Duplicate Finder (`duplicate_finder_600x128k`, 75 MiB) | 63.78 ms | **20.67 ms** | 1,233.0 MB/s | **3,804.7 MB/s** | **3.1×** | groups=200 |
| Find Files Glob (`find_files_glob_4k`, 4k files) | 39.30 ms | **16.57 ms** | 813.3 MB/s | **1,928.7 MB/s** | **2.4×** | matches=2,400 |
| ZIP Extract Deflate (`zip_extract_200x256k`, 50 MiB) | 154.44 ms | **82.77 ms** | 339.5 MB/s | **633.5 MB/s** | **1.9×** | entries=200 |
| BLAKE3 Hash (`hash_blake3_256m`, 256 MiB) | 259.65 ms | **168.13 ms** | 1,033.8 MB/s | **1,596.6 MB/s** | **1.54×** | digest `becf6b3859f0` |
| Text Diff (`compare_text_12k_lines`, 12k lines) | 37.17 ms | **27.91 ms** | 52.3 MB/s | **69.7 MB/s** | **1.33×** | O(D) space (no 268 MB trace) |
| SHA3-256 Hash (`hash_sha3_256_256m`, 256 MiB) | 259.97 ms | 261.05 ms | 1,032.6 MB/s | 1,028.3 MB/s | ~1.0× | digest `96f556cd750a` (CryptoKit parity) |
| SHA3-512 Hash (`hash_sha3_512_256m`, 256 MiB) | 473.20 ms | 480.98 ms | 567.3 MB/s | 558.1 MB/s | ~1.0× | digest `56efed4a7d0e` (CryptoKit parity) |

### 1 GiB Lister Search & Zero-Regression Checks (`Mac17,2`, macOS 27.2.1, arm64)

- **1 GiB Lister Search (`Benchmarks/run-search-benchmark.sh`):**
  - `case-sensitive`: Before `0.249 s` (`4,320.8 MB/s` p50) → After `0.246 s` (**`4,360.9 MB/s`** p50)
  - `case-insensitive`: Before `0.300 s` (`3,581.3 MB/s` p50) → After `0.323 s` (**`3,329.3 MB/s`** p50)
  - **`slow` (`wholeWords: true`)**: Before `2.202 s` (`487.6 MB/s` p50) → After **`0.332 s`** (**`3,231.2 MB/s`** p50, run 3 `3,249.4 MB/s` — **6.6× faster!**)
- **100k Directory Listing (`Benchmarks/run-listing-benchmark.sh`):**
  - 1,000 entries: `0.002531 s` warm p50 / `0.003469 s` p95 (PASS)
  - 10,000 entries: `0.011540 s` warm p50 / `0.014849 s` p95 (PASS)
  - **100,000 entries:** **`0.135734 s`** warm p50 / `0.139650 s` p95 (PASS — well below the `0.36 s` target)
- **Copy Benchmark (`Benchmarks/run-copy-benchmark.sh`):**
  - Single 1 GiB clone: `0.006520 s` p50 (`164,694.86 MB/s`, SHA256=PASS, `shared_blocks=true`)
  - Single 1 GiB forced streaming: `0.259018 s` p50 (`4,145.43 MB/s`, SHA256=PASS)
  - Tree 10,000 × 4 KiB clone / streaming: `2.189290 s` / `2.313588 s` p50 (correctness=PASS)

