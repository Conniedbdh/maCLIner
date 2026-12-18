import Foundation

public struct FuzzySearchCharacter: Sendable {
    public let content: String
    public let normalisedContent: String
}

public struct FuzzySearchString: Sendable {
    public var characters: [FuzzySearchCharacter]
}

public struct FuzzySearchMatchResult: Sendable {
    public let weight: Int
    public let matchedParts: [NSRange]
}

public extension String {
    func normaliseForFuzzy() -> [FuzzySearchCharacter] {
        lowercased().map { char in
            guard let data = String(char).data(using: .ascii, allowLossyConversion: true),
                  let normalisedCharacter = String(data: data, encoding: .ascii) else {
                return FuzzySearchCharacter(content: String(char), normalisedContent: String(char))
            }
            return FuzzySearchCharacter(content: String(char), normalisedContent: normalisedCharacter)
        }
    }

    func fuzzyPrefixLength(prefix: FuzzySearchCharacter, startingAt index: Int) -> Int? {
        guard let stringIndex = self.index(self.startIndex, offsetBy: index, limitedBy: self.endIndex) else {
            return nil
        }
        let searchString = self.suffix(from: stringIndex)
        for candidate in [prefix.content, prefix.normalisedContent] where searchString.hasPrefix(candidate) {
            return candidate.count
        }
        return nil
    }
}

public protocol FuzzySearchable {
    var searchableString: String { get }
}

public extension FuzzySearchable {
    func fuzzyMatch(query: String) -> FuzzySearchMatchResult {
        let compareString = searchableString.normaliseForFuzzy()
        let searchString = query.lowercased()

        if searchString.isEmpty {
            return FuzzySearchMatchResult(weight: 1, matchedParts: [])
        }

        var totalScore = 0
        var matchedParts: [NSRange] = []
        var patternIndex = 0
        var currentScore = 0
        var currentMatchedPart = NSRange(location: 0, length: 0)

        for (index, character) in compareString.enumerated() {
            if let prefixLength = searchString.fuzzyPrefixLength(prefix: character, startingAt: patternIndex) {
                patternIndex += prefixLength
                currentScore += 1
                currentMatchedPart.length += 1
            } else {
                currentScore = 0
                if currentMatchedPart.length != 0 {
                    matchedParts.append(currentMatchedPart)
                }
                currentMatchedPart = NSRange(location: index + 1, length: 0)
            }
            totalScore += currentScore
        }

        if currentMatchedPart.length != 0 {
            matchedParts.append(currentMatchedPart)
        }

        let matchedLen = matchedParts.reduce(0) { $0 + $1.length }
        if searchString.count == matchedLen {
            return FuzzySearchMatchResult(weight: totalScore, matchedParts: matchedParts)
        }
        return FuzzySearchMatchResult(weight: 0, matchedParts: [])
    }
}

public extension Collection where Element: FuzzySearchable {
    func fuzzyFilter(query: String) -> [Element] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(self) }
        return map { (result: $0.fuzzyMatch(query: trimmed), item: $0) }
            .filter { $0.result.weight > 0 }
            .sorted { $0.result.weight > $1.result.weight }
            .map(\.item)
    }
}

private struct FuzzyCandidate: FuzzySearchable {
    let searchableString: String
}

/// Convenience helper for filtering arbitrary items by one or more searchable strings.
public func fuzzyFilterItems<T>(_ items: [T], query: String, text: (T) -> String) -> [T] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return items }
    let lower = trimmed.lowercased()
    return items
        .map { item -> (score: Int, item: T) in
            let candidate = text(item)
            let candidateLower = candidate.lowercased()
            // Boost exact prefix / substring matches over scattered fuzzy matches
            if candidateLower == lower {
                return (10_000, item)
            } else if candidateLower.hasPrefix(lower) {
                return (5_000, item)
            } else if candidateLower.contains(lower) {
                return (2_000, item)
            }
            let w = FuzzyCandidate(searchableString: candidate).fuzzyMatch(query: trimmed).weight
            return (w, item)
        }
        .filter { $0.score > 0 }
        .sorted { $0.score > $1.score }
        .map(\.item)
}
