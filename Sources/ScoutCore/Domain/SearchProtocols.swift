public struct ExtractedDocument: Sendable {
    public let item: IndexedItem
    public let weightedTerms: [(term: String, weight: Float)]
    public let rawText: String

    public init(
        item: IndexedItem,
        weightedTerms: [(term: String, weight: Float)],
        rawText: String
    ) {
        self.item = item
        self.weightedTerms = weightedTerms
        self.rawText = rawText
    }
}

public protocol DocumentExtractor: Sendable {
    var extractorID: String { get }
    func extract(from item: IndexedItem) -> ExtractedDocument
}

public protocol TextEmbedder: Sendable {
    var modelID: String { get }
    var dimension: Int { get }
    func embed(text: String) -> [Float]?
    func embed(weightedTerms: [(term: String, weight: Float)]) -> [Float]?
}

public protocol SearchSource: Sendable {
    var sourceID: String { get }
    func search(query: ParsedQuery, limit: Int) async -> [SearchMatch]
}
