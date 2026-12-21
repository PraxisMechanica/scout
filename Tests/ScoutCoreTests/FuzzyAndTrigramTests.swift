import Foundation
import Testing
@testable import ScoutCore

@Suite("TrigramIndex, FuzzyMatcher, and HybridRanker")
struct FuzzyAndTrigramTests {
    private func assertValidRanges(_ ranges: [MatchedRange], for name: String) {
        let count = name.count
        var previousUpper = -1
        for range in ranges {
            #expect(range.lowerBound >= 0)
            #expect(range.lowerBound < range.upperBound)
            #expect(range.upperBound <= count)
            #expect(range.lowerBound > previousUpper)
            previousUpper = range.upperBound
        }
    }

    @Test("TrigramIndex handles trigram lookup, short queries, acronyms, kind filters, and tombstones")
    func trigramIndexOperations() {
        let index = TrigramIndex()
        let app = IndexedItem(id: 1, path: "/Applications/Firefox.app", name: "Firefox", kind: .application)
        let dir = IndexedItem(id: 2, path: "/Users/test/Finance", kind: .folder)
        let tax = IndexedItem(id: 3, path: "/Users/test/Finance/TaxReturn2025.pdf", kind: .file)
        let readme = IndexedItem(id: 4, path: "/Users/test/Projects/README.md", kind: .file)

        index.rebuild(items: [app, dir, tax, readme])
        #expect(index.count == 4)

        // Standard trigram retrieval.
        let fireHits = index.candidates(for: ParsedQuery("fire"))
        #expect(fireHits.contains { $0.item.path == app.path })

        // 1-2 char prefix / charMask retrieval.
        let oneCharHits = index.candidates(for: ParsedQuery("f"))
        #expect(oneCharHits.contains { $0.item.path == app.path })
        #expect(oneCharHits.contains { $0.item.path == dir.path })

        let twoCharHits = index.candidates(for: ParsedQuery("tx"))
        #expect(twoCharHits.contains { $0.item.path == tax.path })

        // Acronym subsequence recall via bitmask fallback.
        let acronymHits = index.candidates(for: ParsedQuery("txrt"))
        #expect(acronymHits.contains { $0.item.path == tax.path })

        // Kind filters.
        let appOnly = index.candidates(for: ParsedQuery("app:fi"))
        #expect(appOnly.map(\.item.path) == [app.path])

        let dirOnly = index.candidates(for: ParsedQuery("dir:fi"))
        #expect(dirOnly.map(\.item.path) == [dir.path])

        let fileOnly = index.candidates(for: ParsedQuery("file:fi"))
        #expect(fileOnly.contains { $0.item.path == tax.path })
        #expect(!fileOnly.contains { $0.item.path == app.path })
        #expect(!fileOnly.contains { $0.item.path == dir.path })

        // Upsert update and remove tombstone handling.
        index.remove(path: tax.path)
        #expect(index.count == 3)
        #expect(index.item(forID: tax.id) == nil)
        #expect(!index.candidates(for: ParsedQuery("txrt")).contains { $0.item.path == tax.path })

        let replacement = IndexedItem(id: 5, path: "/Users/test/Finance/Invoice2026.pdf", kind: .file)
        index.upsert(item: replacement)
        #expect(index.count == 4)
        #expect(index.item(forID: replacement.id)?.path == replacement.path)
        #expect(index.candidates(for: ParsedQuery("invoice")).contains { $0.item.path == replacement.path })

        let renamedReadme = IndexedItem(id: 4, path: readme.path, name: "GUIDE.md", kind: .file)
        index.upsert(item: renamedReadme)
        #expect(index.count == 4)
        let guideCandidate = index.candidates(for: ParsedQuery("guide")).first { $0.item.path == readme.path }
        #expect(guideCandidate != nil)
        #expect((guideCandidate?.trigramHits ?? 0) > 0)
        // Old name's trigrams were evicted from postings (0 trigram hits even if path charMask still contains letters).
        let staleReadmeHits = index.candidates(for: ParsedQuery("readme")).first { $0.item.path == readme.path }
        #expect((staleReadmeHits?.trigramHits ?? 0) == 0)
    }

