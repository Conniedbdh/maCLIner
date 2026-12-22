import Foundation
import Darwin
import CryptoKit
import MclCore

enum SelfUpdater {
    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: String
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    private final class StrictGitHubRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let url = request.url, SelfUpdater.isAllowedGitHubDownloadURL(url) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    static func isAllowedGitHubDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return host == "github.com"
            || host == "api.github.com"
            || host == "objects.githubusercontent.com"
            || host == "release-assets.githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    static func runUpdate() async -> Int32 {
        if let brewFormula = SelfProtection.shared.detectedBrewFormula {
            print("macCLIner is installed via Homebrew (\(brewFormula)).")
            guard let brewPath = HomebrewService.brewExecutablePath else {
                print("Run 'brew upgrade \(brewFormula)' to update safely via Homebrew.")
                return 0
            }
            print("Delegating update to 'brew upgrade \(brewFormula)'...")
            let res = await ProcessRunner.run(
                executable: brewPath,
                arguments: ["upgrade", "--", brewFormula],
                environment: ProcessRunner.augmentedEnvironment
            )
            if !res.stdout.isEmpty { print(res.stdout) }
            if !res.succeeded {
                if !res.stderr.isEmpty { fputs("\(res.stderr)\n", stderr) }
                return res.exitCode == 0 ? 1 : res.exitCode
            }
            return 0
        }

        print("Checking for updates from github.com/\(MclMeta.githubRepo)...")

        guard let apiURL = URL(string: "https://api.github.com/repos/\(MclMeta.githubRepo)/releases/latest") else {
            fputs("Error: Invalid update URL.\n", stderr)
            return 1
        }

        let session = URLSession(configuration: .ephemeral, delegate: StrictGitHubRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: apiURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("macCLIner/\(MclMeta.version)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                if http.statusCode == 404 {
                    print("No releases published yet at github.com/\(MclMeta.githubRepo).")
                    return 0
                }
                fputs("Error: GitHub API returned HTTP \(http.statusCode).\n", stderr)
                return 1
            }

            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let latestVersion = stripLeadingV(release.tag_name)
            if !isNewer(latest: latestVersion, current: MclMeta.version) {
                print("macCLIner v\(MclMeta.version) is already up to date.")
                return 0
            }

            print("Found new version: v\(latestVersion) (current: v\(MclMeta.version))")

            guard let binaryAsset = release.assets.first(where: {
                let n = $0.name.lowercased()
                return n == "mcl" || n == "mcl-arm64" || n == "mcl-macos-arm64"
            }), let downloadURL = URL(string: binaryAsset.browser_download_url) else {
                fputs("Error: No arm64 binary asset found in release \(release.tag_name).\n", stderr)
                fputs("Visit: \(release.html_url)\n", stderr)
                return 1
            }

            // Fail-closed: require a SHA-256 checksum asset in the release before downloading or installing.
            let expectedShaAssetName = "\(binaryAsset.name.lowercased()).sha256"
            let shaAsset = release.assets.first(where: {
                $0.name.lowercased() == expectedShaAssetName
            }) ?? release.assets.first(where: {
                let n = $0.name.lowercased()
                return n.hasSuffix(".sha256") || n == "checksums.txt" || n == "sha256sums.txt"
            })
            guard let shaAsset, let shaURL = URL(string: shaAsset.browser_download_url) else {
                fputs("Error: Release \(release.tag_name) is missing a required SHA-256 checksum asset. Aborting update.\n", stderr)
                return 1
            }

            guard isAllowedGitHubDownloadURL(downloadURL), isAllowedGitHubDownloadURL(shaURL) else {
                fputs("Error: Refusing untrusted release asset URL. Aborting update.\n", stderr)
                return 1
            }

            print("Downloading \(binaryAsset.name)...")
            var binRequest = URLRequest(url: downloadURL)
            binRequest.setValue("macCLIner/\(MclMeta.version)", forHTTPHeaderField: "User-Agent")
            binRequest.timeoutInterval = 60
            let (binData, binResp) = try await session.data(for: binRequest)
            guard let binHTTP = binResp as? HTTPURLResponse, binHTTP.statusCode == 200 else {
                let code = (binResp as? HTTPURLResponse)?.statusCode ?? -1
                fputs("Error: Download failed with HTTP \(code).\n", stderr)
                return 1
            }

