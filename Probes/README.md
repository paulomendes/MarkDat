# UI framework probe

The same workload in SwiftUI, AppKit (TextKit 1 and 2) and UIKit (Mac Catalyst): a source pane and a
styled pane, one key typed every 30 ms in the middle of the document, then a 300-step scroll.
Times are main-thread CPU per step, Release build, MacBook Pro (Mac15,10), macOS 26.7.3, 29 Dec 2026.
One run per cell; repeated AppKit runs varied by about 1 ms on the typing median.

| 50 KB document | Key p50 / p95 | Scroll p50 / p95 | Load CPU | Launch | Memory after typing |
|---|---|---|---|---|---|
| SwiftUI `TextEditor` | 618 / 653 ms | 5.6 / 7.7 ms | 643 ms | 278 ms | 48 MB |
| UIKit (Catalyst) | 8.9 / 12.4 ms | 7.5 / 9.1 ms | 234 ms | 427 ms | 51 MB |
| AppKit, TextKit 2 | 11.7 / 15.7 ms | 6.4 / 8.3 ms | 79 ms | 343 ms | 248 MB |
| **AppKit, TextKit 1** | **8.4 / 10.2 ms** | **2.5 / 6.1 ms** | **66 ms** | **288 ms** | 294 MB |

| 1 MB document | Key p50 / p95 | Scroll p50 / p95 | Load CPU | Memory after typing |
|---|---|---|---|---|
| UIKit (Catalyst) | 11.1 / 13.4 ms | 7.7 / 9.1 ms | 448 ms | 83 MB |
| AppKit, TextKit 1 | 14.2 / 16.9 ms | 5.0 / 6.8 ms | 192 ms | 289 MB |

SwiftUI re-diffs the whole attributed document on each key; the probe's own code was 0.17 ms of the 618.
AppKit's extra memory is about 220 MB of system graphics buffers that appear on the first redraws while
typing. The text itself is 40 to 60 MB, in line with Catalyst.

Choice: AppKit with TextKit 1. It ties UIKit on typing at normal sizes, scrolls about three times
faster, opens documents faster, and has native editable tables. UIKit wins on memory and on typing in
a 1 MB file.

Run a scheme such as `AppKitTK1-50`; the app prints one `PROBE` line and quits.

## The finished app

Measured the same way in the real MarkDat window, with both panes, parsing and syntax colors
(`MarkDat Bench 50` and `MarkDat Bench 1024` schemes in `MarkDat.xcodeproj`).

| Document | Key, left p50 / p95 | Key, right p50 / p95 | Scroll p50, left / right | Memory after load | While typing | Idle again |
|---|---|---|---|---|---|---|
| 50 KB | 11.2 / 13.4 ms | 11.2 / 14.8 ms | 4.9 / 5.5 ms | 55 MB | 284 MB | 54 MB |
| 1 MB | 15.8 / 23.3 ms | 16.0 / 23.3 ms | 5.2 / 6.2 ms | 81 MB | 311 MB | 91 MB |

The graphics buffers seen in the probe are temporary: macOS takes them back once typing stops (idle
was measured after scrolling, at least 9 s after the last key).
