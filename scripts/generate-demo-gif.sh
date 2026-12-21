#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_GIF="${1:-$REPO_ROOT/docs/demo.gif}"
KEYFRAME_DIR="${DEMO_KEYFRAME_DIR:-}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/scout-demo-gif.XXXXXX")"
cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

MODULE_DIR="$REPO_ROOT/.build/release/Modules"
OBJ_DIR="$REPO_ROOT/.build/release/ScoutCore.build"

if [[ ! -f "$MODULE_DIR/ScoutCore.swiftmodule" || ! -d "$OBJ_DIR" ]]; then
    echo "Building ScoutCore in release mode..." >&2
    (cd "$REPO_ROOT" && swift build -c release --target ScoutCore)
fi

OBJECT_FILES=()
while IFS= read -r obj; do
    OBJECT_FILES+=("$obj")
done < <(find "$OBJ_DIR" -maxdepth 1 -name '*.o' | sort)

if [[ ${#OBJECT_FILES[@]} -eq 0 ]]; then
    echo "Error: No ScoutCore object files found in $OBJ_DIR" >&2
    exit 1
fi

SWIFT_SRC="$WORK_DIR/generate_demo.swift"
BIN_PATH="$WORK_DIR/generate_demo"

cat <<'SWIFT_EOF' > "$SWIFT_SRC"
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScoutCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Demo Configuration

private let logicalWidth: CGFloat = 760
private let logicalHeight: CGFloat = 440
private let renderScale: CGFloat = 2.0
private let hudWidth: CGFloat = 660
private let maxVisibleRows = 5
private let syntheticHome = "/DemoHome"

private struct DemoFrame {
    let query: String
    let duration: Double
    let showCursor: Bool
    let keyframeName: String?
}

private let timeline: [DemoFrame] = [
    // Beat 0: clean empty HUD
    DemoFrame(query: "", duration: 0.55, showCursor: true, keyframeName: nil),

    // Beat 1: fuzzy acronym typing -> TaxReturn_2025.pdf
    DemoFrame(query: "t", duration: 0.14, showCursor: true, keyframeName: nil),
    DemoFrame(query: "tx", duration: 0.14, showCursor: true, keyframeName: nil),
    DemoFrame(query: "txr", duration: 0.14, showCursor: true, keyframeName: nil),
    DemoFrame(query: "txrt", duration: 1.60, showCursor: false, keyframeName: "demo-frame-fuzzy.png"),

    // Brief reset
    DemoFrame(query: "", duration: 0.30, showCursor: true, keyframeName: nil),

    // Beat 2: typo tolerance typing -> Firefox
    DemoFrame(query: "f", duration: 0.10, showCursor: true, keyframeName: nil),
    DemoFrame(query: "fi", duration: 0.10, showCursor: true, keyframeName: nil),
    DemoFrame(query: "fie", duration: 0.10, showCursor: true, keyframeName: nil),
    DemoFrame(query: "fier", duration: 0.10, showCursor: true, keyframeName: nil),
    DemoFrame(query: "fierf", duration: 0.10, showCursor: true, keyframeName: nil),
    DemoFrame(query: "fierfo", duration: 0.10, showCursor: true, keyframeName: nil),
    DemoFrame(query: "fierfox", duration: 1.40, showCursor: false, keyframeName: "demo-frame-typo.png"),

    // Brief reset
    DemoFrame(query: "", duration: 0.30, showCursor: true, keyframeName: nil),

    // Beat 3: offline semantic vector typing -> Q4_Budget_2025.xlsx & Expenses_Q3_2025.csv
    DemoFrame(query: "fin", duration: 0.11, showCursor: true, keyframeName: nil),
    DemoFrame(query: "fina", duration: 0.11, showCursor: true, keyframeName: nil),
    DemoFrame(query: "finan", duration: 0.11, showCursor: true, keyframeName: nil),
    DemoFrame(query: "financ", duration: 0.11, showCursor: true, keyframeName: nil),
    DemoFrame(query: "finance", duration: 0.11, showCursor: true, keyframeName: nil),
    DemoFrame(query: "finances", duration: 2.20, showCursor: false, keyframeName: "demo-frame-semantic.png"),
]

private func sampleCorpus() -> [IndexedItem] {
    [
        // Applications
        IndexedItem(path: "/Applications/Safari.app", name: "Safari", kind: .application, modifiedAt: 1_765_000_000, size: 0),
        IndexedItem(path: "/System/Applications/Utilities/Terminal.app", name: "Terminal", kind: .application, modifiedAt: 1_764_900_000, size: 0),
        IndexedItem(path: "/Applications/Firefox.app", name: "Firefox", kind: .application, modifiedAt: 1_764_850_000, size: 0),
        IndexedItem(path: "/Applications/Ghostty.app", name: "Ghostty", kind: .application, modifiedAt: 1_764_800_000, size: 0),
        IndexedItem(path: "/System/Applications/Calendar.app", name: "Calendar", kind: .application, modifiedAt: 1_764_700_000, size: 0),
        IndexedItem(path: "/System/Applications/Notes.app", name: "Notes", kind: .application, modifiedAt: 1_764_650_000, size: 0),
        IndexedItem(path: "/System/Applications/Utilities/Activity Monitor.app", name: "Activity Monitor", kind: .application, modifiedAt: 1_764_600_000, size: 0),
        IndexedItem(path: "/System/Applications/System Settings.app", name: "System Settings", kind: .application, modifiedAt: 1_764_550_000, size: 0),

        // Files
        IndexedItem(path: "\(syntheticHome)/Documents/Finance/Q4_Budget_2025.xlsx", kind: .file, modifiedAt: 1_765_200_000, size: 84_200),
        IndexedItem(path: "\(syntheticHome)/Documents/Finance/Expenses_Q3_2025.csv", kind: .file, modifiedAt: 1_765_100_000, size: 19_450),
        IndexedItem(path: "\(syntheticHome)/Documents/Taxes/TaxReturn_2025.pdf", kind: .file, modifiedAt: 1_765_050_000, size: 612_000),
        IndexedItem(path: "\(syntheticHome)/Code/scout/Architecture_Notes.md", kind: .file, modifiedAt: 1_765_010_000, size: 14_800),
        IndexedItem(path: "\(syntheticHome)/Documents/Billing/Quarterly_Invoice_Oct.pdf", kind: .file, modifiedAt: 1_764_950_000, size: 142_300),
        IndexedItem(path: "\(syntheticHome)/Documents/Personal/Passport_Scan.pdf", kind: .file, modifiedAt: 1_764_750_000, size: 1_120_000),
        IndexedItem(path: "\(syntheticHome)/Downloads/Flight_Receipt_SFO.pdf", kind: .file, modifiedAt: 1_764_680_000, size: 96_500),
        IndexedItem(path: "\(syntheticHome)/Code/scout/README.md", kind: .file, modifiedAt: 1_764_640_000, size: 6_200),
        IndexedItem(path: "\(syntheticHome)/Documents/Notes/Sprint_Roadmap_2026.md", kind: .file, modifiedAt: 1_764_500_000, size: 8_400),
        IndexedItem(path: "\(syntheticHome)/Documents/Legal/Office_Lease_Renewal.pdf", kind: .file, modifiedAt: 1_764_400_000, size: 380_000),

        // Folders
        IndexedItem(path: "\(syntheticHome)/Documents/Finance", kind: .folder, modifiedAt: 1_765_200_000, size: 0),
        IndexedItem(path: "\(syntheticHome)/Code/scout", kind: .folder, modifiedAt: 1_765_010_000, size: 0),
    ]
}

private func displayParentPath(for path: String) -> String {
    let parent = (path as NSString).deletingLastPathComponent
    if parent == syntheticHome {
        return "~"
    }
    if parent.hasPrefix(syntheticHome + "/") {
        return "~" + parent.dropFirst(syntheticHome.count)
    }
    return parent.isEmpty ? "/" : parent
}

// MARK: - SwiftUI HUD Renderer

private struct DemoIconBadge: View {
    let item: IndexedItem

    private var spec: (symbol: String, start: Color, end: Color) {
        if item.kind == .folder {
            return ("folder.fill", Color(red: 0.25, green: 0.65, blue: 0.98), Color(red: 0.12, green: 0.46, blue: 0.86))
        }
        if item.kind == .application {
            switch item.name {
            case "Safari":
                return ("safari.fill", Color(red: 0.22, green: 0.68, blue: 1.0), Color(red: 0.10, green: 0.42, blue: 0.92))
            case "Firefox":
                return ("flame.fill", Color(red: 1.0, green: 0.50, blue: 0.18), Color(red: 0.88, green: 0.23, blue: 0.28))
            case "Terminal":
                return ("terminal.fill", Color(red: 0.23, green: 0.26, blue: 0.32), Color(red: 0.12, green: 0.14, blue: 0.18))
            case "Ghostty":
                return ("chevron.left.forwardslash.chevron.right", Color(red: 0.30, green: 0.34, blue: 0.52), Color(red: 0.16, green: 0.18, blue: 0.30))
            case "Calendar":
                return ("calendar", Color(red: 0.95, green: 0.32, blue: 0.30), Color(red: 0.78, green: 0.18, blue: 0.20))
            case "Notes":
                return ("note.text", Color(red: 0.99, green: 0.78, blue: 0.24), Color(red: 0.90, green: 0.58, blue: 0.10))
            case "Activity Monitor":
                return ("waveform.path.ecg", Color(red: 0.18, green: 0.76, blue: 0.46), Color(red: 0.08, green: 0.50, blue: 0.32))
            case "System Settings":
                return ("gearshape.fill", Color(red: 0.56, green: 0.60, blue: 0.66), Color(red: 0.34, green: 0.37, blue: 0.43))
            default:
                return ("app.fill", Color(red: 0.35, green: 0.55, blue: 0.92), Color(red: 0.20, green: 0.36, blue: 0.76))
            }
        }
        switch item.ext {
        case "pdf":
            return ("doc.richtext.fill", Color(red: 0.94, green: 0.36, blue: 0.34), Color(red: 0.74, green: 0.18, blue: 0.22))
        case "xlsx", "csv":
            return ("tablecells.fill", Color(red: 0.18, green: 0.76, blue: 0.48), Color(red: 0.09, green: 0.52, blue: 0.32))
        case "md":
            return ("doc.text.fill", Color(red: 0.42, green: 0.56, blue: 0.98), Color(red: 0.24, green: 0.35, blue: 0.80))
        default:
            return ("doc.fill", Color(red: 0.50, green: 0.55, blue: 0.64), Color(red: 0.32, green: 0.36, blue: 0.44))
        }
    }

    var body: some View {
        let s = spec
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [s.start, s.end], startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75)
            Image(systemName: s.symbol)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 28, height: 28)
    }
}

private struct DemoFrameView: View {
    let query: String
    let showCursor: Bool
    let matches: [SearchMatch]
    let elapsedMs: Double
    let totalIndexed: Int

    private let accent = Color(red: 0.34, green: 0.78, blue: 1.0)

    var body: some View {
        ZStack {
            backdrop
            hudCard
                .offset(y: -2)
        }
        .frame(width: logicalWidth, height: logicalHeight)
        .environment(\.colorScheme, .dark)
    }

    private var backdrop: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.055, green: 0.072, blue: 0.115),
                    Color(red: 0.075, green: 0.095, blue: 0.155),
                    Color(red: 0.045, green: 0.062, blue: 0.105),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 0.16, green: 0.30, blue: 0.62).opacity(0.42), .clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 420
            )
            RadialGradient(
                colors: [Color(red: 0.08, green: 0.44, blue: 0.56).opacity(0.32), .clear],
                center: .bottomTrailing,
                startRadius: 10,
                endRadius: 380
            )
        }
    }

    private var hudCard: some View {
        VStack(spacing: 0) {
            searchBar

            if !matches.isEmpty {
                hairline
                resultsList
            } else if !query.isEmpty {
                hairline
                Text("No matching files or apps")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.50))
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
            }

            hairline
            footerBar
        }
        .frame(width: hudWidth)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.115, green: 0.130, blue: 0.165).opacity(0.95),
                            Color(red: 0.090, green: 0.104, blue: 0.136).opacity(0.96),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.20), Color.white.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: Color.black.opacity(0.55), radius: 28, x: 0, y: 14)
        .shadow(color: Color.black.opacity(0.35), radius: 6, x: 0, y: 3)
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.55))

            HStack(spacing: 1.5) {
                if query.isEmpty {
                    if showCursor {
                        cursorBar
                    }
                    Text("Search apps & files...  (app: · dir: · file:)")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.34))
                } else {
                    Text(query)
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.96))
                    if showCursor {
                        cursorBar
                    }
                }
                Spacer(minLength: 0)
            }

            Text("\(totalIndexed)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.60))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    private var cursorBar: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(accent)
            .frame(width: 2, height: 22)
    }

    private var resultsList: some View {
        VStack(spacing: 2) {
            ForEach(Array(matches.prefix(maxVisibleRows).enumerated()), id: \.offset) { index, match in
                resultRow(match: match, index: index, isSelected: index == 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func resultRow(match: SearchMatch, index: Int, isSelected: Bool) -> some View {
        HStack(spacing: 11) {
            DemoIconBadge(item: match.item)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(highlightedName(match.item.name, ranges: match.matchedRanges))
                    .lineLimit(1)
                Text(displayParentPath(for: match.item.path))
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.46))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 7) {
                if match.matchSource == .semanticFilename {
                    Text("semantic")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(accent.opacity(0.16)))
                        .overlay(Capsule().strokeBorder(accent.opacity(0.32), lineWidth: 0.75))
                } else if match.matchSource == .fileContent {
                    Text("content")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                }

                Text("⌘\(index + 1)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(isSelected ? 0.62 : 0.34))
                    .frame(minWidth: 22, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? accent.opacity(0.18) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? accent.opacity(0.32) : Color.clear, lineWidth: 0.75)
        )
    }

    private func highlightedName(_ name: String, ranges: [MatchedRange]) -> AttributedString {
        let chars = Array(name)
        guard !chars.isEmpty else { return AttributedString() }

        var isHighlighted = Array(repeating: false, count: chars.count)
        for range in ranges {
            let lower = max(0, min(chars.count, range.lowerBound))
            let upper = max(lower, min(chars.count, range.upperBound))
            if lower < upper {
                for idx in lower..<upper {
                    isHighlighted[idx] = true
                }
            }
        }

        var result = AttributedString()
        var index = 0
        while index < chars.count {
            let flag = isHighlighted[index]
            var end = index + 1
            while end < chars.count && isHighlighted[end] == flag {
                end += 1
            }
            var segment = AttributedString(String(chars[index..<end]))
            segment.font = .system(size: 13.5, weight: flag ? .bold : .regular)
            segment.foregroundColor = flag ? accent : Color.white.opacity(0.94)
            result.append(segment)
            index = end
        }
        return result
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Text("↩ Open  ·  ⌘↩ Finder  ·  ⌥↩ Copy  ·  ⌘Y QuickLook")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.42))
                .lineLimit(1)

            Spacer(minLength: 8)

            if query.isEmpty {
                Text("Indexed \(totalIndexed)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.42))
            } else {
                let hitLabel = matches.count == 1 ? "1 hit" : "\(matches.count) hits"
                let latencyLabel = elapsedMs < 1.0
                    ? String(format: "%.2f ms", elapsedMs)
                    : String(format: "%.1f ms", elapsedMs)
                Text("\(hitLabel) · \(latencyLabel)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.56))
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 30)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 1)
    }
}