    @Test("FuzzyMatcher ranks exact > stem > prefix > boundary > scattered matches")
    func fuzzyMatcherOrdering() throws {
        let query = ParsedQuery("tax")

        let exact = IndexedItem(id: 1, path: "/docs/tax", kind: .file)
        let exactStem = IndexedItem(id: 2, path: "/docs/tax.pdf", kind: .file)
        let prefix = IndexedItem(id: 3, path: "/docs/taxation.pdf", kind: .file)
        let boundary = IndexedItem(id: 4, path: "/docs/myTaxForm.pdf", kind: .file)
        let scattered = IndexedItem(id: 5, path: "/docs/table_extra_doc.pdf", kind: .file)

        let exactScore = try #require(FuzzyMatcher.score(query: query, item: exact)).score
        let stemScore = try #require(FuzzyMatcher.score(query: query, item: exactStem)).score
        let prefixScore = try #require(FuzzyMatcher.score(query: query, item: prefix)).score
        let boundaryScore = try #require(FuzzyMatcher.score(query: query, item: boundary)).score
        let scatteredScore = try #require(FuzzyMatcher.score(query: query, item: scattered)).score

        #expect(exactScore > stemScore)
        #expect(stemScore > prefixScore)
        #expect(prefixScore > boundaryScore)
        #expect(boundaryScore > scatteredScore)

        // camelCase boundary bonus beats scattered lowercase match for acronym query.
        let camelQuery = ParsedQuery("trp")
        let camelItem = IndexedItem(id: 6, path: "/docs/TaxReturnPdf.pdf", kind: .file)
        let flatItem = IndexedItem(id: 7, path: "/docs/taxareturnzpdf.pdf", kind: .file)
        let camelScore = try #require(FuzzyMatcher.score(query: camelQuery, item: camelItem)).score
        let flatScore = try #require(FuzzyMatcher.score(query: camelQuery, item: flatItem)).score
        #expect(camelScore > flatScore)
    }

    @Test("FuzzyMatcher supports multi-term queries and Damerau-Levenshtein typos")
    func multiTermAndTypoTolerance() throws {
        let taxDoc = IndexedItem(id: 1, path: "/docs/TaxReturn2025.pdf", kind: .file)
        let multiMatch = try #require(FuzzyMatcher.score(query: ParsedQuery("tax 2025"), item: taxDoc))
        #expect(multiMatch.score > 0)
        assertValidRanges(multiMatch.matchedRanges, for: taxDoc.name)

        // Missing one term fails multi-term query.
        #expect(FuzzyMatcher.score(query: ParsedQuery("tax 1999"), item: taxDoc) == nil)

        // Transposition typo: "fierfox" -> "Firefox".
        let firefox = IndexedItem(id: 2, path: "/Applications/Firefox.app", name: "Firefox", kind: .application)
        let firefoxTypo = try #require(FuzzyMatcher.score(query: ParsedQuery("fierfox"), item: firefox))
        #expect(firefoxTypo.score > 0)
        assertValidRanges(firefoxTypo.matchedRanges, for: firefox.name)

        // Deletion typo: "documnt" -> "Document.pdf".
        let document = IndexedItem(id: 3, path: "/docs/Document.pdf", kind: .file)
        let documentTypo = try #require(FuzzyMatcher.score(query: ParsedQuery("documnt"), item: document))
        #expect(documentTypo.score > 0)
        assertValidRanges(documentTypo.matchedRanges, for: document.name)
    }