            print("Verifying SHA-256 checksum (\(shaAsset.name))...")
            var shaRequest = URLRequest(url: shaURL)
            shaRequest.setValue("macCLIner/\(MclMeta.version)", forHTTPHeaderField: "User-Agent")
            shaRequest.timeoutInterval = 15
            let (shaData, shaResp) = try await session.data(for: shaRequest)
            guard let shaHTTP = shaResp as? HTTPURLResponse, shaHTTP.statusCode == 200 else {
                let code = (shaResp as? HTTPURLResponse)?.statusCode ?? -1
                fputs("Error: Failed to download SHA-256 checksum asset (HTTP \(code)). Aborting update.\n", stderr)
                return 1
            }
            guard let shaText = String(data: shaData, encoding: .utf8) else {
                fputs("Error: SHA-256 checksum asset is not valid UTF-8. Aborting update.\n", stderr)
                return 1
            }
            guard let expected = extractExpectedSHA256(from: shaText, assetName: binaryAsset.name) else {
                fputs("Error: Could not parse a valid 64-hex SHA-256 checksum for \(binaryAsset.name). Aborting update.\n", stderr)
                return 1
            }

            let actual = SHA256.hash(data: binData).map { String(format: "%02x", $0) }.joined()
            guard actual == expected else {
                fputs("Error: SHA-256 checksum mismatch! Expected \(expected), got \(actual). Aborting update.\n", stderr)
                return 1
            }
            print("SHA-256 checksum verified ✓")

            let targetPath = SelfProtection.shared.resolvedExecutablePath
            let targetURL = URL(fileURLWithPath: targetPath)
            let parentURL = targetURL.deletingLastPathComponent()
            let parentDir = parentURL.path

            if FileManager.default.isWritableFile(atPath: parentDir) {
                // Stage temp binary in same parentDir for atomic rename on the same volume
                let tmpURL = parentURL.appendingPathComponent(".mcl-update-\(UUID().uuidString)")
                try binData.write(to: tmpURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpURL.path)

                if Darwin.rename(tmpURL.path, targetPath) != 0 {
                    let errMsg = String(cString: strerror(errno))
                    try? FileManager.default.removeItem(at: tmpURL)
                    fputs("Error: Failed to replace \(targetPath): \(errMsg)\n", stderr)
                    return 1
                }
            } else {
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("mcl-update-\(UUID().uuidString)")
                try binData.write(to: tmpURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpURL.path)

                var parentStat = stat()
                let chownPart = (stat(parentDir, &parentStat) == 0 && parentStat.st_uid == 0)
                    ? " && /usr/sbin/chown 0:0 -- \(shellQuote(targetPath))"
                    : ""
                let cmd = "/bin/mv -f -- \(shellQuote(tmpURL.path)) \(shellQuote(targetPath)) && /bin/chmod 755 -- \(shellQuote(targetPath))\(chownPart)"
                let res = SudoRunner.shared.runPrivilegedShell(
                    cmd,
                    reason: "Administrator privileges required to replace \(targetPath)."
                )
                guard res.success else {
                    try? FileManager.default.removeItem(at: tmpURL)
                    fputs("Error: Failed to install update: \(res.output)\n", stderr)
                    return 1
                }
            }

