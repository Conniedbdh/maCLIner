import Foundation
import Testing
@testable import MclCore

@Suite("MclCore Safety & Logic Tests")
struct MclCoreTests {

    @Test("ConfigStore saves and reloads ~/.config/mcl/config.json")
    func configPersistence() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-cfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = ConfigStore(configDirectoryURL: tmpDir)
        #expect(store.current.searchSensitivity == .strict)
        #expect(store.current.confirmBeforeDelete == true)

        store.update { cfg in
            cfg.searchSensitivity = .enhanced
            cfg.brewCleanupOnAppUninstall = true
            cfg.customAppFolders.append("~/Games")
        }

        let reloaded = ConfigStore(configDirectoryURL: tmpDir)
        #expect(reloaded.current.searchSensitivity == .enhanced)
        #expect(reloaded.current.brewCleanupOnAppUninstall == true)
        #expect(reloaded.current.customAppFolders.contains("~/Games"))
    }

    @Test("SelfProtection blocks own binary, Cellar formula, config dir, and brew package names")
    func selfProtectionChecks() {
        let prot = SelfProtection(
            executablePathOverride: "/opt/homebrew/Cellar/macliner/1.0/bin/mcl",
            configDirectoryPath: "/tmp/test-mcl-config"
        )

        #expect(prot.isProtectedPath("/opt/homebrew/Cellar/macliner/1.0/bin/mcl"))
        #expect(prot.isProtectedPath("/opt/homebrew/Cellar/macliner/1.0"))
        #expect(prot.isProtectedPath("/tmp/test-mcl-config"))
        #expect(prot.isProtectedPath("/tmp/test-mcl-config/config.json"))
        #expect(!prot.isProtectedPath("/tmp/some-random-app"))

        #expect(prot.detectedBrewFormula == "macliner")
        #expect(prot.isProtectedBrewPackage("mcl"))
        #expect(prot.isProtectedBrewPackage("macliner"))
        #expect(prot.isProtectedBrewPackage("conniedbdh/tap/macliner"))
        #expect(!prot.isProtectedBrewPackage("ripgrep"))
    }

    @Test("TrashManager blocks critical system paths and self paths")
    func trashManagerSafety() {
        let prot = SelfProtection(executablePathOverride: "/usr/local/bin/mcl", configDirectoryPath: "/tmp/mcl-cfg-test")
        let trash = TrashManager(selfProtection: prot)

        #expect(!trash.isSafeToDelete("/"))
        #expect(!trash.isSafeToDelete("/System/Library/CoreServices/Finder.app"))
        #expect(!trash.isSafeToDelete("/Applications"))
        #expect(!trash.isSafeToDelete("/Library"))
        #expect(!trash.isSafeToDelete("/Library/Application Support"))
        #expect(!trash.isSafeToDelete("\(homePath)/Documents"))
        #expect(!trash.isSafeToDelete("\(homePath)/Library/Caches"))
        #expect(!trash.isSafeToDelete("/usr/local/bin/mcl"))
        #expect(!trash.isSafeToDelete("/tmp/mcl-cfg-test/config.json"))
        #expect(trash.isSafeToDelete("/tmp/safe-dummy-file.txt"))
    }

    @Test("ProcessRunner preserves Apple Silicon Homebrew PATH priority")
    func augmentedPathPriority() {
        let path = ProcessRunner.augmentedEnvironment["PATH"] ?? ""
        let parts = path.split(separator: ":").map(String.init)
        if let brewIdx = parts.firstIndex(of: "/opt/homebrew/bin"),
           let usrLocalIdx = parts.firstIndex(of: "/usr/local/bin") {
            #expect(brewIdx < usrLocalIdx)
        }
    }

    @Test("AppPathsFetcher protects short app names (Arc/OBS) from false substring matches")
    func shortNameBoundaryMatching() {
        let obs = AppInfo(
            path: URL(fileURLWithPath: "/Applications/OBS.app"),
            bundleIdentifier: "com.obsproject.obs-studio",
            appName: "OBS",
            appVersion: "31.0"
        )
        let fetcher = AppPathsFetcher(appInfo: obs, allApps: [obs], sensitivity: .enhanced)

        let obsidianURL = URL(fileURLWithPath: "\(homePath)/Library/Application Support/Obsidian")
        #expect(!fetcher.matchesApp(normalizedItemName: "obsidian", scannedItemURL: obsidianURL))

        let obsURL = URL(fileURLWithPath: "\(homePath)/Library/Application Support/obs-studio")
        #expect(fetcher.matchesApp(normalizedItemName: "obsstudio", scannedItemURL: obsURL))
    }

    @Test("AppPathsFetcher protects shared vendor folders when sibling apps exist")
    func sharedVendorProtection() {
        let chrome = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            appVersion: "130.0"
        )
        let drive = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Google Drive.app"),
            bundleIdentifier: "com.google.drivefs",
            appName: "Google Drive",
            appVersion: "100.0"
        )
        let fetcher = AppPathsFetcher(appInfo: chrome, allApps: [chrome, drive], sensitivity: .deep)

        let googleRoot = URL(fileURLWithPath: "\(homePath)/Library/Application Support/Google")
        #expect(fetcher.isProtectedSystemOrSiblingURL(googleRoot))

        let swiftDataStore = URL(fileURLWithPath: "\(homePath)/Library/Application Support/default.store")
        #expect(fetcher.isProtectedSystemOrSiblingURL(swiftDataStore))
    }

    @Test("OrphanScanner excludes macOS system files and maCLIner itself")
    func orphanScannerGuardrails() {
        let scanner = OrphanScanner(installedApps: [], sensitivity: .strict)

        #expect(scanner.shouldSkipCandidate(
            name: "com.apple.Safari.plist",
            url: URL(fileURLWithPath: "\(homePath)/Library/Preferences/com.apple.Safari.plist")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "org.cups.PrintingPrefs.plist",
            url: URL(fileURLWithPath: "\(homePath)/Library/Preferences/org.cups.PrintingPrefs.plist")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "default.store",
            url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/default.store")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "macliner",
            url: URL(fileURLWithPath: "\(homePath)/Library/Caches/macliner")
        ))
    }

    @Test("FuzzySearch ranks exact prefix matches higher")
    func fuzzySearchRanking() {
        let items = ["Visual Studio Code", "CodeRunner", "Xcode", "VLC"]
        let filtered = fuzzyFilterItems(items, query: "code") { $0 }
        #expect(filtered.first == "CodeRunner")
        #expect(filtered.contains("Visual Studio Code"))
        #expect(filtered.contains("Xcode"))
        #expect(!filtered.contains("VLC"))
    }

    @Test("DevScanner marks Xcode/CLT/System pip packages as read-only protected")
    func pipProtectionClassification() {
        #expect(DevScanner.pipProtectionReason(
            location: "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/lib/python3.9/site-packages"
        ) == "Xcode")
        #expect(DevScanner.pipProtectionReason(
            location: "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.9/lib/python3.9/site-packages"
        ) == "Xcode CLT")
        #expect(DevScanner.pipProtectionReason(
            location: "/System/Library/Frameworks/Python.framework/Versions/Current/lib/python3/site-packages"
        ) == "System")
        #expect(DevScanner.pipProtectionReason(
            location: "\(homePath)/Library/Python/3.9/lib/python/site-packages"
        ) == nil)
        #expect(DevScanner.pipProtectionReason(
            location: "/opt/homebrew/lib/python3.13/site-packages"
        ) == nil)
    }

    @Test("DevScanner extracts concise error lines from verbose pip output")
    func pipErrorExtraction() {
        let permOut = """
        Found existing installation: altgraph 0.17.2
        Uninstalling altgraph-0.17.2:
        ERROR: Exception:
        Traceback (most recent call last):
          File "/path/pip.py", line 10, in run
        PermissionError: [Errno 13] Permission denied: '/Applications/Xcode.app/...'
        WARNING: You are using pip version 21.2.4; however, version 26.0.1 is available.
        """
        #expect(DevScanner.extractPipErrorMessage(permOut).contains("PermissionError"))

        let pep668 = """
        ERROR: externally-managed-environment
        WARNING: You are using pip version 24.0
        """
        #expect(DevScanner.extractPipErrorMessage(pep668) == "ERROR: externally-managed-environment")
    }

    @Test("SudoRunner foreground spawn preserves process group and exit status")
    func sudoForegroundSpawn() {
        let okCode = SudoRunner.spawnForegroundInteractive(
            executable: "/bin/sh",
            arguments: ["-c", "exit 0"]
        )
        #expect(okCode == 0)

        let failCode = SudoRunner.spawnForegroundInteractive(
            executable: "/bin/sh",
            arguments: ["-c", "exit 7"]
        )
        #expect(failCode == 7)

        // Verify child inherits parent's process group (unlike Foundation.Process which isolates pgid)
        let parentPgrp = getpgrp()
        let sameGroupCode = SudoRunner.spawnForegroundInteractive(
            executable: "/usr/bin/python3",
            arguments: ["-c", "import os, sys; sys.exit(0 if os.getpgrp() == \(parentPgrp) else 1)"]
        )
        #expect(sameGroupCode == 0)
    }
}