    @Test("FuzzyMatcher preserves strict MatchedRange invariants on ASCII, Unicode, and emoji names")
    func matchedRangeInvariants() throws {
        let cases: [(query: String, item: IndexedItem)] = [
            ("txrt", IndexedItem(id: 1, path: "/docs/TaxReturn2025.pdf", kind: .file)),
            ("tax 2025", IndexedItem(id: 2, path: "/docs/TaxReturn2025.pdf", kind: .file)),
            ("café", IndexedItem(id: 3, path: "/docs/CaféRésumé2026.pdf", kind: .file)),
            ("résumé", IndexedItem(id: 4, path: "/docs/CaféRésumé2026.pdf", kind: .file)),
            ("über", IndexedItem(id: 5, path: "/docs/ÜberReport.txt", kind: .file)),
            ("rocket", IndexedItem(id: 6, path: "/docs/🚀RocketLaunch🔥.md", kind: .file)),
            ("🚀🔥", IndexedItem(id: 7, path: "/docs/🚀RocketLaunch🔥.md", kind: .file)),
            ("notes", IndexedItem(id: 8, path: "/docs/👩‍💻_TeamNotes_📋.txt", kind: .file)),
            ("docs/tax", IndexedItem(id: 9, path: "/Users/test/docs/TaxReturn.pdf", kind: .file)),
            ("fierfox", IndexedItem(id: 10, path: "/Applications/Firefox.app", name: "Firefox", kind: .application)),
        ]

        for testCase in cases {
            let result = try #require(
                FuzzyMatcher.score(query: ParsedQuery(testCase.query), item: testCase.item),
                "Expected match for query '\(testCase.query)' on '\(testCase.item.name)'"
            )
            assertValidRanges(result.matchedRanges, for: testCase.item.name)
            #expect(!result.matchedRanges.isEmpty)
        }
    }

    @Test("HybridRanker orders lexical over semantic, enforces threshold, boosts frecency, and merges content")
    func hybridRankerAndMerge() throws {
        let query = ParsedQuery("budget")

        let exactItem = IndexedItem(id: 1, path: "/docs/budget.xlsx", kind: .file)
        let semanticItem = IndexedItem(id: 2, path: "/docs/expenses.xlsx", kind: .file)
        let belowThresholdItem = IndexedItem(id: 3, path: "/docs/unrelated.png", kind: .file)
        let boostedItem = IndexedItem(id: 4, path: "/docs/budget_alt.xlsx", kind: .file)

        let exactLexical = try #require(FuzzyMatcher.score(query: query, item: exactItem))
        let altLexical = try #require(FuzzyMatcher.score(query: query, item: boostedItem))

        let ranked = HybridRanker.rank(
            candidates: [
                .init(item: exactItem, lexical: exactLexical, semanticSimilarity: nil, frecency: 0),
                .init(item: semanticItem, lexical: nil, semanticSimilarity: 0.72, frecency: 0),
                .init(item: belowThresholdItem, lexical: nil, semanticSimilarity: 0.35, frecency: 10.0),
            ],
            query: query,
            limit: 10
        )

        #expect(ranked.count == 2)
        #expect(ranked[0].item.path == exactItem.path)
        #expect(ranked[0].matchSource == .filename)
        #expect(ranked[1].item.path == semanticItem.path)
        #expect(ranked[1].matchSource == .semanticFilename)
        #expect(!ranked.contains { $0.item.path == belowThresholdItem.path })

        // Frecency boost promotes previously selected lexical item.
        let frecencyRanked = HybridRanker.rank(
            candidates: [
                .init(item: exactItem, lexical: exactLexical, semanticSimilarity: nil, frecency: 0),
                .init(item: boostedItem, lexical: altLexical, semanticSimilarity: nil, frecency: 8.0),
            ],
            query: query,
            limit: 10
        )
        #expect(frecencyRanked.count == 2)
        #expect(frecencyRanked[0].item.path == boostedItem.path)
        #expect(frecencyRanked[0].frecencyScore > 0)

        // Merge combines .filename and .fileContent (with snippet) cleanly without hiding content snippet.
        let filenameMatch = SearchMatch(
            id: exactItem.path,
            item: exactItem,
            score: 500,
            lexicalScore: 500,
            matchSource: .filename
        )
        let contentMatch = SearchMatch(
            id: "content:\(exactItem.path):line42",
            item: exactItem,
            score: 420,
            lexicalScore: 420,
            snippet: "Q4 budget approved by finance team.",
            matchSource: .fileContent
        )
        let merged = HybridRanker.merge(sourceMatches: [[filenameMatch], [contentMatch]], limit: 10)
        #expect(merged.count == 2)
        #expect(merged[0].matchSource == .filename)
        #expect(merged[1].matchSource == .fileContent)
        #expect(merged[1].snippet == "Q4 budget approved by finance team.")
    }

    @Test("TrigramIndex exact filename match is never evicted by 300 zero-hit .app bundles")
    func trigramExactFileNotEvictedByApps() {
        let index = TrigramIndex()
        var items: [IndexedItem] = []
        items.reserveCapacity(301)
        for i in 0..<300 {
            let name = String(format: "App%03d", i)
            items.append(
                IndexedItem(
                    id: Int64(i + 1),
                    path: "/Applications/\(name).app",
                    name: name,
                    kind: .application
                )
            )
        }
        let catFile = IndexedItem(id: 301, path: "/Users/test/docs/cat.txt", kind: .file)
        items.append(catFile)

        index.rebuild(items: items)
        let candidates = index.candidates(for: ParsedQuery("cat"), maxCandidates: 50)
        let catCandidate = candidates.first { $0.item.path == catFile.path }
        #expect(catCandidate != nil)
        #expect((catCandidate?.trigramHits ?? 0) > 0)
    }

    @Test("HybridRanker.merge applies kindFilter to exclude non-matching items from extra sources")
    func hybridRankerMergeRespectsKindFilter() {
        let fileItem = IndexedItem(id: 1, path: "/Users/test/docs/notes.txt", kind: .file)
        let appItem = IndexedItem(id: 2, path: "/Applications/Notes.app", name: "Notes", kind: .application)
        let folderItem = IndexedItem(id: 3, path: "/Users/test/Notes", kind: .folder)

        let fileMatch = SearchMatch(
            id: fileItem.path,
            item: fileItem,
            score: 300,
            lexicalScore: 300,
            matchSource: .filename
        )
        let appMatch = SearchMatch(
            id: appItem.path,
            item: appItem,
            score: 600,
            lexicalScore: 500,
            matchSource: .application
        )
        let folderMatch = SearchMatch(
            id: folderItem.path,
            item: folderItem,
            score: 400,
            lexicalScore: 400,
            matchSource: .filename
        )

        let merged = HybridRanker.merge(
            sourceMatches: [[fileMatch], [appMatch, folderMatch]],
            limit: 10,
            kindFilter: .file
        )
        #expect(merged.map(\.item.path) == [fileItem.path])
    }

    @Test("FuzzyMatcher ASCII fast path aligns with Unicode fallback on ranges and ranking")
    func fuzzyMatcherASCIIAndUnicodeParity() throws {
        // 1. Ranking order parity: exact > stem > prefix > boundary > scattered.
        let asciiQuery = ParsedQuery("cafe")
        let asciiExact = try #require(FuzzyMatcher.score(query: asciiQuery, item: IndexedItem(id: 1, path: "/docs/cafe", kind: .file)))
        let asciiStem = try #require(FuzzyMatcher.score(query: asciiQuery, item: IndexedItem(id: 2, path: "/docs/cafe.pdf", kind: .file)))
        let asciiPrefix = try #require(FuzzyMatcher.score(query: asciiQuery, item: IndexedItem(id: 3, path: "/docs/cafeteria.pdf", kind: .file)))
        let asciiBoundary = try #require(FuzzyMatcher.score(query: asciiQuery, item: IndexedItem(id: 4, path: "/docs/myCafeForm.pdf", kind: .file)))
        let asciiScattered = try #require(FuzzyMatcher.score(query: asciiQuery, item: IndexedItem(id: 5, path: "/docs/c_x_a_y_f_z_e.pdf", kind: .file)))

        let unicodeQuery = ParsedQuery("café")
        let uniExact = try #require(FuzzyMatcher.score(query: unicodeQuery, item: IndexedItem(id: 6, path: "/docs/café", kind: .file)))
        let uniStem = try #require(FuzzyMatcher.score(query: unicodeQuery, item: IndexedItem(id: 7, path: "/docs/café.pdf", kind: .file)))
        let uniPrefix = try #require(FuzzyMatcher.score(query: unicodeQuery, item: IndexedItem(id: 8, path: "/docs/caféteria.pdf", kind: .file)))
        let uniBoundary = try #require(FuzzyMatcher.score(query: unicodeQuery, item: IndexedItem(id: 9, path: "/docs/myCaféForm.pdf", kind: .file)))
        let uniScattered = try #require(FuzzyMatcher.score(query: unicodeQuery, item: IndexedItem(id: 10, path: "/docs/c_x_a_y_f_z_é.pdf", kind: .file)))

        #expect(asciiExact.score > asciiStem.score)
        #expect(asciiStem.score > asciiPrefix.score)
        #expect(asciiPrefix.score > asciiBoundary.score)
        #expect(asciiBoundary.score > asciiScattered.score)

        #expect(uniExact.score > uniStem.score)
        #expect(uniStem.score > uniPrefix.score)
        #expect(uniPrefix.score > uniBoundary.score)
        #expect(uniBoundary.score > uniScattered.score)

        // Exact MatchedRange equality between ASCII fast path and Unicode path.
        #expect(asciiExact.matchedRanges == uniExact.matchedRanges)
        #expect(asciiStem.matchedRanges == uniStem.matchedRanges)
        #expect(asciiPrefix.matchedRanges == uniPrefix.matchedRanges)
        #expect(asciiBoundary.matchedRanges == uniBoundary.matchedRanges)
        #expect(asciiScattered.matchedRanges == uniScattered.matchedRanges)

        // 2. ASCII query hitting ASCII fast path vs Unicode fallback via non-ASCII suffix.
        let taxQuery = ParsedQuery("tax")
        let asciiItem = IndexedItem(id: 11, path: "/docs/TaxReturn_e.pdf", kind: .file)
        let unicodeFallbackItem = IndexedItem(id: 12, path: "/docs/TaxReturn_é.pdf", kind: .file)
        let asciiRes = try #require(FuzzyMatcher.score(query: taxQuery, item: asciiItem))
        let fallbackRes = try #require(FuzzyMatcher.score(query: taxQuery, item: unicodeFallbackItem))
        #expect(asciiRes.matchedRanges == fallbackRes.matchedRanges)
        #expect(asciiRes.isExactOrPrefix == fallbackRes.isExactOrPrefix)
        assertValidRanges(asciiRes.matchedRanges, for: asciiItem.name)
        assertValidRanges(fallbackRes.matchedRanges, for: unicodeFallbackItem.name)
        #expect(abs(asciiRes.score - fallbackRes.score) < 0.2)

        // 3. Multi-term and path fallback parity.
        let multiQuery = ParsedQuery("tax 2025")
        let multiASCII = try #require(FuzzyMatcher.score(query: multiQuery, item: IndexedItem(id: 13, path: "/docs/Tax_2025_e.pdf", kind: .file)))
        let multiUni = try #require(FuzzyMatcher.score(query: multiQuery, item: IndexedItem(id: 14, path: "/docs/Tax_2025_é.pdf", kind: .file)))
        #expect(multiASCII.matchedRanges == multiUni.matchedRanges)
        #expect(abs(multiASCII.score - multiUni.score) < 0.2)

        let typoQuery = ParsedQuery("fierfox")
        let typoASCII = try #require(FuzzyMatcher.score(query: typoQuery, item: IndexedItem(id: 15, path: "/docs/Firefox_e.pdf", kind: .file)))
        let typoUni = try #require(FuzzyMatcher.score(query: typoQuery, item: IndexedItem(id: 16, path: "/docs/Firefox_é.pdf", kind: .file)))
        #expect(typoASCII.matchedRanges == typoUni.matchedRanges)
        #expect(abs(typoASCII.score - typoUni.score) < 0.2)
    }
}
