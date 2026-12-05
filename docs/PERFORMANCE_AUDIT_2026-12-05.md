# FullGram: performance audit, 2026-12-05

## Scope and verification limits

Static review on Windows: FullGram image decoding/prefetch/cancellation, chat-list nickname styling, plugin scheduling and synchronous HTTP guard, lyrics caching, player timers, cosmetics stores, startup hooks and GitHub build packaging. Existing uncommitted changes were preserved. This is not a completed device performance certification or an exhaustive audit of upstream Telegram and third-party libraries.

Xcode, xcrun and Swift are unavailable on this host. No iOS binary was built, no Instruments recording was made, and no FPS, GPU, launch-time, device RAM, battery or production IPA-size improvement is claimed. No commit, push, release or deployment was performed.

## Implemented in this pass

1. **Packaging RAM:** stream ZIP entries in 1 MiB buffers instead of allocating each entire uncompressed entry. Preserve payload bytes, permissions, symlinks, timestamps and comments; atomically replace only if smaller. Clean up temporary files on failure. Stream SHA-256 and read only Mach-O headers/load commands during artifact verification, with bounds checks.
2. **Thumbnail cancellation:** track active requests instead of periodically clearing a 512-entry cancellation history. A cancelled request cannot become active again after other cancellations. Remove tokens on completion/cancellation; check cancellation at main-thread delivery to avoid stale cell updates.
3. **Repeated thumbnail work:** keep an existing request when the same view is configured again with the same preset. Coalesce profile-effect prefetches and reuse the normal thumbnail loader, removing the separate disk/download/decode implementation. Preserve shared downloads for remaining consumers.
4. **Energy:** replace the sleep timer's one-second polling with one-shot timers at minute-label boundaries and expiry. Keep weak captures, main-run-loop execution, cancellation and deadline rechecks after delayed callbacks.
5. **Layer updates:** skip unchanged nickname shadow properties on repeated layouts. Rendering attributes and appearance are unchanged; actual GPU savings require device measurement.

Earlier working-tree changes (static catalogue thumbnails, frame prefetch coalescing, direct artifact output and disabled upload recompression) are not counted as new findings here.

## Measurements

Synthetic packaging fixture: one ZIP_STORED 64 MiB entry containing `bytes(range(256))` repeated; Python on Windows; three runs per implementation, `time.perf_counter` and `tracemalloc`. Baseline is the previous workflow's whole-entry `read`/`writestr` implementation. ZIP CRC validation passed after every run.

| Metric | Before | After |
| --- | ---: | ---: |
| Maximum traced Python allocation peak | 65.14 MiB | 2.59 MiB |
| Median packaging wall time | 0.108 s | 0.112 s |
| Output ZIP size | 260,783 bytes | 260,775 bytes |

This is approximately 96% lower traced allocation peak, not a whole-process RSS measurement. The timing difference does not demonstrate a speedup. The 8-byte ZIP difference is archive metadata, not removed application content.

For a 30-minute sleep timer, nominal scheduled callbacks change from 1,800 to 30 (calculated from the schedule, not measured battery savings). Suspension or clock changes can affect actual callback timing.

## Checks

- `python tools/ci_checks.py`: all checks passed (source/config/assets/security sanity checks, not Swift compilation).
- `python -m unittest discover -s tools -p test_recompress_ipa.py -v`: 4 tests passed; now included in the pre-build workflow.
- Artifact verifier exercised with generated device and simulator Mach-O fixtures; wrong platform and truncated commands rejected.
- All 4 inline Python workflow heredocs passed Python parsing.
- `git diff --check`: passed.

## Remaining device checks and risks

- Instruments Allocations/Leaks/Time Profiler, main-thread stalls, scroll hitches, cold/warm startup and Energy Log remain unmeasured.
- Large profile effects still hold decoded frames while playing: a square 960-pixel, 60-frame RGBA sequence can require about 211 MiB before overhead, per layer. The NSCache cost limit does not bound frames retained by active Core Animation layers. A streaming player needs device frame-by-frame validation; reducing resolution/frame count blindly would violate the requested visual preservation.
- Contact notes and custom lyrics retain synchronous local persistence paths. Moving durable writes to background queues requires lifecycle and persistence tests; those paths were inspected but not changed speculatively.
- Recheck rapid catalogue scrolling/reuse, cancelling more than 512 thumbnails, missing/corrupt effect fallback, timer expiry/reset and foreground return on iOS. Verify unchanged appearance using recorded frames per AGENTS.md.
- Build the complete Telegram target and run its applicable iOS tests on macOS before release. Runtime compatibility and absence of retain cycles across the full application are not established by static checks.
