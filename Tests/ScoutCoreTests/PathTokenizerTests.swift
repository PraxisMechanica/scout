import Accelerate
import Testing
@testable import ScoutCore

@Suite("PathTokenizer and Domain Models")
struct PathTokenizerTests {
    @Test("Tokenizes camelCase, acronyms, digits, and separators")
    func tokenizeVariants() {
        #expect(PathTokenizer.tokenize("TaxReturnPDF") == ["tax", "return", "pdf"])
        #expect(PathTokenizer.tokenize("Q4Budget2025") == ["q", "4", "budget", "2025"])
        #expect(PathTokenizer.tokenize("PDFParser") == ["pdf", "parser"])
        #expect(PathTokenizer.tokenize("XMLHttpRequest") == ["xml", "http", "request"])
        #expect(PathTokenizer.tokenize("iOSApp") == ["i", "os", "app"])
        #expect(
            PathTokenizer.tokenize("/Users/test/tax_return-2025+final.pdf")
                == ["users", "test", "tax", "return", "2025", "final", "pdf"]
        )
        #expect(PathTokenizer.tokenize("   ---///...  ") == [])
        #expect(PathTokenizer.tokenize("caféÜber2026") == ["café", "über", "2026"])
    }

    @Test("Computes bitmask for ASCII letters, digits, symbols, and non-ASCII letters")
    func charMaskBits() {
        let letters = PathTokenizer.charMask(for: "az")
        #expect(letters == ((UInt64(1) << 0) | (UInt64(1) << 25)))

        let digits = PathTokenizer.charMask(for: "09")
        #expect(digits == ((UInt64(1) << 26) | (UInt64(1) << 35)))

        let symbols = PathTokenizer.charMask(for: "_-./")
        let expectedSymbols =
            (UInt64(1) << 36)
            | (UInt64(1) << 37)
            | (UInt64(1) << 38)
            | (UInt64(1) << 39)
        #expect(symbols == expectedSymbols)

        let accented = PathTokenizer.charMask(for: "café")
        #expect((accented & (UInt64(1) << 63)) != 0)
        #expect((accented & (UInt64(1) << 2)) != 0)

        let decomposed = PathTokenizer.charMask(for: "cafe\u{0301}")
        #expect((decomposed & accented) == accented)

        let cjk = PathTokenizer.charMask(for: "日本語")
        #expect(cjk == (UInt64(1) << 63))

        let asciiOnly = PathTokenizer.charMask(for: "hello world")
        #expect((asciiOnly & (UInt64(1) << 63)) == 0)
        #expect(
            (asciiOnly & PathTokenizer.charMask(for: "he")) == PathTokenizer.charMask(for: "he")
        )
    }

    @Test("Extracts unique 3-byte trigrams")
    func trigramsExtraction() {
        #expect(PathTokenizer.trigrams(for: "") == [])
        #expect(PathTokenizer.trigrams(for: "ab") == [])

        let abc = PathTokenizer.trigrams(for: "abc")
        let expectedABC: UInt32 =
            (UInt32(Character("a").asciiValue!) << 16)
            | (UInt32(Character("b").asciiValue!) << 8)
            | UInt32(Character("c").asciiValue!)
        #expect(abc == [expectedABC])

        // "banana" windows: ban, ana, nan, ana -> 3 unique
        let banana = PathTokenizer.trigrams(for: "banana")
        #expect(banana.count == 3)
        #expect(Set(banana).count == 3)

        // UTF-8 multi-byte: "日" is 3 UTF-8 bytes -> 1 trigram; "café" is 5 UTF-8 bytes -> 3 unique trigrams
        #expect(PathTokenizer.trigrams(for: "日").count == 1)
        #expect(PathTokenizer.trigrams(for: "café").count == 3)
    }

    @Test("Parses queries with optional kind prefix filters")
    func parsedQueryPrefixes() {
        let plain = ParsedQuery.parse("  TaxReturn PDF  ")
        #expect(plain.raw == "  TaxReturn PDF  ")
        #expect(plain.trimmed == "TaxReturn PDF")
        #expect(plain.lowercase == "taxreturn pdf")
        #expect(plain.tokens == ["tax", "return", "pdf"])
        #expect(plain.kindFilter == nil)
        #expect(!plain.trigrams.isEmpty)
        #expect(plain.charMask == PathTokenizer.charMask(for: "taxreturn pdf"))

        let appQuery = ParsedQuery.parse("app: Safari")
        #expect(appQuery.kindFilter == .application)
        #expect(appQuery.trimmed == "Safari")
        #expect(appQuery.lowercase == "safari")
        #expect(appQuery.tokens == ["safari"])

        let dirQuery = ParsedQuery.parse("dir: Documents/Finance")
        #expect(dirQuery.kindFilter == .folder)
        #expect(dirQuery.trimmed == "Documents/Finance")
        #expect(dirQuery.tokens == ["documents", "finance"])
        #expect((dirQuery.charMask & (UInt64(1) << 39)) != 0)

        let folderQuery = ParsedQuery.parse("FOLDER:Projects")
        #expect(folderQuery.kindFilter == .folder)
        #expect(folderQuery.trimmed == "Projects")
        #expect(folderQuery.tokens == ["projects"])

        let fileQuery = ParsedQuery.parse("  file: Q4Budget2025.xlsx ")
        #expect(fileQuery.kindFilter == .file)
        #expect(fileQuery.trimmed == "Q4Budget2025.xlsx")
        #expect(fileQuery.tokens == ["q", "4", "budget", "2025", "xlsx"])

        let emptyPrefix = ParsedQuery.parse("app:   ")
        #expect(emptyPrefix.kindFilter == .application)
        #expect(emptyPrefix.trimmed == "")
        #expect(emptyPrefix.tokens == [])
        #expect(emptyPrefix.trigrams == [])
        #expect(emptyPrefix.charMask == 0)
    }

    @Test("FilenameDocumentExtractor produces weighted terms and excludes .app ext")
    func filenameDocumentExtractor() {
        let extractor = FilenameDocumentExtractor()
        #expect(extractor.extractorID == "filename")

        let pdfItem = IndexedItem(
            id: 42,
            path: "/Users/test/FinanceReports/TaxReturnPDF.pdf",
            kind: .file,
            modifiedAt: 1_700_000_000,
            size: 1024
        )
        #expect(pdfItem.name == "TaxReturnPDF.pdf")
        #expect(pdfItem.lowercaseName == "taxreturnpdf.pdf")
        #expect(pdfItem.parentName == "FinanceReports")
        #expect(pdfItem.ext == "pdf")
        #expect(
            (pdfItem.charMask & PathTokenizer.charMask(for: "financereports/tax"))
                == PathTokenizer.charMask(for: "financereports/tax")
        )

        let pdfDoc = extractor.extract(from: pdfItem)
        #expect(pdfDoc.weightedTerms.count == 6)
        #expect(pdfDoc.weightedTerms[0].term == "tax" && pdfDoc.weightedTerms[0].weight == 1.0)
        #expect(pdfDoc.weightedTerms[1].term == "return" && pdfDoc.weightedTerms[1].weight == 1.0)
        #expect(pdfDoc.weightedTerms[2].term == "pdf" && pdfDoc.weightedTerms[2].weight == 1.0)
        #expect(pdfDoc.weightedTerms[3].term == "finance" && pdfDoc.weightedTerms[3].weight == 0.35)
        #expect(pdfDoc.weightedTerms[4].term == "reports" && pdfDoc.weightedTerms[4].weight == 0.35)
        #expect(pdfDoc.weightedTerms[5].term == "pdf" && pdfDoc.weightedTerms[5].weight == 0.25)
        #expect(pdfDoc.rawText == "tax return pdf finance reports pdf")

        let appItem = IndexedItem(
            id: 7,
            path: "/Applications/Safari.app",
            kind: .application
        )
        #expect(appItem.name == "Safari.app")
        #expect(appItem.parentName == "Applications")
        #expect(appItem.ext == "app")

        let appDoc = extractor.extract(from: appItem)
        #expect(appDoc.weightedTerms.count == 2)
        #expect(appDoc.weightedTerms[0].term == "safari" && appDoc.weightedTerms[0].weight == 1.0)
        #expect(appDoc.weightedTerms[1].term == "applications" && appDoc.weightedTerms[1].weight == 0.35)

        let dottedAppTerms = PathTokenizer.filenameWeightedTerms(
            name: "Xcode.app",
            parentName: "Applications",
            ext: ".app"
        )
        #expect(dottedAppTerms.map(\.term) == ["xcode", "applications"])
    }

    @Test("SearchConfig.default populates standard macOS roots and exclusions")
    func searchConfigDefault() throws {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser.path
        let config = SearchConfig.default()
        #expect(config.roots.contains("/Applications"))
        #expect(config.roots.contains("/System/Applications"))
        let homeIndex = try #require(config.roots.firstIndex(of: home))
        for systemAppRoot in [
            "/System/Library/CoreServices/Applications",
            "/System/Library/CoreServices/Finder.app/Contents/Applications",
            "/System/Library/CoreServices/Finder.app",
        ] {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: systemAppRoot, isDirectory: &isDirectory), isDirectory.boolValue {
                let rootIndex = try #require(config.roots.firstIndex(of: systemAppRoot))
                #expect(rootIndex < homeIndex)
            }
        }
        #expect(config.excludedDirectoryNames.contains(".git"))
        #expect(config.excludedDirectoryNames.contains("node_modules"))
        #expect(config.excludedDirectoryNames.contains(".swiftpm"))
        #expect(config.excludedPathPrefixes.contains { $0.hasSuffix("/Library") })
        #expect(config.databasePath.hasSuffix("/Library/Application Support/Scout/index.sqlite3"))
        #expect(config.maxDepth == 10)
        #expect(config.maxIndexedItems == 250_000)
        #expect(config.enableVectorSearch)
    }

    @Test("Accelerate ILP64 cblas_sgemv compiles and executes without deprecation warnings")
    func accelerateNewLAPACK() {
        var matrix: [Float] = [
            1, 2,
            3, 4,
        ]
        var x: [Float] = [5, 6]
        var y: [Float] = [0, 0]

        cblas_sgemv(
            CblasRowMajor,
            CblasNoTrans,
            2,
            2,
            1.0,
            &matrix,
            2,
            &x,
            1,
            0.0,
            &y,
            1
        )

        #expect(y == [17, 39])
    }
}
