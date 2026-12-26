# AppKit and ZapFast’s egui dependency

On this Mac, the egui implementation consumed less main-thread CPU time for both synthetic scrolling tasks. Both implementations used a fraction of a millisecond for a typical single-row advance. This comparison only measures offscreen list layout and text sizing.

## Reproduce

After building the pinned debug dependencies with `make check-live`, run `./Benchmarks/compare-cpu.sh` from the project root. The script uses the compiled egui Rust library directly, invokes Clang and rustc, and aggregates the samples with Python 3. It requires the same compiler version used to build egui. Use the `RUSTUP_TOOLCHAIN` environment variable if your toolchain differs from the stable alias. The script does not run Cargo, open a visible window or access a WhatsApp account.

## Results

macOS 27.2.1, arm64, Apple Clang 21.0.0 and Rust 1.100.1. The Rust harness used the actual [ZapFast fork of egui 0.38.0](https://github.com/crmne/egui/tree/2df0f7e8e0ceaf0437986a3a7f4f2a8fc8dcefd2) from the development build, whose Cargo manifest sets dependency optimization to level 2. Harness flags were `clang -O2` and `rustc -O`. Runs 1–3 took place while a separate build was running. Before run 3 the AppKit validation switched from assertions to explicit error exits outside the timed interval. Runs 4–6 took place after the release build finished, with the same code as run 3. Use the last three for a comparison under lighter load.

Every timing is in **microseconds of main-thread CPU per scroll step**. Lower is better.

| Rows advanced | Run | AppKit median | AppKit p95 | egui median | egui p95 |
| --- | --- | ---: | ---: | ---: | ---: |
| 1 | 1 | 191.25 | 259.67 | 26.12 | 49.42 |
| 1 | 2 | 215.46 | 419.25 | 28.08 | 34.17 |
| 1 | 3 | 245.02 | 564.58 | 33.54 | 74.29 |
| 1 | 4 | 136.00 | 161.17 | 20.79 | 24.58 |
| 1 | 5 | 135.88 | 143.38 | 20.54 | 22.17 |
| 1 | 6 | 135.69 | 143.25 | 20.50 | 21.33 |
| 11 | 1 | 886.46 | 996.92 | 174.71 | 209.04 |
| 11 | 2 | 904.02 | 1427.96 | 190.54 | 286.96 |
| 11 | 3 | 1154.33 | 2032.62 | 214.48 | 399.88 |
| 11 | 4 | 634.96 | 698.00 | 131.83 | 144.21 |
| 11 | 5 | 626.35 | 658.00 | 124.29 | 131.79 |
| 11 | 6 | 626.02 | 654.79 | 124.50 | 134.88 |

## What was measured

- Each harness prepared the same 10,000 short English chat names and previews. The viewport was 340 × 660 points. Eleven rows fit at 60 points each. Each step measured 22 single-line labels using 14- and 13-point fonts.
- Each run used two processes per toolkit in AppKit, egui, egui, AppKit order. Each process performed 48 untimed warm-up steps and 300 measured steps per scenario. The script pools 600 observations per toolkit and scenario and reports the median and nearest-rank 95th percentile.
- Both call the same C timer using `CLOCK_THREAD_CPUTIME_ID`. It excludes time waiting for CPU scheduling and work on other threads. The advance is programmatic, with a check of the expected first row and visible count.
- AppKit scrolls an offscreen `NSScrollView` with an `NSTableView` and reusable cells. It lays out the view, retrieves each visible cell and requests the two labels’ intrinsic sizes. egui runs a UI pass with `ScrollArea::show_rows`, allocates visible row rectangles and lays out two text galleys per visible row. An extra edge row offered by egui is skipped.

## Limits

The text engines, default fonts, caching, accessibility work and view lifetimes differ. Asking for intrinsic sizes on every visible row is a specific test workload. The production AppKit sidebar uses fixed frames for some labels, adds badges and avatars, and has different row heights. Production ZapFast adds its own text and emoji handling. This test excludes display presentation, GPU submission, compositing, network traffic, image handling and live input. Its CPU times do not establish frame rate, battery use or which complete app feels faster. Compare with the separate sidebar benchmark only after accounting for its different workload, time source and unit.
