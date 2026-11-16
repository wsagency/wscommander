# WS Commander performance plan

## Status

This is a benchmark specification, not a report of results. Application implementation now exists, but most scenarios below have not been measured. All numbers below are proposed **targets**, not measured values. Current bounded directory-listing measurements are reported separately in [performance-results.md](performance-results.md); they cover core listing calls only, not UI latency or the other target scenarios. Run on named Apple silicon hardware, macOS version, build configuration and storage, and retain raw result artifacts before comparing.

## Reproducible fixture set

Generate fixtures under a temporary local directory and record generation parameters, filesystem (APFS/HFS+/other), volume type, hardware, OS, app build, power mode, and whether Spotlight indexing is enabled.

| Fixture | Construction | Purpose |
|---|---|---|
| Small | 1,000 entries in one directory; mixed files/folders; names include ASCII, spaces, composed/decomposed Unicode and long names; modest sizes | Baseline listing, sorting, navigation and input latency |
| Medium | 10,000 entries in one directory, with mixed types/extensions, varied sizes/dates, sparse metadata/extended attributes and a subset of thumbnailable images | UI scalability, metadata cost, visible-row preview behavior |
| Large | 100,000 entries in one directory; same name/type diversity; bounded subset of thumbnails; avoid creating 100k large payloads | Stress listing, memory, cancellation and responsiveness |
| Deep tree | 100 directories × 100 entries (100×100 = 10,000 total), with selected unreadable/empty directories where safely reproducible | Recursive search, traversal errors, synchronization and FSEvents reconciliation |
| File workloads | 100 × 1 MiB, 10 × 100 MiB, and one 1 GiB deterministic file | Copy throughput, cancellation latency and memory growth |
| Clone workloads | Same-volume APFS source/target pair, repeated for small and large files; separate cross-volume/non-APFS negative/control case | Compare clone fast path with byte-copy fallback; verify results, never infer clone from speed alone |
| Event workload | On a watched fixture, create/rename/delete 1, 100 and 1,000 entries, including a burst; separately test watcher stop/restart and forced reconciliation path | FSEvents batching, burst response and dropped-event/recovery behavior |

Fixture generator must use deterministic names/content and produce a manifest with expected entry count, hashes for transfer samples and creation parameters. Do not benchmark user home directories or uncontrolled remote services.

## Metrics and proposed targets

These are **initial targets to validate**, not existing performance claims. Define p50 and p95 across at least 10 repetitions after one explicit cold run and one or more warm runs. Separate app cold start from cold filesystem cache; macOS cache eviction is not reliably controllable, so label an observation “cold-start attempt” rather than asserting a true cold cache unless the method is validated.

| Scenario | Measurement | Proposed target (target, not result) | Measurement notes |
|---|---|---|---|
| First visible rows: 1k/10k/100k | Directory navigation completion → first useful visible batch presented | p95 ≤ 300 ms for local APFS fixtures on reference hardware | Report rows visible (e.g. first 100) and initial metadata subset; exclude app launch time and report it separately. |
| Complete listing: 1k | Navigation → all entries available/sortable | p95 ≤ 500 ms | Capture first-visible and full-list separately. |
| Complete listing: 10k | Navigation → complete rows | p95 ≤ 2 s | Include sorting; report optional metadata/icon completion separately. |
| Complete listing: 100k | Navigation → complete rows | p95 ≤ 10 s; first-visible target remains ≤ 300 ms | Do not block UI pending full materialization; target is aspirational and hardware-specific. |
| Warm listing | Revisit same fixture after initial enumeration | p95 first-visible ≤ 150 ms at 1k/10k/100k | Label app cache vs OS cache; do not silently compare unlike cache states. |
| Input latency | Key event to selection/focus/command feedback while lists are loading | p95 ≤ 50 ms; no individual observed stall > 100 ms in 10-minute scripted run | Measure UI event/signpost interval; test navigation, selection, search typing and pane switch. |
| FSEvents refresh | External file operation to visible reconciled row state | p95 ≤ 500 ms for single change; p95 ≤ 2 s for 1,000-event burst | Measure watcher event and rendered reconciliation; confirm no missed changes after recovery rescan. |
| Memory | Peak and settled resident memory with 1k/10k/100k list; after browsing 20 directories | Target ≤ 250 MiB at 100k; return to within 20% of baseline after leaving large directories and cache trim | Measure via Instruments/Activity Monitor; report thumbnail cache and app baseline separately. |
| Cancellation | Cancel a 100k search/list reconciliation and 1 GiB copy | UI acknowledgement ≤ 100 ms; worker stops/cleans within ≤ 1 s for listing/search and ≤ 2 s for file-copy chunk boundary | Copy may leave a documented partial output or remove its temp file; measure cancellation request to terminal state. |
| Copy throughput | 1 MiB, 100 MiB, 1 GiB copy on same-volume fallback and cross-volume where available | Target ≥ 70% of a separately measured system baseline for same storage; record MB/s and CPU | Must validate hashes and report source/target volumes. Do not compare unlike encryption/provider/network paths. |
| APFS clone throughput | Eligible same-volume clone vs byte-copy baseline | Target: clone completion time should scale weakly with file size; report absolute latency and bytes/sec as diagnostic, not pass/fail until baseline established | Clone is an optimization with constraints; verify content and separately confirm actual clone API path was taken. |
| Thumbnail generation | First visible image preview and scroll through 10k fixture | Visible thumbnail p95 ≤ 250 ms; no thumbnail work for non-visible rows | Cache hit/miss recorded; Quick Look/provider support is variable. |
| Search | Name search and content search on 10k/deep tree | Name search p95 ≤ 1 s; content search target reported separately by bytes read | Spotlight and explicit traversal must be measured as separate search modes, with index state recorded. |

## Measurement protocol

1. Build one release-optimized app build and record commit/build identifier, compiler/SDK, hardware, OS, power state, volume/filesystem and fixture manifest.
2. For each fixture, run a cold application start trial, first listing, warm revisit and post-navigation return. Do not claim disk-cache coldness without a reproducible validated cache protocol.
3. Add `OSSignposter`/unified logging intervals around navigation request, enumeration, resource-value fetch, sort, first batch apply, full list apply, FSEvents event receipt/reconciliation, thumbnail request/result, search, copy/clone and cancellation. Use Instruments to correlate UI stalls, CPU, allocations and memory.
4. Record per-run raw timings and counters, then p50/p95; include failed runs and error rates. Never average away outliers or compare different hardware/OS as if controlled.
5. For copy/clone, verify destination hashes and operation result; use a system copy baseline on the same source/target. Report same-volume APFS clone, ordinary same-volume copy and cross-volume copy separately.
6. For FSEvents, verify actual state by rereading the directory after each test; watcher events are hints and recovery must converge. Test single changes and bursts.
7. For cancellation, record request, acknowledgement, worker terminal state, partial output state and bytes processed; do not treat an immediate UI response as proof the underlying task stopped.
8. Repeat after any substantial listing/render/operation change; preserve before/after data and mark targets unmet rather than quietly loosening thresholds.

## Reporting template

For each run record: scenario/fixture manifest; app build; machine and OS; filesystem/volume; cache/index state; repetitions; p50/p95/max; CPU; peak/settled memory; cancellation outcome; correctness/hash result; target pass/fail; anomalies. **Until such evidence is collected, every target remains unmeasured.**
