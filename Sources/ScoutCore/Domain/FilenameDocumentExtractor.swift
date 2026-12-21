public struct FilenameDocumentExtractor: DocumentExtractor {
    public var extractorID: String { "filename" }

    public init() {}

    public func extract(from item: IndexedItem) -> ExtractedDocument {
        let weightedTerms = PathTokenizer.filenameWeightedTerms(
            name: item.name,
            parentName: item.parentName,
            ext: item.ext
        )
        let rawText = weightedTerms.map(\.term).joined(separator: " ")
        return ExtractedDocument(
            item: item,
            weightedTerms: weightedTerms,
            rawText: rawText
        )
    }
}