            print("Successfully updated macCLIner to v\(latestVersion) at \(targetPath).")
            return 0
        } catch {
            fputs("Update failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    static func runUninstall() async -> Int32 {
        let fm = FileManager.default
        let selfProt = SelfProtection.shared
        let configDir = ConfigStore.shared.configDirectoryURL.standardizedFileURL.path
        let hasConfig = fm.fileExists(atPath: configDir)

        if let brewFormula = selfProt.detectedBrewFormula {
            print("macCLIner appears to be installed via Homebrew (\(brewFormula)).")
            print("The following will be removed:")
            print("  - Homebrew formula: \(brewFormula)")
            if hasConfig {
                print("  - Config directory: \(abbreviateHome(configDir))")
            }
            print("")
            print("Continue with uninstall? [y/N] ", terminator: "")
            fflush(stdout)
            guard let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  answer == "y" || answer == "yes" else {
                print("Uninstall cancelled.")
                return 0
            }

            guard let brewPath = HomebrewService.brewExecutablePath else {
                fputs("Error: Could not locate Homebrew executable (/opt/homebrew/bin/brew or /usr/local/bin/brew).\n", stderr)
                return 1
            }

            let res = await ProcessRunner.run(
                executable: brewPath,
                arguments: ["uninstall", "--", brewFormula],
                environment: ProcessRunner.augmentedEnvironment
            )
            if !res.succeeded {
                fputs("Error: brew uninstall failed:\n\(res.combinedOutput)\n", stderr)
                return 1
            }

            if hasConfig {
                do {
                    try fm.removeItem(atPath: configDir)
                } catch {
                    fputs("Warning: Could not remove \(configDir): \(error.localizedDescription)\n", stderr)
                }
            }

            print("macCLIner has been uninstalled.")
            return 0
        }

        // Standalone binary installation
        var binaryPathsToRemove: [String] = []
        var seen: Set<String> = []
        func addBinaryIfExists(_ path: String) {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard !std.isEmpty, std != "/", seen.insert(std).inserted else { return }
            if (try? fm.attributesOfItem(atPath: std)) != nil {
                binaryPathsToRemove.append(std)
            }
        }

        addBinaryIfExists(selfProt.rawExecutablePath)
        for candidate in ["/usr/local/bin/mcl", "/opt/homebrew/bin/mcl", "\(homePath)/.local/bin/mcl"] {
            let candURL = URL(fileURLWithPath: candidate)
            if (try? fm.attributesOfItem(atPath: candidate)) != nil {
                let target = candURL.resolvingSymlinksInPath().standardizedFileURL.path
                if target == selfProt.resolvedExecutablePath {
                    addBinaryIfExists(candidate)
                }
            }
        }
        addBinaryIfExists(selfProt.resolvedExecutablePath)

        var displayPaths = binaryPathsToRemove
        if hasConfig {
            displayPaths.append(configDir)
        }

        guard !displayPaths.isEmpty else {
            print("Nothing to uninstall.")
            return 0
        }

        print("The following macCLIner files will be removed:")
        for p in displayPaths {
            print("  - \(abbreviateHome(p))")
        }
        print("")
        print("Continue with uninstall? [y/N] ", terminator: "")
        fflush(stdout)

        guard let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              answer == "y" || answer == "yes" else {
            print("Uninstall cancelled.")
            return 0
        }

        var privilegedPaths: [String] = []
        for path in binaryPathsToRemove {
            let parentDir = URL(fileURLWithPath: path).deletingLastPathComponent().path
            if fm.isWritableFile(atPath: parentDir) {
                do {
                    try fm.removeItem(atPath: path)
                } catch {
                    privilegedPaths.append(path)
                }
            } else {
                privilegedPaths.append(path)
            }
        }

        if !privilegedPaths.isEmpty {
            let quoted = privilegedPaths.map { shellQuote($0) }.joined(separator: " ")
            let res = SudoRunner.shared.runPrivilegedShell(
                "/bin/rm -f -- \(quoted)",
                reason: "Administrator privileges required to remove \(privilegedPaths.joined(separator: ", "))."
            )
            guard res.success else {
                fputs("Error: Failed to remove files: \(res.output)\n", stderr)
                return 1
            }
        }

        if hasConfig {
            do {
                try fm.removeItem(atPath: configDir)
            } catch {
                fputs("Warning: Could not remove \(configDir): \(error.localizedDescription)\n", stderr)
            }
        }

        print("macCLIner has been uninstalled.")
        return 0
    }

    private struct SemVer: Sendable {
        let core: [Int]
        let preRelease: [String]
    }

    private static func stripLeadingV(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    private static func parseSemVer(_ raw: String) -> SemVer? {
        var s = stripLeadingV(raw)
        // Strip SemVer build metadata (+...)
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

    static func isNewer(latest: String, current: String) -> Bool {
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
        // Stable release (no pre-release) has higher precedence than a pre-release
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
                // Numeric identifiers always have lower precedence than non-numeric identifiers
                return !lIsNum
            } else {
                return li > ci
            }
        }
        return l.preRelease.count > c.preRelease.count
    }

    static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9")
                || (scalar >= "a" && scalar <= "f")
                || (scalar >= "A" && scalar <= "F")
        }
    }

    static func extractExpectedSHA256(from text: String, assetName: String) -> String? {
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
