# Tea timer

A tiny command line timer. Give it a tea and it tells you when to take the leaves out.

## Usage

```bash
# Three minutes for green tea
tea green --minutes 3
```

## How it works

Each tea has a `name` and the `minutes` it needs:

```swift
struct Tea {
    let name: String
    let minutes: Int

    // Black tea can wait a little longer
    static let black = Tea(name: "Black", minutes: 4)

    func steep() async throws {
        try await Task.sleep(for: .seconds(minutes * 60))
        print("\(name) tea is ready")
    }
}
```

## Next

- Add a **sound** when the time is up
- Remember the *last tea* used
- Read more about [steeping times](https://example.com)
