# Scout

Scout is a local macOS `⌘ + Space` application, folder, and file launcher in [PraxisMechanica/scout](https://github.com/PraxisMechanica/scout). Written in Swift 6 with zero third-party packages, it links only Apple system frameworks (`Accelerate`, `NaturalLanguage`, `CoreServices`, `SwiftUI`, `AppKit`, and `QuickLookUI`) and system `sqlite3`. Scout solves slow, inconsistent, and network-mixed local file searches by maintaining its own local index and deterministic ranking engine. On Apple Silicon (`arm64`), a release build packages into a 1.2 MB signed application bundle, builds with CommandLineTools without Xcode, and executes searches in 0.41 ms across 10,000 indexed items (measured in a release test run).

![Scout fuzzy and typo search](docs/demo-fuzzy.gif)

All three recorded Graphics Interchange Format (GIF) demos in this README run Scout's actual `SearchHUDView` and `SearchEngine` against a disposable, anonymous sample directory created in a temporary folder and deleted on exit. Each recording uses synthetic placeholder files and minimal stub `.app` bundles.

## How Scout Differs from macOS Spotlight and Raycast

The table below compares Scout with [macOS Spotlight](https://support.apple.com/guide/mac-help/find-what-you-need-with-spotlight-mchlp1008/mac) and [Raycast](https://www.raycast.com/) across six operational dimensions.

| Dimension | Scout | [macOS Spotlight](https://support.apple.com/guide/mac-help/find-what-you-need-with-spotlight-mchlp1008/mac) | [Raycast](https://www.raycast.com/) |
| --- | --- | --- | --- |
| Index source | Direct Apple File System (APFS) `getattrlistbulk` crawl with warm-start `FSEvents` catch-up from SQLite `fsevent_id` into Write-Ahead Logging (WAL) storage | Shared macOS metadata daemon (`mds` and `mdworker`) | macOS Spotlight index and extension-specific sources |
| Matching and ranking | Trigram inverted index, fuzzy acronym and typo matching, offline vector similarity, prefix filters, and local frecency | System metadata relevance blended with category and web suggestions | Fuzzy matching across installed commands, extensions, and Spotlight file results |
| Network and accounts | Zero network requests and zero user accounts | Optional web, Siri, and Apple service suggestions | Optional cloud sync, user accounts, and hosted services |
| Scope | Local applications, folders, and files, plus an optional local `SearchSource` protocol | System-wide files, mail, photos, contacts, calculations, and web results | Productivity suite with extensions, clipboard history, window management, snippets, and hosted artificial intelligence (AI) integrations |
| Bundle size | 1.2 MB signed macOS application bundle | Built into macOS | Large desktop application bundle with extension runtime |
| License | MIT | Proprietary (Apple macOS) | Proprietary (free tier and paid plans) |

[macOS Spotlight](https://support.apple.com/guide/mac-help/find-what-you-need-with-spotlight-mchlp1008/mac) handles broad system search through the shared macOS metadata daemon (`mds` and `mdworker`). Because `mds` mixes local files with web suggestions and system categories while scheduling indexing globally, searches in developer directories can stall or miss recently created files. Scout crawls configured roots directly with APFS `getattrlistbulk`, tracks changes incrementally with `FSEvents` (resuming from the last persisted `fsevent_id` on restart to skip full re-crawling), stores its SQLite WAL index locally (`~/Library/Application Support/Scout/index.sqlite3`), and ranks matches deterministically across local applications, folders, and files.

[Raycast](https://www.raycast.com/) is a broad productivity suite offering extensions, cloud accounts, clipboard history, window management, snippets, and hosted AI integrations. Scout focuses strictly on local search and launching. It ships as a 1.2 MB native Swift binary with zero external dependencies and zero network requests, and it exposes a minimal protocol seam (`SearchSource`) for optional local extensions such as file-content search.

## Who Scout Is For

- **Engineers and researchers working across deep local repositories** who want predictable fuzzy acronym, typo, and path matching from a direct local index independent of `mds`.
- **Privacy-conscious macOS users** who want offline semantic matching (`"finances"` locating `Q4_Budget_2025.xlsx`) with zero cloud accounts, zero telemetry, and zero external model downloads.
- **Minimalist macOS users** who want `⌘ + Space` to open a focused native floating search panel for local applications, folders, and files.
- **Swift and macOS developers** who want a compact, readable codebase that they can inspect, sign locally, and extend with custom local search providers.

Choose [macOS Spotlight](https://support.apple.com/guide/mac-help/find-what-you-need-with-spotlight-mchlp1008/mac) if you want built-in email, photo, and web search, or choose [Raycast](https://www.raycast.com/) if you rely on third-party extensions, clipboard management, and window tiling.

## Search Capabilities

Scout combines a trigram inverted index, fuzzy acronym matching, typo tolerance, offline semantic vectors, prefix filters, and keyboard navigation. The opening recording demonstrates acronym matching (`txrt` locating `Tax_Return_2025.pdf`) and typo tolerance (`fierfox` locating `Firefox.app`).

Scout skips hidden dot-directories (such as `.cache` or `.hermes-download-dev`) by default while keeping regular top-level dotfiles (such as `.zshrc`) in the index. Path fallback matching enforces word boundaries so mid-word parent directory substrings do not produce false matches.

### In-HUD Search Tabs (`Tab` / `⇧Tab`)

Press `Tab` or `⇧Tab` inside the Scout heads-up display (HUD) to switch between search providers with zero Accessibility permissions:

- **`Scout`** queries Scout's local SQLite index for applications, folders, and files.
- **`Spotlight`** runs a live `NSMetadataQuery` against macOS's `mds` metadata index to find file contents, Mail messages, and system metadata inside Scout.
- **Installed macOS launchers** appear automatically after `Spotlight` for every detected Spotlight replacement (`Raycast`, `Alfred`, `LaunchBar`, `Monarch`, `Quicksilver`, and `Sol`). Absent launchers stay hidden. Selecting a launcher tab and pressing `↩` copies the current query to the clipboard for `⌘V`, hides Scout, and opens the launcher.

Press `⌘⇧F` at any time to open the current query in Finder Spotlight through `NSWorkspace.showSearchResults`.

### Offline Semantic Vector Search

Scout pairs Apple's built-in `NaturalLanguage` English word embeddings (300 dimensions) with a 64-dimension signed character n-gram projection, padded with 4 zero floats to 368 dimensions for Single Instruction, Multiple Data (SIMD) alignment. It persists `Float16` vectors in SQLite, executes full-corpus cosine similarity through `Accelerate` (`cblas_sgemv`), and combines similarity scores with local frecency (frequency weighted by recency). In the recording below, querying `"finances"` locates `Q4_Budget_2025.xlsx` and related financial documents from local embeddings in the sample index.

![Scout offline semantic search](docs/demo-semantic.gif)

### Prefix Filters and Keyboard Navigation

Prefix filters restrict a query to a single item kind before ranking runs:

- `app:` restricts results to `.app` bundles.
- `dir:` or `folder:` restricts results to folders.
- `file:` restricts results to regular files.

The recording below steps through `app:ter`, `dir:fin`, and `file:arch` inside the sample directory.

![Scout prefix filters](docs/demo-filters.gif)

Use these keyboard shortcuts while Scout is active:

| Shortcut | Action |
| --- | --- |
| `⌘Space` | Toggle Scout when reclaimed from Spotlight |
| `⌥Space` | Toggle Scout using the fallback hotkey |
| `Tab` / `⇧Tab` | Switch search tabs (`Scout`, `Spotlight`, and installed launchers) |
| `↑` / `↓` or `⌃N` / `⌃P` | Move selection |
| `↩` | Open selected item or launch the active external launcher tab |
| `⌘↩` | Reveal selected item in Finder |
| `⌘⇧F` | Open current query in Finder Spotlight |
| `⌥↩` | Copy full path |
| `⌘Y` | Toggle QuickLook preview |
| `⌘1`–`⌘9` | Open result at position 1–9 |
| `⌘,` | Open Settings |
| `Esc` | Close QuickLook or hide Scout |

## Install, Build, and Setup

Scout requires macOS 14 or newer and Apple CommandLineTools (`xcode-select --install`).

### Build from Source

Clone [PraxisMechanica/scout](https://github.com/PraxisMechanica/scout), run the Swift Testing suite, and build and install the application bundle:

```bash
git clone https://github.com/PraxisMechanica/scout.git
cd scout

# Run the Swift Testing suite
./scripts/test.sh
./scripts/test.sh --release

# Build, strip, package, sign, and install to /Applications/Scout.app
./scripts/bundle.sh --install

# Or install per user to ~/Applications/Scout.app
./scripts/bundle.sh --install-user
```

### Persistent Local Signing

Ad-hoc signatures change on every rebuild, causing macOS Transparency, Consent, and Control (TCC) to reset Full Disk Access grants. Create a persistent self-signed `"Scout Local Dev"` certificate once so rebuilds keep the same signing identity and preserve Full Disk Access:

```bash
./scripts/setup-signing.sh --create
./scripts/setup-signing.sh --status
```

### Packaging and Notarization

Build universal `.dmg` and `.zip` artifacts with Developer ID signing, then submit the disk image for Apple notarization. Prebuilt GitHub Release `.dmg` and `.zip` artifacts are ad-hoc signed until Apple Developer ID notarization credentials are configured, so building locally from source avoids macOS Gatekeeper prompts.

```bash
# Build universal .dmg and .zip artifacts
./scripts/bundle.sh --universal --dmg --zip --version 0.1.0

# Submit to Apple notarization, staple, and validate
./scripts/notarize.sh build/Scout-0.1.0-universal.dmg --keychain-profile notary-profile
```

A Homebrew Cask template for release taps is available at [`packaging/homebrew/scout.rb`](packaging/homebrew/scout.rb).

### Replace Spotlight on `⌘ + Space`

Scout leaves macOS Spotlight intact on first launch, opens the search HUD automatically once, and binds `⌥ + Space` immediately:

- Click **Use `⌘Space`** in the HUD banner, or toggle **Replace Spotlight on `⌘ + Space`** in the menu bar item or `⌘,` **Settings**, to reclaim symbolic hotkey `64` from Spotlight.
- **Restore Spotlight when Scout quits** is enabled by default, so quitting Scout restores Spotlight's `⌘ + Space` binding automatically unless you disable that option.
- Disable **Replace Spotlight on `⌘ + Space`** at any time to restore Spotlight immediately while keeping `⌥ + Space` available.

Inspect or update the hotkey binding from the Command-Line Interface (CLI) with the bundled script:

```bash
./scripts/bind-cmd-space.sh --status    # Read-only status check
./scripts/bind-cmd-space.sh --takeover  # Disable Spotlight hotkey 64
./scripts/bind-cmd-space.sh --restore   # Re-enable Spotlight hotkey 64
```

## Extensibility, Recording Demos, and License

### Extensibility

`ScoutCore` separates extraction, embedding, and search behind three `Sendable` protocols so custom local providers plug into `SearchEngine`:

- `DocumentExtractor` extracts weighted terms and raw text from an `IndexedItem` (defaulting to `FilenameDocumentExtractor`).
- `TextEmbedder` converts text or weighted terms to L2-normalized vectors (`HybridWordEmbedder` for 368-dimension filenames and `SentenceEmbedder` wrapping 512-dimension `NLEmbedding.sentenceEmbedding` for prose chunks).
- `SearchSource` defines an asynchronous query provider registered via `SearchEngine.registerSource(_:)`.

[`Examples/FileContentSearchSourceExample.swift`](Examples/FileContentSearchSourceExample.swift) provides a complete, compilable `FileContentSearchSource` implementation using `SentenceEmbedder`, `VectorIndex`, and `MatchSource.fileContent` snippets.

### Recording Demos

Regenerate `docs/demo-fuzzy.gif`, `docs/demo-semantic.gif`, and `docs/demo-filters.gif` from a disposable, anonymous sample directory using Scout's actual `SearchHUDView` and `SearchEngine`:

```bash
./scripts/record-demos.sh
```

### License

Scout is licensed under the [MIT License](LICENSE).
