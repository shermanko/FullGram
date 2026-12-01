# Build and security audit — 2026-11-30

## Confirmed evidence

- Working tree was clean at audit start.
- Build entry point: `build-system/Make/Make.py`, Bazel target `Telegram/Telegram`.
- Pins in `versions.json`: Bazel 9.2.0, Xcode 27.1, macOS 27.
- Local host is Windows; `xcodebuild`, `swift`, and `bazel` were not found on PATH.
- GitHub Actions run 46462663783 failed compiling PeerInfoScreen:
  `FullGramSettingsController.swift:1156`: missing `fullGramPrivateModeController`.
  Recursive symbol search under submodules found only that call, no definition.
- Same compilation reports failure to infer ItemGenerationArguments at line 1204;
  it was not reported again in run 46501695298 after restoring the screen.
- `python tools/ci_checks.py` passed all reported checks. These are static checks,
  not proof of compilation, runtime safety, or absence of secrets.

## Coverage and outstanding work

- Inspected repository instructions, build version pins, workflow and failed CI diagnostics.
- Restored the removed private-mode screen from the parent of 8b72fa66f5 in
  commit 9847d1f1c8. The existing settings keys and navigation are preserved.
- macOS release build for that commit ran as GitHub Actions run 46501695298
  on ci/fullgram-build-audit, with Actions cache restore disabled and release
  publishing disabled. Source checks passed.
- On 2026-12-01, confirmed run 46501695298 advanced to TelegramUI and failed at ChatHistoryListNode.swift:4272.
  The message album loop destructured two fields from a five-field tuple.
  Fixed the pattern to preserve interactive deletion tracking for all album members.
- Checked the adjacent expiry comparisons against the TelegramCore producers.
  Countdown expiry is stored as Unix time. Both chat history paths now compare
  against that same epoch using a 64-bit current timestamp.
- Commit 434e583a75 contains the album loop and signing fixes. Commit 4dfecb8f3c
  adds the timestamp correction. Both are on ci/fullgram-build-audit. The
  latest release build is run 46592753573, with cache restore allowed and
  publishing disabled.
- Worker authentication regression tests passed (3/3).
- Reviewed codesigning checkout and binary output handling. Removed shell
  interpolation from Git invocation, enabled SSH host verification, and fixed
  accidental UTF-8 decoding of binary provisioning payloads.
- Exercised binary output, textual output and nonzero process status locally.
  Cloning and refreshing a local Git fixture with spaces in its paths passed.
  The unsigned CI build does not exercise the real signing path.
- Traced the privacy controls to FullGramExtras and the chat list and profile
  consumers. No device validation of capture transitions has been performed.
- Full source review, dependency audit, clean build, simulator/device tests,
  ARC/concurrency analysis and regression validation remain outstanding.
- Await the macOS compile of the corrected album loop.
  The unsigned CI build does not cover SSH codesigning or real provisioning
  profiles. Test both on a configured signing host.

## 2026-12-01 — defensive review of FullGram changes

Static review and local fixes. Apple compilation and device behavior remain unverified.

| Area | Confirmed defects addressed |
| --- | --- |
| File plugin import | A script was enabled on import. Metadata could replace an existing plugin by ID. Imported metadata could pre-enable background hooks. |
| Plugin backups | Imported descriptors could replace installed scripts by ID. Background hooks could be preset by restored script metadata. Previously exported built-in descriptors would become duplicate plugins when restored with fresh IDs, so new backups omit them and restore skips legacy built-in descriptors. |
| Settings backups | Unknown versions were accepted. A backup could change capture privacy controls, override feature flags, seed watchdog state, enable AI, or change outgoing autoresponder behavior. Plugin private storage and device-local font names were included in exports. Exports in the same minute could overwrite each other. Export could generate a backup exceeding the import limits. Export errors previously gave users no feedback. |
| Archive preview | ZIP signatures inside comments could shadow the end record. Central entries could read beyond the directory. Encrypted entries appeared extractable. Extraction did not verify the local compression method against metadata. RAR4 optional data-size reads could cross the header boundary. RAR5 truncated fields could read across block boundaries. A decompression step making no progress could repeat. A failed write still opened a viewer. |
| Local lyrics | A size check happened after a whole file read. JSON escaping could produce a saved file larger than the reader accepted. Reset reported success after failed deletion. |
| Other | Plugin export reported a URL after failed writes. Overflowing watchdog counters and out-of-range stored autoresponder timestamps could trap on conversion or arithmetic. |

New local checks cover the changed source with the existing CI verifier. The
three Worker auth tests cover the existing cloud auth paths, not these iOS changes.
CI run 46592753573 is for the earlier build fix and does not cover this batch.
