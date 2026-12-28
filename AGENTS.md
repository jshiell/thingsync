# AGENTS.md

## Verify gate

```sh
swift build -c release
swift test
```

Under nono or another nested sandbox, add `--disable-sandbox` to both.

`make verify` runs both; under a sandbox, `make verify SWIFT_FLAGS=--disable-sandbox`.

No linter is configured at this time.
