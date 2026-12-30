# TorrentFlow 0.2.11 (build 15) – native preview

Status: source only. No native test or measured performance improvement yet.
Baseline exact v0.2.10 8530f8bf237654ba802e8bb526ddfa3a49b10031; production performance patch 49608715548d6c6eb1a818cd11eefea74729e308.
One-generation list projections reuse immutable nested transfer data. No network
or queue logic changes.

The benchmark extracts exact single-line published properties and their observers,
memo declarations, localization hook, projection methods and selection reconciliation
from before/after production Store.swift into a MainActor observable test facade,
and compiles actual Models.swift, Workload.swift, Localization.swift and each version's
TransferSelection.swift under identical Swift 6 Release flags. It fails on source drift.
Only engine startup, persistence, poll/selection network calls are excluded: this is
a list projection workload, not an engine, UI or whole-app benchmark.

Synthetic 300 and 1,000 transfer snapshots include duplicate/numeric/multilingual names,
8 fictional file rows each, managed queue ties, drafts, rates, phases, category labels
and route-pause flags. Exact actual downloads/visible row fields, ordered IDs/ranks,
selected ID and actual locales are compared byte-for-byte at every checkpoint
across filter/search/category/queue/rename/removal/empty/restore and localization changes.
One warmup + five alternating AB/BA pairs per scenario. Reports actual OS locale
rather than assuming AppleLocale arguments succeeded; RU/EN/system app localization
hooks exercised. CPU self and wall time include projection/checkpoint computations,
exclude serialization; macOS time -l process peak RSS and physical footprint include
fixture/serialization, missing stats null. Report raw trials and median/min/max.
No actual network, torrent files, user preferences or credentials; no quantitative
claims until measured. Full normal native build, localization, selection, network-profile,
tracker-search, power, workload, engine/magnet, rename and full synthetic UI render
checks must pass, and signed ZIP archive/checksum must be verified. Workflow only
triggers exact branch codex/transfer-list-0.2.11; staging does not start CI or publish.