// MARK: - Image Utilities

@MainActor
private func renderFrame(_ view: DemoFrameView) -> CGImage? {
    let renderer = ImageRenderer(content: view)
    renderer.scale = renderScale
    guard let hiRes = renderer.cgImage else { return nil }

    let outWidth = Int(logicalWidth)
    let outHeight = Int(logicalHeight)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: outWidth,
        height: outHeight,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }
    ctx.interpolationQuality = .high
    ctx.draw(hiRes, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
    return ctx.makeImage()
}

private func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw NSError(domain: "DemoGIF", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "DemoGIF", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG"])
    }
}

// MARK: - Entry Point

@main
struct DemoGIFGenerator {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 2 else {
            fputs("Usage: generate_demo <output.gif> [keyframe-dir]\n", stderr)
            exit(1)
        }

        let outputURL = URL(fileURLWithPath: args[1])
        let keyframeDir: URL? = (args.count >= 3 && !args[2].isEmpty)
            ? URL(fileURLWithPath: args[2], isDirectory: true)
            : nil

        let fm = FileManager.default
        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let keyframeDir {
            try fm.createDirectory(at: keyframeDir, withIntermediateDirectories: true)
        }

        let tempDB = fm.temporaryDirectory
            .appendingPathComponent("scout-demo-\(UUID().uuidString).sqlite3")
        defer {
            try? fm.removeItem(at: tempDB)
            try? fm.removeItem(atPath: tempDB.path + "-wal")
            try? fm.removeItem(atPath: tempDB.path + "-shm")
        }

