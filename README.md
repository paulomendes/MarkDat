<p align="center">
  <img src="MarkDat/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" alt="MarkDat icon">
</p>

<h1 align="center">MarkDat</h1>

<p align="center">A fast, native macOS editor for Markdown files.</p>

Write Markdown on the left, or type directly in the formatted text on the right. Both sides are editable and stay in sync.

![MarkDat with the Markdown source on the left and the formatted text on the right](Screenshots/overview.png)

## Features

- **Two editable panes.** Change the source or the formatted text, and the other side follows.
- **Formatting without the syntax.** Use the toolbar or shortcuts for headings, bold, italic, lists, quotes, code, links, images and tables.
- **Tabs that come back.** Open files and unsaved changes are restored the next time you open the app.
- **Images in place.** Drop an image into a document to insert it, with a relative path when it is stored nearby.
- **Native and light.** Built with AppKit, with no web view and no third-party packages.

### Tables and task lists

Edit table cells in the formatted pane, and click a checkbox to complete a task.

![A travel plan with a table and a task list](Screenshots/tables-and-tasks.png)

### Code blocks

Code is colored in the formatted pane for Swift, Python, JavaScript, TypeScript, Go, Rust and other common languages.

![A document with Bash and Swift code blocks](Screenshots/code.png)

The documents in these screenshots are in [`Samples`](Samples).

## Shortcuts

| Action | Shortcut |
|:--|:--|
| Bold, italic, inline code | ⌘B, ⌘I, ⌘E |
| Link, image | ⌘K, ⇧⌘I |
| Heading 1 to 6, paragraph | ⌥⌘1 to ⌥⌘6, ⌥⌘0 |
| Numbered, bulleted, task list | ⇧⌘7, ⇧⌘8, ⇧⌘9 |
| Quote, code block | ⇧⌘. and ⇧⌘C |
| Switch panes | ⌘\\ |
| Last used tab | ⌃⇥ |
| Open a link in the formatted pane | ⌘-click |

## Install

MarkDat runs on macOS 14 or later, on Apple silicon and Intel Macs.

1. Download `MarkDat-0.1.zip` from the [latest release](https://github.com/paulomendes/MarkDat/releases/latest) and open it.
2. Move MarkDat to your Applications folder and open it. macOS stops it the first time, because the app is not notarized by Apple.
3. Open System Settings, go to Privacy & Security, scroll down to Security and click **Open Anyway**. The button is there for about an hour after you try to open the app.

You only do this once. If you would rather not, you can build the app yourself.

## Build it

You need Xcode.

1. Clone the repository and open `MarkDat.xcodeproj`.
2. Choose the **MarkDat Release** scheme and press ⌘R.

The project file is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). You only need XcodeGen if you change `project.yml`, or add or remove source files.

## Performance

MarkDat uses AppKit with TextKit 1 because it had the best balance of typing and scrolling speed in tests against SwiftUI, UIKit and TextKit 2. The measurements are in [`Probes`](Probes/README.md).

## License

MarkDat is available under the [MIT License](LICENSE).
