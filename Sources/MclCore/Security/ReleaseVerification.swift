import Foundation

/// Pure validation helpers for GitHub Release self-updates:
/// HTTPS host allowlist, SemVer 2.0.0 precedence comparison, and SHA-256 checksum parsing.
public enum ReleaseVerification {
    private struct SemVer: Sendable {
        let core: [Int]
        let preRelease: [String]
    }

    public static func isAllowedGitHubDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return host == "github.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    /// Extracts the release tag from a resolved `https://github.com/<owner>/<repo>/releases/tag/<tag>` URL.
    /// Returns `nil` when the URL is untrusted, points to `/releases` (no published releases), or has an invalid tag.
    public static func extractReleaseTag(fromLatestRedirectURL url: URL, repo: String) -> String? {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com" else {
            return nil
        }
        let expectedPrefix = "/\(repo)/releases/tag/"
        let path = url.path
        guard path.lowercased().hasPrefix(expectedPrefix.lowercased()) else {
            return nil
        }
        let rawTag = String(path.dropFirst(expectedPrefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTag.isEmpty,
              !rawTag.contains("/"),
              rawTag != ".",
              rawTag != "..",
              !rawTag.contains(where: \.isWhitespace) else {
            return nil
        }
        return rawTag
    }

    /// Builds a direct GitHub Release asset download URL (`https://github.com/<repo>/releases/download/<tag>/<asset>`).
    public static func releaseDownloadURL(repo: String, tag: String, assetName: String) -> URL? {
        guard !repo.isEmpty,
              !tag.isEmpty, !tag.contains("/"), tag != ".", tag != "..",
              !assetName.isEmpty, !assetName.contains("/"), assetName != ".", assetName != ".." else {
            return nil
        }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedAsset = assetName.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://github.com/\(repo)/releases/download/\(encodedTag)/\(encodedAsset)"),
              isAllowedGitHubDownloadURL(url) else {
            return nil
        }
        return url
    }

    public static func stripLeadingV(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    private static func parseSemVer(_ raw: String) -> SemVer? {
        var s = stripLeadingV(raw)
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }
        guard !s.isEmpty else { return nil }

        let coreString: String
        let preRelease: [String]
        if let dashIdx = s.firstIndex(of: "-") {
            coreString = String(s[..<dashIdx])
            let prePart = String(s[s.index(after: dashIdx)...])
            guard !prePart.isEmpty else { return nil }
            let ids = prePart.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !ids.isEmpty, ids.allSatisfy({ !$0.isEmpty }) else { return nil }
            preRelease = ids
        } else {
            coreString = s
            preRelease = []
        }

        let coreParts = coreString.split(separator: ".", omittingEmptySubsequences: false)
        guard !coreParts.isEmpty else { return nil }
        var core: [Int] = []
        core.reserveCapacity(coreParts.count)
        for part in coreParts {
            guard !part.isEmpty,
                  part.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let num = Int(part) else {
                return nil
            }
            core.append(num)
        }
        return SemVer(core: core, preRelease: preRelease)
    }

    public static func isNewer(latest: String, current: String) -> Bool {
        guard let l = parseSemVer(latest), let c = parseSemVer(current) else {
            return false
        }

        let coreCount = max(l.core.count, c.core.count)
        for i in 0..<coreCount {
            let lv = i < l.core.count ? l.core[i] : 0
            let cv = i < c.core.count ? c.core[i] : 0
            if lv != cv { return lv > cv }
        }

        // Core versions are equal: compare pre-release per SemVer 2.0.0 §11.3–11.4
        if l.preRelease.isEmpty && c.preRelease.isEmpty {
            return false
        }
        if l.preRelease.isEmpty {
            return true
        }
        if c.preRelease.isEmpty {
            return false
        }

        let preCount = min(l.preRelease.count, c.preRelease.count)
        for i in 0..<preCount {
            let li = l.preRelease[i]
            let ci = c.preRelease[i]
            if li == ci { continue }

            let lIsNum = li.unicodeScalars.allSatisfy { $0 >= "0" && $0 <= "9" }
            let cIsNum = ci.unicodeScalars.allSatisfy { $0 >= "0" && $0 <= "9" }
            if lIsNum, cIsNum, let lNum = Int(li), let cNum = Int(ci) {
                if lNum != cNum { return lNum > cNum }
            } else if lIsNum != cIsNum {
                return !lIsNum
            } else {
                return li > ci
            }
        }
        return l.preRelease.count > c.preRelease.count
    }

    public static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9")
                || (scalar >= "a" && scalar <= "f")
                || (scalar >= "A" && scalar <= "F")
        }
    }

    public static func extractExpectedSHA256(from text: String, assetName: String) -> String? {
        let nonEmptyLines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !nonEmptyLines.isEmpty else { return nil }

        for line in nonEmptyLines {
            let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if parts.count == 1 && nonEmptyLines.count == 1 && isValidSHA256Hex(parts[0]) {
                return parts[0].lowercased()
            }
            if parts.count >= 2 && isValidSHA256Hex(parts[0]) {
                let rawFile = parts.dropFirst().joined(separator: " ")
                let file = rawFile.hasPrefix("*") ? String(rawFile.dropFirst()) : rawFile
                if file == assetName || file.hasSuffix("/\(assetName)") {
                    return parts[0].lowercased()
                }
            }
        }
        return nil
    }
}
