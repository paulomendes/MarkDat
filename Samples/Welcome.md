# Welcome to MarkDat

Write **Markdown** on the left, or type *directly* in the formatted text on the right. Both stay in sync, with `inline code`, ~~mistakes~~ and [links](https://commonmark.org).

![Banner](banner.png)

## Lists

- First item
- Second item with **bold**
  - Nested item
- [ ] A task to do
- [x] A finished task

1. One
2. Two

> Quotes can hold *styled* text
>
> - and lists

## Code

```swift
// Greets someone
func greet(_ name: String) -> String {
    let count = 42
    return "Hello, \(name) \(count)"
}
```

## Table

| Feature | Left | Right |
|:--------|:----:|------:|
| Typing  | yes  | yes   |
| Toolbar | yes  | yes   |

---

A footnote[^1] and H<sub>2</sub>O, press <kbd>Esc</kbd>.

[^1]: Shown at the end.
