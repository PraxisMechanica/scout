import CoreServices
import Foundation
import Testing
@testable import ScoutCore

@Suite("Spotlight Search Source and Search Tab")
struct SpotlightSearchSourceTests {
    @Test("SearchTab exposes expected cases and display names")
    func searchTabCasesAndDisplayNames() {
        #expect(SearchTab.allCases == [.scout, .spotlight, .raycast])
        #expect(SearchTab.scout.displayName == "Scout")
        #expect(SearchTab.spotlight.displayName == "Spotlight")
        #expect(SearchTab.raycast.displayName == "Raycast")
    }

    @Test("buildPredicate returns nil for empty, whitespace, settings, and calculator queries")
    func buildPredicateReturnsNilForUnsupportedQueries() {
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("")) == nil)
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("   \t\n  ")) == nil)
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("setting:wifi")) == nil)
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("settings:keyboard")) == nil)
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("pref:display")) == nil)
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("calc:2+2")) == nil)
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("file:   ")) == nil)
    }

    @Test("buildPredicate requires every term across display name or text content")
    func buildPredicateMultiTermCompoundStructure() throws {
        let displayNameKey = kMDItemDisplayName as String
        let textContentKey = kMDItemTextContent as String

        let predicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("operating budget"))
        )
        let compound = try #require(predicate as? NSCompoundPredicate)
        #expect(compound.compoundPredicateType == .and)
        #expect(compound.subpredicates.count == 2)

        for (index, expectedTerm) in ["operating", "budget"].enumerated() {
            let termGroup = try #require(compound.subpredicates[index] as? NSCompoundPredicate)
            #expect(termGroup.compoundPredicateType == .or)
            #expect(termGroup.subpredicates.count == 2)

            let comparisons = try termGroup.subpredicates.map {
                try #require($0 as? NSComparisonPredicate)
            }
            let keyPaths = Set(comparisons.map { $0.leftExpression.keyPath })
            #expect(keyPaths == [displayNameKey, textContentKey])

            for comparison in comparisons {
                #expect(comparison.predicateOperatorType == .like)
                #expect(comparison.options.contains(.caseInsensitive))
                #expect(comparison.options.contains(.diacriticInsensitive))
                let rhs = try #require(comparison.rightExpression.constantValue as? String)
                #expect(rhs == "*\(expectedTerm)*")
            }
        }
    }

    @Test("buildPredicate escapes wildcard, quote, and backslash characters safely")
    func buildPredicateEscapesSpecialCharacters() throws {
        let rawTerm = "a*b?c\"d\\e"
        let expectedEscaped = "a\\*b\\?c\\\"d\\\\e"
        #expect(NSMetadataSpotlightBackend.escapeLikeTerm(rawTerm) == expectedEscaped)

        let predicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse(rawTerm))
        )
        let termGroup = try #require(predicate as? NSCompoundPredicate)
        #expect(termGroup.compoundPredicateType == .or)
        #expect(termGroup.subpredicates.count == 2)

        for subpredicate in termGroup.subpredicates {
            let comparison = try #require(subpredicate as? NSComparisonPredicate)
            let pattern = try #require(comparison.rightExpression.constantValue as? String)
            #expect(pattern == "*\(expectedEscaped)*")
        }
    }

    @Test("buildPredicate applies kMDItemContentTypeTree constraints for app, dir, and file filters")
    func buildPredicateContentTypeConstraints() throws {
        let contentTypeKey = kMDItemContentTypeTree as String

        let appPredicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("app:preview")) as? NSCompoundPredicate
        )
        #expect(appPredicate.compoundPredicateType == .and)
        #expect(appPredicate.subpredicates.count == 2)
        let appConstraint = try #require(appPredicate.subpredicates[1] as? NSComparisonPredicate)
        #expect(appConstraint.leftExpression.keyPath == contentTypeKey)
        #expect(appConstraint.predicateOperatorType == .equalTo)
        #expect((appConstraint.rightExpression.constantValue as? String) == "com.apple.application-bundle")

        let dirPredicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("dir:contracts")) as? NSCompoundPredicate
        )
        #expect(dirPredicate.compoundPredicateType == .and)
        #expect(dirPredicate.subpredicates.count == 2)
        let dirConstraint = try #require(dirPredicate.subpredicates[1] as? NSComparisonPredicate)
        #expect(dirConstraint.leftExpression.keyPath == contentTypeKey)
        #expect(dirConstraint.predicateOperatorType == .equalTo)
        #expect((dirConstraint.rightExpression.constantValue as? String) == "public.folder")

        let filePredicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery.parse("file:budget")) as? NSCompoundPredicate
        )
        #expect(filePredicate.compoundPredicateType == .and)
        #expect(filePredicate.subpredicates.count == 3)

        var negatedTypes: Set<String> = []
        for sub in filePredicate.subpredicates[1...] {
            let notPredicate = try #require(sub as? NSCompoundPredicate)
            #expect(notPredicate.compoundPredicateType == .not)
            let inner = try #require(notPredicate.subpredicates.first as? NSComparisonPredicate)
            #expect(inner.leftExpression.keyPath == contentTypeKey)
            #expect(inner.predicateOperatorType == .equalTo)
            if let type = inner.rightExpression.constantValue as? String {
                negatedTypes.insert(type)
            }
        }
        #expect(negatedTypes == ["public.folder", "com.apple.application-bundle"])
    }

    @Test("SpotlightSearchSource matches file content with snippet")
    func spotlightSourceFullTextContentMatch() async throws {
        let source = SpotlightSearchSource(
            backend: StaticSpotlightBackend(entries: StaticSpotlightBackend.sampleEntries)
        )

        let matches = await source.search(query: ParsedQuery.parse("operating budget"), limit: 10)
        let top = try #require(matches.first)
        #expect(top.item.name == "Q1-Financial-Review.pdf")
        #expect(top.matchSource == .fileContent)
        let snippet = try #require(top.snippet)
        #expect(snippet.localizedCaseInsensitiveContains("operating budget"))
    }

    @Test("SpotlightSearchSource highlights matched ranges on filename matches")
    func spotlightSourceFilenameHighlights() async throws {
        let source = SpotlightSearchSource(
            backend: StaticSpotlightBackend(entries: StaticSpotlightBackend.sampleEntries)
        )

        let matches = await source.search(query: ParsedQuery.parse("Financial"), limit: 10)
        let top = try #require(matches.first)
        #expect(top.item.name == "Q1-Financial-Review.pdf")
        #expect(top.matchSource == .filename)
        #expect(!top.matchedRanges.isEmpty)

        let nameChars = Array(top.item.name)
        for range in top.matchedRanges {
            #expect(range.lowerBound >= 0)
            #expect(range.upperBound > range.lowerBound)
            #expect(range.upperBound <= nameChars.count)
        }
        let highlighted = top.matchedRanges.map { String(nameChars[$0.lowerBound..<$0.upperBound]) }.joined()
        #expect(highlighted.localizedCaseInsensitiveContains("Financial"))
    }

    @Test("SpotlightSearchSource respects kindFilter, limit, and unsupported queries")
    func spotlightSourceRespectsKindFilterAndLimit() async throws {
        let source = SpotlightSearchSource(
            backend: StaticSpotlightBackend(entries: StaticSpotlightBackend.sampleEntries)
        )

        let appMatches = await source.search(query: ParsedQuery.parse("app:preview"), limit: 10)
        #expect(appMatches.map(\.item.name) == ["Preview.app"])
        #expect(appMatches.first?.matchSource == .application)

        let dirMatches = await source.search(query: ParsedQuery.parse("dir:contracts"), limit: 10)
        #expect(dirMatches.map(\.item.name) == ["Contracts"])

        let fileMatches = await source.search(query: ParsedQuery.parse("file:e"), limit: 10)
        #expect(!fileMatches.isEmpty)
        #expect(fileMatches.allSatisfy { $0.item.kind == .file })

        let limitedMatches = await source.search(query: ParsedQuery.parse("e"), limit: 1)
        #expect(limitedMatches.count == 1)

        #expect(await source.search(query: ParsedQuery.parse("e"), limit: 0).isEmpty)
        #expect(await source.search(query: ParsedQuery.parse(""), limit: 10).isEmpty)
        #expect(await source.search(query: ParsedQuery.parse("setting:wifi"), limit: 10).isEmpty)
        #expect(await source.search(query: ParsedQuery.parse("calc:2+2"), limit: 10).isEmpty)
    }
}
