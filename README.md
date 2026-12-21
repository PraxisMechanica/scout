# Scout

A native macOS `⌘ + Space` launcher built in pure Swift — zero external dependencies, instant fuzzy + offline semantic search, and no Xcode required.

![Scout demo](docs/demo.gif)

## Highlights

- **Tiny native footprint** — 1.2 MB native Swift app (macOS 14+, Swift 6, CommandLineTools only).
- **Zero external dependencies** — only Apple frameworks (`Accelerate`, `NaturalLanguage`, `CoreServices`, `SwiftUI`, `AppKit`, `QuickLookUI`) and system `sqlite3`.
- **Sub-millisecond hybrid search** — 0.4 ms / 10k query latency combining a trigram inverted index, DP fuzzy matching, typo tolerance, and prefix filtering.
- **Fast native indexing** — APFS `getattrlistbulk` crawler paired with incremental `FSEvents` live watching.
- **Offline semantic vectors** — 368-dim `HybridWordEmbedder` (300-dim `NLEmbedding` English word vectors + 64-dim signed character n-gram projection, padded for SIMD alignment) searched via `Accelerate` (`cblas_sgemv`).
- **Local frecency ranking** — SQLite WAL persistence (`~/Library/Application Support/Scout/index.sqlite3`) with in-memory frecency boosts.
- **Privacy-first** — runs 100% locally with no network calls or telemetry.

## Install & Build from Source

Requires macOS 14+ and Apple CommandLineTools (`xcode-select --install`).

```bash
# Run the Swift Testing suite
./scripts/test.sh
./scripts/test.sh --release

# Build, strip, package, sign, and install to /Applications/Scout.app
./scripts/bundle.sh --install

# Or install per-user to ~/Applications/Scout.app
./scripts/bundle.sh --install-user
```

### Persistent Local Signing (Recommended)

Ad-hoc signatures change on every rebuild, which resets macOS Full Disk Access (TCC). Create a persistent self-signed `"Scout Local Dev"` certificate once so rebuilds preserve permissions:

```bash
./scripts/setup-signing.sh --create
./scripts/setup-signing.sh --status
```

### Packaging & Notarization

```bash
# Build a universal DMG/ZIP with Developer ID signing
./scripts/bundle.sh --universal --dmg --zip --version 0.1.0

# Submit to Apple notarization, staple, and validate
./scripts/notarize.sh build/Scout-0.1.0-universal.dmg --keychain-profile notary-profile
```

A Homebrew Cask template is included at [`packaging/homebrew/scout.rb`](packaging/homebrew/scout.rb).

## `⌘ + Space` Takeover

Scout includes an automatic, persisted setting to reclaim `⌘ + Space` from Spotlight (symbolic hotkey `64`):

- Toggle **Replace Spotlight on `⌘ + Space`** in the menu-bar item or `⌘,` **Settings**.
- Turning it off (or quitting with **Restore Spotlight when Scout quits** enabled) immediately restores Spotlight's binding.
- `⌥ + Space` works as an optional fallback hotkey.

You can also inspect or switch the binding from the CLI:

```bash
./scripts/bind-cmd-space.sh --status    # read-only check
./scripts/bind-cmd-space.sh --takeover  # disable Spotlight hotkey 64
./scripts/bind-cmd-space.sh --restore   # re-enable Spotlight hotkey 64
```

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘Space` | Toggle Scout (when reclaimed from Spotlight) |
| `⌥Space` | Toggle Scout (fallback) |
| `↑` / `↓` or `⌃N` / `⌃P` | Move selection |
| `↩` | Open selected item |
| `⌘↩` | Reveal selected item in Finder |
| `⌥↩` | Copy full path |
| `⌘Y` | Toggle QuickLook preview |
| `⌘1`–`⌘9` | Open result at position 1–9 |
| `⌘,` | Open Settings |
| `Esc` | Close QuickLook or hide Scout |

## Prefix Filters

- `app:` — applications only (`.app` bundles)
- `dir:` or `folder:` — folders only
- `file:` — files only

## Extensibility

`ScoutCore` separates extraction, embedding, and search behind three `Sendable` protocols so custom sources (such as file-content search) plug directly into `SearchEngine` without changing the ranker or HUD:

- `DocumentExtractor` — extracts weighted terms and raw text from an `IndexedItem` (defaults to `FilenameDocumentExtractor`).
- `TextEmbedder` — maps text or weighted terms to L2-normalized vectors (`HybridWordEmbedder` for 368-dim filenames; `SentenceEmbedder` wrapping 512-dim `NLEmbedding.sentenceEmbedding` for prose chunks).
- `SearchSource` — async query provider registered via `SearchEngine.registerSource(_:)`.

See [`Examples/FileContentSearchSourceExample.swift`](Examples/FileContentSearchSourceExample.swift) for a complete, compilable `FileContentSearchSource` implementation using `SentenceEmbedder`, `VectorIndex`, and `MatchSource.fileContent` snippets.

## Demo GIF

Regenerate [`docs/demo.gif`](docs/demo.gif) from real `ScoutCore` `SearchEngine` execution:

```bash
./scripts/generate-demo-gif.sh
```

## License

Licensed under the [MIT License](LICENSE).
