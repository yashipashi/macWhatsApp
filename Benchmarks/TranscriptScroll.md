# Transcript scrolling in build 16

The main improvement is the pause when a new page of history arrives. The app starts loading near the top, measures the new rows in short passes and restores the message at the top of the current viewport at commit time. It prepares links at the edges of the new page on a worker queue. Media rows reuse image and playback controls. Nearby thumbnails are limited to three candidates across the next 20 rows.

## Measured costs

The baseline is the build 16 source immediately before this scrolling pass, including the new Messages attachment reader. Three runs per tree used Cascadia Mono Regular at 18 points on the same Apple silicon Mac. The harness forces layout of all visible text in a hidden AppKit window on each step. Each direction has 384 samples. The media workload includes local Messages attachments and WhatsApp photos and video posters. The numbers below are main-thread CPU milliseconds. Lower is better.

| Operation | Median before | Median after | 95th percentile before | 95th percentile after |
| --- | ---: | ---: | ---: | ---: |
| Text toward older messages | 1.32 | 1.64 | 1.82 | 3.09 |
| Text on return | 1.85 | 1.52 | 2.60 | 2.63 |
| Mixed media toward older messages | 1.52 | 1.78 | 3.57 | 3.25 |
| Mixed media on return | 2.29 | 2.04 | 4.98 | 3.74 |
| Visible receipt change, 192 samples | 0.11 | 0.05 | 0.15 | 0.12 |
| Longest slice per 120-row page, 24 pages | 30.28 | 5.14 | 54.30 | 12.98 |

The new version spends more CPU on a typical step toward older messages, especially in text-only conversations. Each of the 1,536 paced scrolling samples in both trees stayed under 8.33 ms of main-thread CPU. The longest slice of 5 out of 24 insertions still exceeded that budget, down from 24. The largest new pause measured 17.24 ms. Median elapsed time until all 120 older rows were available rose from 30.33 to 106.80 ms, including deliberate yields between passes. The app can process input between those passes.

The run loop targets a new input every 8.33 ms and can wake late. Scrolling samples include validation and callbacks. Page peaks measure the largest main-thread CPU interval between harness yields, including the final binding of visible cells. Wall times include scheduling and waiting. This test cannot measure displayed frames, compositor latency, scrolling inertia or network delays.

## Repeat the build 16 measurement

From the project root, run the following command three times per source tree. Supply a source tree as the optional final argument to use that tree with this benchmark. Pool the sample lines by operation and use the midpoint median and nearest-rank 95th percentile. This benchmark uses local synthetic fixtures and does not start the WhatsApp engine.

```sh
MW_SCROLL_CASCADIA18=1 MW_SCROLL_MIXED=1 MW_SCROLL_LAYOUT=1 \
MW_SCROLL_PACED=1 MW_SCROLL_PAGING=1 MW_SCROLL_SAMPLES=1 \
bash Benchmarks/scroll-transcript.sh
```

# Transcript scrolling in build 8

The biggest improvement was in the occasional long pause while scrolling toward older messages. In the original trace, AppKit requested large batches of previously unseen row heights around rows 376 and 274. Build 8 measures ahead in short slices, runs link detection on copies in the background, prepares thumbnails, and waits to create a video player until playback. Unchanged entries keep their measurements. Delivery updates can redraw the glyph without recreating the row.

## Results

macOS 27.2.1, arm64, Apple clang 21.0.0, optimized Objective-C. Both versions ran on the same Mac in alternating order. Each cell shows elapsed milliseconds per operation, with build 7 first and build 8 second. Lower is better.

| Operation | Samples per build | Median | 95th percentile | 99th percentile |
| --- | ---: | ---: | ---: | ---: |
| Text, toward older messages | 384 | 0.592 → 0.639 | 0.991 → 1.129 | 62.097 → 2.696 |
| Text, return trip | 384 | 0.554 → 0.605 | 1.079 → 1.163 | 1.227 → 1.299 |
| Mixed media, toward older messages | 384 | 4.019 → 2.239 | 6.398 → 3.756 | 55.132 → 4.241 |
| Mixed media, return trip | 384 | 3.706 → 1.825 | 7.855 → 3.998 | 8.683 → 4.747 |
| Update one visible receipt | 192 | 1.920 → 0.043 | 2.210 → 0.062 | 2.434 → 0.076 |
| Insert 12 earlier messages | 72 | 23.417 → 7.810 | 28.256 → 10.065 | 42.216 → 17.324 |

Typical text-only steps cost about 0.05 ms more. One build 8 page insertion still took 17.3 ms. Loading larger pages or processing unusual media could take longer.

The first table measures synchronous work. A separate paced pass allowed callbacks between steps, targeting an input every 8.33 ms. The following 95th percentiles measure **main-thread CPU time** per interval, including the run loop, validation and scheduled work. Waiting time and worker-thread CPU are excluded. Each direction has 128 samples per build.

| Direction | Build 7 | Build 8 |
| --- | ---: | ---: |
| Text, older | 3.597 ms | 2.878 ms |
| Text, return | 4.495 ms | 4.713 ms |
| Mixed media, older | 39.597 ms | 4.654 ms |
| Mixed media, return | 39.928 ms | 6.618 ms |

Two build 8 media return intervals exceeded 8.33 ms of main-thread CPU. The run loop can also wake late. The hidden window cannot measure displayed frames, input-to-photon latency, GPU work, network speed, or the time to first playback. The media workload includes embedded posters. In separate tests the system VideoToolbox decoder was unavailable for a local video lacking a poster, so that fallback remains unverified here.

## Reproduce

From the source root, use Xcode Command Line Tools and ffmpeg on PATH. The script generates and deletes its own fixtures. It uses the same benchmark for both trees and runs without an account.

```sh
Benchmarks/scroll-transcript.sh
Benchmarks/scroll-transcript.sh /path/to/build-7/macWhatsApp
MW_SCROLL_SAMPLES=1 Benchmarks/scroll-transcript.sh
MW_SCROLL_PACED=1 MW_SCROLL_SAMPLES=1 Benchmarks/scroll-transcript.sh
# Exercise build 9 or later with a temporary font override in the benchmark process
MW_SCROLL_MENLO18=1 MW_SCROLL_PACED=1 Benchmarks/scroll-transcript.sh
```

The harness uses the production transcript in an 820 × 720 point hidden window containing 480 synthetic messages. The content includes multiline Hebrew and English text, formatting, URLs, emoji, quotations and reactions. The mixed workload adds local photos and videos as well as remote-photo placeholders with embedded JPEG previews. Each step moves three rows and forces visible cell creation. The harness checks the top row and the message bound to every visible cell after each step. After 12 warmup steps in each direction, each run records 128 steps. Text runs additionally measure 64 receipt changes and 24 page insertions.

For the first table, pool the three runs for each build and operation. The sample columns are label, operation, index, thread CPU milliseconds and elapsed milliseconds. Use the midpoint median and nearest-rank percentiles. For the second table use the CPU column from a single paced run. Deliberate waits appear in the paced wall-time column.

After `make test`, run `MW_BENCH_STORE=1 ./build/store-tests` for the message store and `./build/avatar-tests --measure` for isolated sidebar configuration costs. These exclude scrolling and presentation.