        let config = SearchConfig(
            roots: [],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: tempDB.path,
            maxDepth: 4,
            maxIndexedItems: 1000,
            enableVectorSearch: true
        )

        let engine = try SearchEngine(config: config)
        let corpus = sampleCorpus()
        try engine.indexItemsImmediately(corpus, embedSynchronously: true)

        // Warm up NLEmbedding and BLAS paths so reported per-query timings reflect steady-state latency.
        _ = await engine.search("finances", limit: 10)
        _ = await engine.search("txrt", limit: 10)
        _ = await engine.search("fierfox", limit: 10)

        var renderedFrames: [(image: CGImage, duration: Double)] = []
        renderedFrames.reserveCapacity(timeline.count)

        for step in timeline {
            let response: SearchResponse
            if step.query.isEmpty {
                response = SearchResponse(
                    query: "",
                    matches: [],
                    elapsedMilliseconds: 0,
                    totalIndexed: corpus.count,
                    vectorIndexed: engine.vectorIndex.count
                )
            } else {
                response = await engine.search(step.query, limit: maxVisibleRows)
            }

            if step.keyframeName != nil {
                print("BEAT query=\"\(step.query)\" hits=\(response.matches.count) elapsed=\(String(format: "%.2f", response.elapsedMilliseconds))ms")
                for (idx, m) in response.matches.prefix(maxVisibleRows).enumerated() {
                    let ranges = m.matchedRanges.map { "\($0.lowerBound)..<\($0.upperBound)" }.joined(separator: ",")
                    print("  #\(idx + 1) \(m.item.name) [\(m.matchSource.rawValue)] ranges=[\(ranges)] score=\(String(format: "%.3f", m.score))")
                }
            }

            let view = DemoFrameView(
                query: step.query,
                showCursor: step.showCursor,
                matches: response.matches,
                elapsedMs: response.elapsedMilliseconds,
                totalIndexed: response.totalIndexed
            )

            guard let cgImage = await MainActor.run(body: { renderFrame(view) }) else {
                throw NSError(domain: "DemoGIF", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to render frame for query '\(step.query)'"])
            }

            renderedFrames.append((image: cgImage, duration: step.duration))

            if let name = step.keyframeName, let keyframeDir {
                try writePNG(cgImage, to: keyframeDir.appendingPathComponent(name))
            }
        }

        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.gif.identifier as CFString,
            renderedFrames.count,
            nil
        ) else {
            throw NSError(domain: "DemoGIF", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to create GIF destination"])
        }

        let gifProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: 0,
            ],
        ]
        CGImageDestinationSetProperties(destination, gifProperties as CFDictionary)

        for frame in renderedFrames {
            let frameProperties: [String: Any] = [
                kCGImagePropertyGIFDictionary as String: [
                    kCGImagePropertyGIFDelayTime as String: frame.duration,
                    kCGImagePropertyGIFUnclampedDelayTime as String: frame.duration,
                ],
            ]
            CGImageDestinationAddImage(destination, frame.image, frameProperties as CFDictionary)
        }

        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "DemoGIF", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize GIF"])
        }

        let totalDuration = renderedFrames.reduce(0) { $0 + $1.duration }
        print("WROTE \(outputURL.path) frames=\(renderedFrames.count) duration=\(String(format: "%.2f", totalDuration))s size=\(Int(logicalWidth))x\(Int(logicalHeight))")
    }
}
SWIFT_EOF

echo "Compiling demo GIF generator against ScoutCore..." >&2
swiftc \
    -O \
    -swift-version 6 \
    -I "$MODULE_DIR" \
    -framework Accelerate \
    -framework AppKit \
    -framework CoreGraphics \
    -framework CoreServices \
    -framework ImageIO \
    -framework NaturalLanguage \
    -framework SwiftUI \
    -framework UniformTypeIdentifiers \
    -lsqlite3 \
    -parse-as-library \
    -o "$BIN_PATH" \
    "$SWIFT_SRC" \
    "${OBJECT_FILES[@]}"

echo "Generating demo GIF..." >&2
"$BIN_PATH" "$OUTPUT_GIF" "$KEYFRAME_DIR"
