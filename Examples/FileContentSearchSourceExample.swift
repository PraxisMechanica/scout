import Foundation
import ScoutCore
import os

/// Example `SearchSource` that indexes plain-text file chunks using `ScoutCore`'s
/// built-in 512-dim `SentenceEmbedder` (`NLEmbedding.sentenceEmbedding(for: .english)`)
/// and searches them with `Accelerate`-backed `VectorIndex`.
///
/// Register an instance via `engine.registerSource(contentSource)` to surface
/// content matches alongside filename and semantic filename hits in the HUD.
public final class FileContentSearchSource: SearchSource, @unchecked Sendable {
    public struct Chunk: Sendable {
        public let item: IndexedItem
        public let preview: String

        public init(item: IndexedItem, preview: String) {
            self.item = item
            self.preview = preview
        }
    }

    public let sourceID: String = "example.file-content"

    private let embedder: SentenceEmbedder
    private let vectorIndex: VectorIndex
    private let minSimilarity: Float
    private let chunksLock = OSAllocatedUnfairLock(initialState: [Int64: Chunk]())

    public init(
        embedder: SentenceEmbedder = SentenceEmbedder(),
        minSimilarity: Float = 0.35
    ) {
        self.embedder = embedder
        self.vectorIndex = VectorIndex(dimension: embedder.dimension)
        self.minSimilarity = minSimilarity
    }

    /// Reads, chunks, embeds, and indexes UTF-8 text files in a single batch swap.
    public func indexFiles(_ items: [IndexedItem], maxChunkCharacters: Int = 400) {
        var chunksByID: [Int64: Chunk] = [:]
        var vectors: [(itemID: Int64, vector: [Float])] = []
        var nextChunkID: Int64 = 1

        for item in items where item.kind == .file {
            guard let text = try? String(contentsOfFile: item.path, encoding: .utf8) else {
                continue
            }

            let paragraphs = text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            for paragraph in paragraphs {
                let slice = String(paragraph.prefix(maxChunkCharacters))
                guard let vector = embedder.embed(text: slice) else { continue }

                let chunkID = nextChunkID
                nextChunkID += 1
                chunksByID[chunkID] = Chunk(item: item, preview: slice)
                vectors.append((itemID: chunkID, vector: vector))
            }
        }

        let snapshot = chunksByID
        chunksLock.withLock { $0 = snapshot }
        vectorIndex.rebuild(entries: vectors)
    }

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0, !query.trimmed.isEmpty else { return [] }
        if let filter = query.kindFilter, filter != .file {
            return []
        }
        guard let queryVector = embedder.embed(text: query.trimmed) else {
            return []
        }

        let hits = vectorIndex.search(
            queryVector: queryVector,
            topK: limit * 2,
            minSimilarity: minSimilarity
        )

        var seenItemPaths: Set<String> = []
        var matches: [SearchMatch] = []
        matches.reserveCapacity(min(limit, hits.count))

        let chunks = chunksLock.withLock { $0 }
        for hit in hits {
            guard let chunk = chunks[hit.itemID] else { continue }
            guard seenItemPaths.insert(chunk.item.path).inserted else { continue }

            let score = Double(hit.similarity)
            matches.append(
                SearchMatch(
                    id: "\(sourceID):\(chunk.item.path):\(hit.itemID)",
                    item: chunk.item,
                    score: score,
                    semanticScore: score,
                    snippet: chunk.preview,
                    matchSource: .fileContent
                )
            )
            if matches.count == limit { break }
        }

        return matches
    }
}

/// Wires `FileContentSearchSource` into an existing `SearchEngine` instance.
public func registerFileContentSearch(
    on engine: SearchEngine,
    textFiles: [IndexedItem]
) {
    let contentSource = FileContentSearchSource()
    contentSource.indexFiles(textFiles)
    engine.registerSource(contentSource)
}
