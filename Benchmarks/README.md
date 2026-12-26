# Sidebar benchmark

A 10,000-chat sidebar favored AppKit on this Mac. Both test harnesses use optimized Swift to compare the UI frameworks with the same language. The app uses Objective-C and AppKit. The measurements cover these two implementations, with no claim that one toolkit wins every workload.

Run `./run.sh` from this directory on a Mac with Xcode, in a GUI login session. The script uses temporary build files and synthetic data. It never opens a visible window.

## Reference run

macOS 27.2.1 (26B131), arm64, Xcode 27.2, Apple Swift 6.4.2 with `-O`. Times in milliseconds. Lower is faster.

| Operation | AppKit NSTableView median | p95 | SwiftUI List median | p95 |
| --- | ---: | ---: | ---: | ---: |
| Mount 10,000 chats | 4.239 | 4.784 | 13.187 | 14.090 |
| Show 2,000 results | 4.086 | 4.662 | 15.009 | 15.450 |
| Restore all chats | 4.101 | 4.860 | 14.993 | 15.710 |

We alternate the order of the frameworks, warm up each five times and retain 31 samples per operation. The 340 × 660 point viewport holds two one-line labels per 60-point row. Each trial installs a fresh hierarchy in an offscreen window. AppKit reuses cells with manually positioned labels. SwiftUI uses stable integer IDs and one view per chat. Each update replaces the data set via reloadData or a new hosting view root value. Timing includes synchronous layout and a Core Animation transaction flush. After each operation the test checks that the expected first nine rows were requested, so a deferred update cannot be counted as a fast result.

Search computation, image loading, initial process startup, end-to-end display latency, scrolling smoothness, memory, and messaging are outside this test. SwiftUI List emitted a reentrant NSTableView delegate warning in this OS build, including when tested in isolation. That diagnostic could affect its times. Re-run before making decisions on another OS.

Further reading includes [Apple's NSTableView documentation](https://developer.apple.com/documentation/appkit/nstableview), [List documentation](https://developer.apple.com/documentation/swiftui/list) and the [WWDC23 section on list identity](https://developer.apple.com/videos/play/wwdc2023/10160/?time=804).

## Direct egui comparison

In three runs after the release build finished, the [local scrolling test](ScrollCPU.md) measured median main-thread CPU times of 20.5–20.8 µs for egui and 135.7–136.0 µs for AppKit per one-row scroll. That is evidence for egui on this particular layout task. Both are a fraction of a millisecond. This is a different workload from mounting a sidebar or presenting a rendered frame.

## What the external egui data says

A [September 2026 community test](https://github.com/zed-industries/zed/discussions/63832) used an M4 Max, a 144 Hz display, 100,000 synthetic rows, 600 scroll steps and 15 launches per toolkit. Median scrolling was close. AppKit reached ready sooner and had lower frame times through the 99th percentile. The egui run had a lower single worst frame, slightly lower peak memory, and lower combined CPU time.

| Metric | AppKit | egui with wgpu |
| --- | ---: | ---: |
| Median ready time | 194.3 ms | 233.6 ms |
| Median scroll frame | 6.95 ms | 7.03 ms |
| 95th percentile | 7.15 ms | 11.30 ms |
| 99th percentile | 7.87 ms | 11.68 ms |
| Worst observed frame | 13.88 ms | 12.67 ms |
| Peak resident memory | 124.3 MiB | 121.7 MiB |
| User + system CPU time | 2.24 s | 1.75 s |

This is one independent report. [ZapFast’s manifest](https://github.com/crmne/zapfast/blob/5898fb895b849b1c32a4c70f392da42453eb0e40/Cargo.toml) selects glow. The renderer, data, view hierarchy and refresh patterns can all affect results. Neither test establishes that this client runs faster than ZapFast.

AppKit was chosen for the Objective-C requirement, the local list results, and the consistency of scroll timing in the external sample. The client uses reusable NSTableView cells, cached sorted chat lists and text layout, and one serial background queue per Rust account. For an app-level comparison, use the same Mac and equivalent local histories, measure cold launch separately from sync, and compare scrolling, input latency, idle CPU, memory and power using Instruments.
