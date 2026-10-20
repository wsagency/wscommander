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
