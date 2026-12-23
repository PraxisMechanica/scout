<div align="center">

<img src="docs/icon.png" width="76" height="76" alt="Scout icon">

<h1>Scout</h1>

<p>A 1.4 MB pure-Swift macOS launcher for local apps, folders, and files.</p>

<p>
  <a href="https://github.com/PraxisMechanica/scout/actions/workflows/ci.yml"><img src="https://github.com/PraxisMechanica/scout/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
</p>

<p>
  macOS 14+ · Swift 6 · Zero Dependencies · MIT
</p>

<p>
  <a href="#install">Install</a> ·
  <a href="#how-scout-differs">Comparison</a> ·
  <a href="#features">Features</a> ·
  <a href="#shortcuts">Shortcuts</a> ·
  <a href="#architecture-and-extensibility">Architecture</a>
</p>

<img src="docs/demo-fuzzy.gif" width="732" alt="Scout fuzzy acronym and typo search"><br>
<sub>Acronym (<code>txrt</code>) and typo (<code>fierfox</code>) matching in Scout's live heads-up display (HUD) against an anonymous sample directory.</sub>

</div>

## How Scout Differs

| Dimension | Scout | [macOS Spotlight](https://support.apple.com/guide/mac-help/find-what-you-need-with-spotlight-mchlp1008/mac) | [Raycast](https://www.raycast.com/) |
| --- | --- | --- | --- |
| Index | Direct disk crawl and FSEvents | Shared `mds` metadata daemon | Spotlight index and extension sources |
| Matching | Trigrams, fuzzy, and offline vectors | Metadata, category, and web relevance | Fuzzy commands, extensions, and files |
| Network | Zero requests or accounts | Optional web and Siri results | Optional sync, accounts, and cloud services |
| Multi-tool tabs | Scout, Spotlight, and installed launchers | Single unified results list | Single list with extension views |
| Scope | Local apps, folders, and files | System files, mail, photos, and web | Productivity suite and extensions |
| Size | 1.4 MB `arm64` app bundle | Built into macOS | Large desktop app and runtime |
| License | MIT | Proprietary (Apple macOS) | Proprietary (free and paid tiers) |

macOS Spotlight relies on the shared macOS metadata daemon (`mds` and `mdworker`), where global scheduling and mixed web suggestions can stall searches in deep developer directories or miss new files. Scout crawls configured roots directly with Apple File System (APFS) `getattrlistbulk`, resumes on restarts via warm-start `FSEvents` (`fsevent_id`), and persists its index in local SQLite Write-Ahead Logging (WAL) storage at `~/Library/Application Support/Scout/index.sqlite3`. In an `arm64` release test run on `b15d7b4`, a warmed hybrid query completed in 0.41 ms across 10,000 synthetic items with vectors enabled.

Raycast pairs a broad productivity suite with hosted artificial intelligence (AI) integrations. Scout stays a single-purpose 1.4 MB `arm64` app bundle with zero third-party packages, zero accounts, and zero network calls, and it exposes a `SearchSource` protocol seam for optional local providers.

### Who Scout Is For

- **Engineers and researchers** working across deep local repositories who want predictable acronym, typo, and path matching independent of `mds`.
- **Privacy-conscious macOS users** who want offline semantic matching with zero cloud accounts, zero telemetry, and zero model downloads.
- **Minimalist macOS users** who want `⌘ + Space` to open a focused native panel for local apps, folders, and files.
- **Swift and macOS developers** who want a compact codebase to inspect, sign locally, and extend with custom providers.

Choose macOS Spotlight for built-in email, photo, and web search, or choose Raycast for third-party extensions and desktop utilities.

## Install

Requires macOS 14 or newer. Building from source requires Apple CommandLineTools (`xcode-select --install`) without Xcode.

**Build from source (`main`):**

```bash
git clone https://github.com/PraxisMechanica/scout.git
cd scout
./scripts/bundle.sh --install
# Or install per user: ./scripts/bundle.sh --install-user
open /Applications/Scout.app
```

**Prebuilt archive:** Download `Scout-<version>-universal.dmg` from the [latest GitHub Release](https://github.com/PraxisMechanica/scout/releases/latest) (universal `arm64` and `x86_64`, with `SHA256SUMS.txt`). Release archives are ad-hoc signed until Apple Developer ID notarization is configured, so building locally from source avoids macOS Gatekeeper prompts.

**Reclaiming `⌘ + Space`:**

- Scout leaves Spotlight intact on first launch, opens the HUD once, and binds `⌥ + Space` immediately.
- Click **Use `⌘Space`** in the HUD banner, or toggle **Replace Spotlight on `⌘ + Space`** in the menu bar item or `⌘,` **Settings**, to reclaim symbolic hotkey `64`.
- **Restore Spotlight when Scout quits** is enabled by default, so quitting Scout restores Spotlight's `⌘ + Space` binding automatically.

<details>
<summary><strong>Persistent local signing</strong> (preserve Full Disk Access across rebuilds)</summary>

Ad-hoc signatures change on every rebuild, causing macOS Transparency, Consent, and Control (TCC) to reset Full Disk Access grants. Create a persistent self-signed `"Scout Local Dev"` certificate once so rebuilds keep the same signing identity:

```bash
./scripts/setup-signing.sh --create
./scripts/setup-signing.sh --status
```

</details>

<details>
<summary><strong>Command-Line Interface (CLI) hotkey script</strong> (<code>bind-cmd-space.sh</code>)</summary>

Inspect or update Spotlight symbolic hotkey `64` from the terminal:

```bash
./scripts/bind-cmd-space.sh --status    # Read-only status check
./scripts/bind-cmd-space.sh --takeover  # Disable Spotlight hotkey 64
./scripts/bind-cmd-space.sh --restore   # Re-enable Spotlight hotkey 64
```

</details>

<details>
<summary><strong>Running tests, automated releases, notarization, and Homebrew Cask</strong></summary>

Each commit pushed to `main` automatically computes the next Semantic Versioning (SemVer) tag with `./scripts/next-semver.sh` (`feat!:` or a `BREAKING CHANGE:` footer bumps major, `feat:` bumps minor, and other commits bump patch), pushes the annotated `vX.Y.Z` tag, and publishes universal release archives. Include `[skip release]` in a commit message to skip tagging for that commit.

```bash
# Run the Swift Testing suite
./scripts/test.sh
./scripts/test.sh --release

# Build universal .dmg and .zip artifacts
./scripts/bundle.sh --universal --dmg --zip --version 0.2.0

# Submit to Apple notarization, staple, and validate
./scripts/notarize.sh build/Scout-0.2.0-universal.dmg --keychain-profile notary-profile
```

A Homebrew Cask template is available at [`packaging/homebrew/scout.rb`](packaging/homebrew/scout.rb).

</details>

## Features

### In-HUD Search Tabs (`Tab` / `⇧Tab`)

- **`Scout`** queries Scout's local SQLite index for apps, folders, and files.
- **`Spotlight`** runs a live `NSMetadataQuery` over `mds` for file contents, Mail messages, and system metadata.
- **Installed launchers** appear automatically for detected Spotlight replacements (`Raycast`, `Alfred`, `LaunchBar`, `Monarch`, `Quicksilver`, and `Sol`); pressing `↩` copies the query to the clipboard, hides Scout, and opens the launcher.

Press `⌘⇧F` at any time to open the current query in Finder Spotlight through `NSWorkspace.showSearchResults` with zero Accessibility permissions.

<p align="center">
  <img src="docs/demo-tabs.gif" width="732" alt="Scout switching tabs to Spotlight content search"><br>
  <sub>Switching from Scout to Spotlight to search file contents for <code>operating budget</code> inside the HUD.</sub>
</p>

### Offline Semantic Vector Search

Scout pairs Apple's built-in `NaturalLanguage` English word embeddings (300 dimensions) with a 64-dimension signed character n-gram projection, padded with 4 zero floats to 368 dimensions for Single Instruction, Multiple Data (SIMD) alignment. It persists `Float16` vectors in SQLite and runs full-corpus cosine similarity through `Accelerate` (`cblas_sgemv`). Similarity scores combine with local frecency (frequency weighted by recency) so frequently used items rank higher.

<p align="center">
  <img src="docs/demo-semantic.gif" width="732" alt="Scout offline semantic vector search"><br>
  <sub>Querying <code>finances</code> locates <code>Q4_Budget_2025.xlsx</code> and related documents using offline local embeddings.</sub>
</p>

### Prefix Filters and Index Hygiene

Prefix filters restrict a query to one item kind before ranking runs: `app:` matches `.app` bundles, `dir:` or `folder:` matches folders, and `file:` matches regular files. By default, Scout skips hidden dot-directories (such as `.cache` and `.venv`), retains regular dotfiles (such as `.zshrc`), and enforces word boundaries on path matches to prevent mid-word parent-directory noise.

<p align="center">
  <img src="docs/demo-filters.gif" width="732" alt="Scout prefix filters"><br>
  <sub>Stepping through <code>app:ter</code>, <code>dir:fin</code>, and <code>file:arch</code> in the disposable sample directory.</sub>
</p>

## Shortcuts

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

## Architecture and Extensibility

```mermaid
flowchart LR
    Panel["SearchPanel (NSPanel) + SearchHUDView"] -->|Scout tab| Engine["SearchEngine"]
    Panel -->|Spotlight tab| Spotlight["SpotlightSearchSource (NSMetadataQuery)"]
    Panel -->|Installed launcher tabs| External["ExternalLauncherHelper"]
    Engine --> Lexical["TrigramIndex + FuzzyMatcher"]
    Engine --> Vector["Accelerate VectorIndex"]
    Engine --> Store["SQLite WAL + Frecency"]
    Engine --> Sources["Registered SearchSource Providers"]
    Sources -.-> Content["FileContentSearchSource (Example)"]
```

`ScoutCore` separates extraction, embedding, and search behind three `Sendable` protocols so custom local providers plug into `SearchEngine`:

- `DocumentExtractor` extracts weighted terms and raw text from an `IndexedItem` (defaulting to `FilenameDocumentExtractor`).
- `TextEmbedder` converts text or weighted terms to L2-normalized vectors (`HybridWordEmbedder` for 368-dimension filenames and `SentenceEmbedder` wrapping 512-dimension `NLEmbedding.sentenceEmbedding` for prose chunks).
- `SearchSource` defines an asynchronous query provider registered with `SearchEngine.registerSource(_:)`.

[`Examples/FileContentSearchSourceExample.swift`](Examples/FileContentSearchSourceExample.swift) provides a compilable `FileContentSearchSource` built on `SentenceEmbedder`, `VectorIndex`, and `MatchSource.fileContent` snippets.

<details>
<summary><strong>Re-recording anonymous demos</strong></summary>

Regenerate all four Graphics Interchange Format (GIF) demos (`docs/demo-fuzzy.gif`, `docs/demo-tabs.gif`, `docs/demo-semantic.gif`, and `docs/demo-filters.gif`) from a disposable, anonymous sample directory with Scout's live `SearchHUDView` and `SearchEngine`:

```bash
./scripts/record-demos.sh
```

</details>

## License

Scout is licensed under the [MIT License](LICENSE).
