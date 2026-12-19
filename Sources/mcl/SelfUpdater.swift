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

    static func runUpdate() async -> Int32 {
        print("Checking for updates from github.com/\(MclMeta.githubRepo)...")

        guard let apiURL = URL(string: "https://api.github.com/repos/\(MclMeta.githubRepo)/releases/latest") else {
            fputs("Error: Invalid update URL.\n", stderr)
            return 1
        }

        var request = URLRequest(url: apiURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("macCLIner/\(MclMeta.version)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                if http.statusCode == 404 {
                    print("No releases published yet at github.com/\(MclMeta.githubRepo).")
                    return 0
                }
                fputs("Error: GitHub API returned HTTP \(http.statusCode).\n", stderr)
                return 1
            }

            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let latestVersion = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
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

            print("Downloading \(binaryAsset.name)...")
            let (binData, binResp) = try await URLSession.shared.data(from: downloadURL)
            if let http = binResp as? HTTPURLResponse, http.statusCode != 200 {
                fputs("Error: Download failed with HTTP \(http.statusCode).\n", stderr)
                return 1
            }

            // Optional SHA-256 verification if checksum asset exists
            if let shaAsset = release.assets.first(where: {
                $0.name.lowercased().hasSuffix(".sha256") || $0.name.lowercased() == "checksums.txt"
            }), let shaURL = URL(string: shaAsset.browser_download_url) {
                if let (shaData, shaResp) = try? await URLSession.shared.data(from: shaURL),
                   (shaResp as? HTTPURLResponse)?.statusCode == 200,
                   let shaText = String(data: shaData, encoding: .utf8) {
                    let expected = extractExpectedSHA256(from: shaText, assetName: binaryAsset.name)
                    if let expected {
                        let actual = SHA256.hash(data: binData).map { String(format: "%02x", $0) }.joined()
                        guard actual.lowercased() == expected.lowercased() else {
                            fputs("Error: SHA-256 checksum mismatch! Aborting update.\n", stderr)
                            return 1
                        }
                        print("SHA-256 checksum verified ✓")
                    }
                }
            }

            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("mcl-update-\(UUID().uuidString)")
            try binData.write(to: tmpURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpURL.path)

            let targetPath = SelfProtection.shared.resolvedExecutablePath
            let targetURL = URL(fileURLWithPath: targetPath)
            let parentDir = targetURL.deletingLastPathComponent().path

            if FileManager.default.isWritableFile(atPath: parentDir) {
                let backupPath = targetPath + ".old"
                let hadExisting = FileManager.default.fileExists(atPath: targetPath)
                try? FileManager.default.removeItem(atPath: backupPath)
                if hadExisting {
                    try FileManager.default.moveItem(atPath: targetPath, toPath: backupPath)
                }
                do {
                    try FileManager.default.moveItem(atPath: tmpURL.path, toPath: targetPath)
                    try? FileManager.default.removeItem(atPath: backupPath)
                } catch {
                    try? FileManager.default.removeItem(at: tmpURL)
                    if hadExisting, FileManager.default.fileExists(atPath: backupPath) {
                        try? FileManager.default.moveItem(atPath: backupPath, toPath: targetPath)
                    }
                    throw error
                }
            } else {
                let cmd = "/bin/mv -f \(shellQuote(tmpURL.path)) \(shellQuote(targetPath)) && /bin/chmod 755 \(shellQuote(targetPath))"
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

            if hasConfig {
                do {
                    try fm.removeItem(atPath: configDir)
                } catch {
                    fputs("Warning: Could not remove \(configDir): \(error.localizedDescription)\n", stderr)
                }
            }

            let res = ProcessRunner.runShellSync("brew uninstall \(shellQuote(brewFormula))")
            if !res.succeeded {
                fputs("Error: brew uninstall failed:\n\(res.combinedOutput)\n", stderr)
                return 1
            }
            print("macCLIner has been uninstalled.")
            return 0
        }

        // Standalone binary installation
        var pathsToRemove: [String] = []
        var seen: Set<String> = []
        func addIfExists(_ path: String) {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard !std.isEmpty, std != "/", seen.insert(std).inserted else { return }
            if (try? fm.attributesOfItem(atPath: std)) != nil {
                pathsToRemove.append(std)
            }
        }

        addIfExists(selfProt.rawExecutablePath)
        for candidate in ["/usr/local/bin/mcl", "/opt/homebrew/bin/mcl", "\(homePath)/.local/bin/mcl"] {
            let candURL = URL(fileURLWithPath: candidate)
            if (try? fm.attributesOfItem(atPath: candidate)) != nil {
                let target = candURL.resolvingSymlinksInPath().standardizedFileURL.path
                if target == selfProt.resolvedExecutablePath {
                    addIfExists(candidate)
                }
            }
        }
        addIfExists(selfProt.resolvedExecutablePath)
        if hasConfig {
            addIfExists(configDir)
        }

        guard !pathsToRemove.isEmpty else {
            print("Nothing to uninstall.")
            return 0
        }

        print("The following macCLIner files will be removed:")
        for p in pathsToRemove {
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
        for path in pathsToRemove {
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
                "/bin/rm -rf \(quoted)",
                reason: "Administrator privileges required to remove \(privilegedPaths.joined(separator: ", "))."
            )
            guard res.success else {
                fputs("Error: Failed to remove files: \(res.output)\n", stderr)
                return 1
            }
        }

        print("macCLIner has been uninstalled.")
        return 0
    }

    private static func isNewer(latest: String, current: String) -> Bool {
        let l = latest.split(separator: ".").compactMap { Int($0) }
        let c = current.split(separator: ".").compactMap { Int($0) }
        let count = max(l.count, c.count)
        for i in 0..<count {
            let lv = i < l.count ? l[i] : 0
            let cv = i < c.count ? c[i] : 0
            if lv != cv { return lv > cv }
        }
        return false
    }

    private static func extractExpectedSHA256(from text: String, assetName: String) -> String? {
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let parts = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if parts.count == 1 && parts[0].count == 64 {
                return parts[0]
            }
            if parts.count >= 2 && parts[0].count == 64 {
                let file = parts.last?.trimmingCharacters(in: CharacterSet(charactersIn: "*")) ?? ""
                if file == assetName || file.hasSuffix("/\(assetName)") {
                    return parts[0]
                }
            }
        }
        return nil
    }
}
