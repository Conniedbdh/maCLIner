import Foundation
import Testing
@testable import MclCore
@testable import MclTUI

@Suite("MclCore Safety & Logic Tests")
struct MclCoreTests {

    @Test("ConfigStore saves and reloads ~/.config/mcl/config.json")
    func configPersistence() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-cfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = ConfigStore(configDirectoryURL: tmpDir)
        #expect(store.current.searchSensitivity == .strict)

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
            executablePathOverride: "/opt/homebrew/Cellar/maccliner/1.0/bin/mcl",
            configDirectoryPath: "/tmp/test-mcl-config"
        )

        #expect(prot.isProtectedPath("/opt/homebrew/Cellar/maccliner/1.0/bin/mcl"))
        #expect(prot.isProtectedPath("/opt/homebrew/Cellar/maccliner/1.0"))
        #expect(prot.isProtectedPath("/tmp/test-mcl-config"))
        #expect(prot.isProtectedPath("/tmp/test-mcl-config/config.json"))
        #expect(!prot.isProtectedPath("/tmp/some-random-app"))

        #expect(prot.detectedBrewFormula == "maccliner")
        #expect(prot.isProtectedBrewPackage("mcl"))
        #expect(prot.isProtectedBrewPackage("maccliner"))
        #expect(prot.isProtectedBrewPackage("conniedbdh/tap/maccliner"))
        #expect(!prot.isProtectedBrewPackage("macliner"))
        #expect(!prot.isProtectedBrewPackage("ripgrep"))

        #expect(prot.isProtectedIdentifier("com.conniedbdh.maccliner"))
        #expect(prot.isProtectedIdentifier("com.conniedbdh.mcl"))
        #expect(!prot.isProtectedIdentifier("com.other.macliner"))

        #expect(BrewTap(name: "conniedbdh/maccliner").isSelfProtected)
        #expect(!BrewTap(name: "someone/macliner").isSelfProtected)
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
        let fetcher = AppPathsFetcher(appInfo: chrome, allApps: [chrome, drive], sensitivity: .enhanced)

        let googleRoot = URL(fileURLWithPath: "\(homePath)/Library/Application Support/Google")
        #expect(fetcher.isProtectedSystemOrSiblingURL(googleRoot))

        let swiftDataStore = URL(fileURLWithPath: "\(homePath)/Library/Application Support/default.store")
        #expect(fetcher.isProtectedSystemOrSiblingURL(swiftDataStore))
    }

    @Test("OrphanScanner excludes macOS system files and macCLIner itself")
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
            name: "maccliner",
            url: URL(fileURLWithPath: "\(homePath)/Library/Caches/maccliner")
        ))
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

    @Test("AppPathsFetcher resolves wrapped apps without collapsing to / and protects personal roots")
    func wrappedAppAndPersonalFoldersSafety() {
        let wrappedOuter = AppInfo(
            path: URL(fileURLWithPath: "/Applications/MyiOSApp.app"),
            bundleIdentifier: "com.example.iosapp",
            appName: "MyiOSApp",
            appVersion: "1.0",
            wrapped: true
        )
        let fetcherOuter = AppPathsFetcher(appInfo: wrappedOuter, allApps: [wrappedOuter])
        #expect(fetcherOuter.resolvedTopLevelAppURL().path == "/Applications/MyiOSApp.app")

        let wrappedInner = AppInfo(
            path: URL(fileURLWithPath: "/Applications/MyiOSApp.app/Wrapper/Inner.app"),
            bundleIdentifier: "com.example.iosapp",
            appName: "MyiOSApp",
            appVersion: "1.0",
            wrapped: true
        )
        let fetcherInner = AppPathsFetcher(appInfo: wrappedInner, allApps: [wrappedInner])
        #expect(fetcherInner.resolvedTopLevelAppURL().path == "/Applications/MyiOSApp.app")

        // Locations must not scan ~/Documents or ~/Desktop
        let locs = Locations()
        #expect(!locs.apps.paths.contains("\(homePath)/Documents"))
        #expect(!locs.apps.paths.contains("\(homePath)/Desktop"))

        // Personal & private roots must be protected
        #expect(fetcherOuter.isProtectedSystemOrSiblingURL(URL(fileURLWithPath: "\(homePath)/Movies")))
        #expect(fetcherOuter.isProtectedSystemOrSiblingURL(URL(fileURLWithPath: "\(homePath)/Music")))
        #expect(fetcherOuter.isProtectedSystemOrSiblingURL(URL(fileURLWithPath: "\(homePath)/Pictures")))
        #expect(fetcherOuter.isProtectedSystemOrSiblingURL(URL(fileURLWithPath: "\(homePath)/.ssh")))
        #expect(fetcherOuter.isProtectedSystemOrSiblingURL(URL(fileURLWithPath: "/private/var")))
    }

    @Test("AppPathsFetcher identifies shared vendor containers for safe recursion and supports searchTextContent")
    func vendorContainerAndContentSearch() throws {
        let chrome = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            appVersion: "130.0"
        )
        let fetcherDisabled = AppPathsFetcher(appInfo: chrome, allApps: [chrome], searchTextContent: false)
        let fetcherEnabled = AppPathsFetcher(appInfo: chrome, allApps: [chrome], searchTextContent: true)

        let googleCaches = URL(fileURLWithPath: "\(homePath)/Library/Caches/Google")
        #expect(fetcherDisabled.isProtectedSystemOrSiblingURL(googleCaches))
        #expect(fetcherDisabled.isSharedVendorContainer(googleCaches))

        // Test plist content matching inside a temp LaunchAgents directory
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-content-\(UUID().uuidString)/LaunchAgents", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot.deletingLastPathComponent()) }

        let plistURL = tmpRoot.appendingPathComponent("com.vendor.helper.plist")
        let plistDict: [String: Any] = [
            "Label": "com.vendor.helper",
            "ProgramArguments": ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .binary, options: 0)
        try data.write(to: plistURL)

        #expect(!fetcherDisabled.matchesFileContent(at: plistURL))
        #expect(fetcherEnabled.matchesFileContent(at: plistURL))
    }

    @Test("OrphanScanner resolves UUID containers and preserves short app names in Enhanced mode")
    func orphanUuidContainersAndEnhancedShortNames() throws {
        let tmpContainers = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-orphans-\(UUID().uuidString)/Containers", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpContainers, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpContainers.deletingLastPathComponent()) }

        let installedArc = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Arc.app"),
            bundleIdentifier: "company.thebrowser.Browser",
            appName: "Arc",
            appVersion: "1.0"
        )
        let scanner = OrphanScanner(installedApps: [installedArc], sensitivity: .enhanced)

        // Short app name must stay protected even in Enhanced mode
        let arcSupport = URL(fileURLWithPath: "\(homePath)/Library/Application Support/Arc")
        #expect(scanner.shouldSkipCandidate(name: "Arc", url: arcSupport))

        // UUID container belonging to an installed app -> skipped
        let installedUUID = "11111111-2222-3333-4444-555555555555"
        let installedDir = tmpContainers.appendingPathComponent(installedUUID, isDirectory: true)
        try FileManager.default.createDirectory(at: installedDir, withIntermediateDirectories: true)
        let installedMeta = try PropertyListSerialization.data(
            fromPropertyList: ["MCMMetadataIdentifier": "company.thebrowser.Browser"],
            format: .xml,
            options: 0
        )
        try installedMeta.write(to: installedDir.appendingPathComponent(".com.apple.containermanagerd.metadata.plist"))
        #expect(scanner.shouldSkipCandidate(name: installedUUID, url: installedDir))

        // UUID container belonging to an uninstalled third-party app -> NOT skipped (detected as orphan!)
        let orphanUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let orphanDir = tmpContainers.appendingPathComponent(orphanUUID, isDirectory: true)
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        let orphanMeta = try PropertyListSerialization.data(
            fromPropertyList: ["MCMMetadataIdentifier": "com.removedvendor.ghostapp"],
            format: .xml,
            options: 0
        )
        try orphanMeta.write(to: orphanDir.appendingPathComponent(".com.apple.containermanagerd.metadata.plist"))
        #expect(!scanner.shouldSkipCandidate(name: orphanUUID, url: orphanDir))
    }

    @Test("PKGManager normalizes relative install prefixes and DevScanner handles workspace URIs safely")
    func pkgPrefixAndWorkspaceUriSafety() {
        #expect(PKGManager.normalizeInstallPrefix("") == "/")
        #expect(PKGManager.normalizeInstallPrefix(".") == "/")
        #expect(PKGManager.normalizeInstallPrefix("Applications") == "/Applications/")
        #expect(PKGManager.normalizeInstallPrefix("./Applications") == "/Applications/")
        #expect(PKGManager.normalizeInstallPrefix("/usr/local") == "/usr/local/")

        #expect(DevScanner.parseWorkspaceFileURI("file:///Users/test/My%20App") == "/Users/test/My App")
        #expect(DevScanner.parseWorkspaceFileURI("file://localhost/Users/test/Proj") == "/Users/test/Proj")
        #expect(DevScanner.parseWorkspaceFileURI("vscode-remote://ssh-remote+box/home/dev") == nil)
        #expect(DevScanner.isOnUnmountedExternalVolume("/Volumes/NonExistentExternalDrive999/Project"))
        #expect(!DevScanner.isOnUnmountedExternalVolume("/Users/test/Project"))

        let trash = TrashManager()
        #expect(!trash.isSafeToDelete("/private/var"))
        #expect(!trash.isSafeToDelete("/private/etc"))
        #expect(!trash.isSafeToDelete("\(homePath)/.ssh"))
    }

    // MARK: - Phase 1 Regression Tests

    @Test("MclConfig decodes legacy config.json containing removed confirmBeforeDelete key")
    func legacyConfigDecodesConfirmBeforeDelete() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-legacy-cfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let legacyJSON = """
        {
          "brewCleanupOnAppUninstall": true,
          "confirmBeforeDelete": false,
          "customAppFolders": ["/Applications", "~/Apps"],
          "searchSensitivity": "enhanced",
          "searchTextContent": true
        }
        """
        let configURL = tmpDir.appendingPathComponent("config.json")
        try legacyJSON.write(to: configURL, atomically: true, encoding: .utf8)

        let decoded = try JSONDecoder().decode(MclConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.searchSensitivity == .enhanced)
        #expect(decoded.searchTextContent == true)
        #expect(decoded.brewCleanupOnAppUninstall == true)
        #expect(decoded.customAppFolders == ["/Applications", "~/Apps"])

        let store = ConfigStore(configDirectoryURL: tmpDir)
        #expect(store.current == decoded)
    }

    @Test("TrashManager 4-layer validator blocks protected subtrees, container roots, malformed inputs, symlinks, ancestors, and enforces PKG receipt allowlist")
    func trashManagerFourLayerProtection() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-trash-4layer-\(UUID().uuidString)", isDirectory: true)
        let customConfigParent = tmpRoot.appendingPathComponent("cfg-parent", isDirectory: true)
        let customConfigDir = customConfigParent.appendingPathComponent("mcl", isDirectory: true)
        try FileManager.default.createDirectory(at: customConfigDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let prot = SelfProtection(
            executablePathOverride: "/usr/local/bin/mcl",
            configDirectoryPath: customConfigDir.path
        )
        let trash = TrashManager(selfProtection: prot)

        // Layer A: protected subtrees & descendants
        let blockedSubtreePaths = [
            "/etc/hosts",
            "/private/etc/hosts",
            "/usr/bin/ls",
            "\(homePath)/.ssh/id_rsa",
            "\(homePath)/Library/Keychains/login.keychain-db",
            "\(homePath)/Library/Mobile Documents/iCloud~doc",
            "\(homePath)/Documents/file.txt",
            "\(homePath)/Library/Developer/Xcode/Archives/foo.xcarchive",
            "\(homePath)/.ollama/models/x",
            "\(homePath)/.claude/history.jsonl",
            "\(homePath)/.local/bin/mcl"
        ]
        for path in blockedSubtreePaths {
            #expect(!trash.isSafeToDelete(path), "Expected Layer A subtree path to be blocked: \(path)")
        }

        // Layer B: exact container roots
        let blockedContainerRoots = [
            "/",
            "/tmp",
            "/private/tmp",
            "\(homePath)/Library/Caches",
            "\(homePath)/Library/Application Support",
            "/usr/local",
            "/usr/local/bin"
        ]
        for path in blockedContainerRoots {
            #expect(!trash.isSafeToDelete(path), "Expected Layer B root path to be blocked: \(path)")
        }
        // Narrow /usr/local/* child exception (non-self)
        #expect(trash.isSafeToDelete("/usr/local/share/example-tool/readme.txt"))

        // Layer 1: trailing slash, dot-dot normalization, relative paths, control characters
        #expect(!trash.isSafeToDelete("/etc/"))
        #expect(!trash.isSafeToDelete("/private/etc/"))
        #expect(!trash.isSafeToDelete("/tmp/../etc/hosts"))
        #expect(!trash.isSafeToDelete("etc/hosts"))
        #expect(!trash.isSafeToDelete(""))
        #expect(!trash.isSafeToDelete("/tmp/safe\0evil"))
        #expect(!trash.isSafeToDelete("/tmp/safe\nevil"))
        #expect(!trash.isSafeToDelete("/tmp/safe\revil"))

        // Layer 2: symlink-to-protected-path detection (live symlink & dangling symlink)
        let linkToHosts = tmpRoot.appendingPathComponent("hosts-link")
        try FileManager.default.createSymbolicLink(atPath: linkToHosts.path, withDestinationPath: "/etc/hosts")
        #expect(!trash.isSafeToDelete(linkToHosts.path))

        let danglingToSSH = tmpRoot.appendingPathComponent("dangling-ssh-link")
        try FileManager.default.createSymbolicLink(
            atPath: danglingToSSH.path,
            withDestinationPath: "\(homePath)/.ssh/nonexistent_private_key"
        )
        #expect(!trash.isSafeToDelete(danglingToSSH.path))

        // Layer 3c: bidirectional containsProtectedPath ancestor protection
        #expect(trash.containsProtectedPath("\(homePath)/.ollama"))
        #expect(!trash.isSafeToDelete("\(homePath)/.ollama"))
        #expect(trash.containsProtectedPath("\(homePath)/Library/Developer/Xcode"))
        #expect(!trash.isSafeToDelete("\(homePath)/Library/Developer/Xcode"))
        #expect(trash.containsProtectedPath("\(homePath)/Library/Application Support/MobileSync"))
        #expect(!trash.isSafeToDelete("\(homePath)/Library/Application Support/MobileSync"))
        #expect(trash.containsProtectedPath(customConfigParent.path))
        #expect(!trash.isSafeToDelete(customConfigParent.path))
        #expect(!trash.containsProtectedPath("/tmp/mcl-unrelated-safe-dir"))

        // Third-party PKG receipt opt-in allowlist vs com.apple.* / self-protected / directory blocked
        #expect(!trash.isSafeToDelete("/private/var/db/receipts/com.example.tool.plist"))
        #expect(trash.isSafeToDelete("/private/var/db/receipts/com.example.tool.plist", allowThirdPartyPkgReceipts: true))
        #expect(trash.isSafeToDelete("/private/var/db/receipts/com.example.tool.bom", allowThirdPartyPkgReceipts: true))
        #expect(trash.isSafeToDelete("/var/db/receipts/com.example.tool.plist", allowThirdPartyPkgReceipts: true))
        #expect(!trash.isSafeToDelete("/private/var/db/receipts/com.apple.pkg.Core.plist", allowThirdPartyPkgReceipts: true))
        #expect(!trash.isSafeToDelete("/private/var/db/receipts/com.conniedbdh.maccliner.plist", allowThirdPartyPkgReceipts: true))
        #expect(!trash.isSafeToDelete("/private/var/db/receipts", allowThirdPartyPkgReceipts: true))
        #expect(!trash.isSafeToDelete("/private/var/db/receipts/com.example.tool.txt", allowThirdPartyPkgReceipts: true))
    }

    @Test("TrashManager.trashDirectoryContents refuses symlink directories without touching target contents")
    func trashDirectoryContentsRefusesSymlink() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-symdir-\(UUID().uuidString)", isDirectory: true)
        let realDir = tmpRoot.appendingPathComponent("real-target", isDirectory: true)
        let secretFile = realDir.appendingPathComponent("important.txt")
        let linkDir = tmpRoot.appendingPathComponent("symlink-dir")

        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try "do not delete".write(to: secretFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: linkDir.path, withDestinationPath: realDir.path)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let trash = TrashManager()
        let resNoSlash = trash.trashDirectoryContents(at: linkDir.path)
        #expect(!resNoSlash.success)
        #expect(resNoSlash.trashedCount == 0)

        let resWithSlash = trash.trashDirectoryContents(at: linkDir.path + "/")
        #expect(!resWithSlash.success)
        #expect(resWithSlash.trashedCount == 0)

        #expect(FileManager.default.fileExists(atPath: secretFile.path))
    }

    @Test("TrashManager assigns case-insensitive collision-free destinations and chunks oversized privileged moves")
    func trashDestinationCollisionsAndChunking() throws {
        let tmpBundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpBundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpBundle) }

        let sources = [
            URL(fileURLWithPath: "/tmp/a/foo"),
            URL(fileURLWithPath: "/tmp/b/foo-1"),
            URL(fileURLWithPath: "/tmp/c/foo"),
            URL(fileURLWithPath: "/tmp/d/Foo"),
            URL(fileURLWithPath: "/tmp/e/FOO")
        ]
        let pairs = TrashManager.assignCollisionFreeDestinations(for: sources, in: tmpBundle.path)
        #expect(pairs.count == 5)

        let destNames = pairs.map { URL(fileURLWithPath: $0.dest).lastPathComponent }
        let lowerNames = Set(destNames.map { $0.lowercased() })
        #expect(lowerNames.count == 5)
        #expect(destNames[0] == "foo")
        #expect(destNames[1] == "foo-1")
        #expect(destNames[2] == "foo-2")

        // Chunking by pair count (350 items -> 150, 150, 50)
        let manyPairs: [(sourcePath: String, dest: String)] = (0..<350).map { i in
            ("/tmp/src/item-\(i)", "\(tmpBundle.path)/item-\(i)")
        }
        let countChunks = TrashManager.chunkPrivilegedMoves(manyPairs)
        #expect(countChunks.count == 3)
        #expect(countChunks[0].count == 150)
        #expect(countChunks[1].count == 150)
        #expect(countChunks[2].count == 50)
        #expect(countChunks.allSatisfy { chunk in chunk.allSatisfy { $0.hasPrefix("/bin/mv -- ") } })

        // Chunking by byte cap
        let longSegment = String(repeating: "a", count: 200)
        let longPairs: [(sourcePath: String, dest: String)] = (0..<12).map { i in
            ("/tmp/\(longSegment)/file-\(i)", "\(tmpBundle.path)/\(longSegment)-dst-\(i)")
        }
        let byteChunks = TrashManager.chunkPrivilegedMoves(longPairs, maxPairsPerChunk: 150, maxCommandBytes: 1024)
        #expect(byteChunks.count > 1)
        #expect(byteChunks.flatMap { $0 }.count == 12)
    }

    @Test("SelfProtection protects ~/.local/bin and custom configDirectoryPath bidirectionally")
    func selfProtectionLocalBinAndCustomConfig() {
        let prot = SelfProtection(
            executablePathOverride: "/usr/local/bin/mcl",
            configDirectoryPath: "/tmp/mcl-custom-root/nested/config"
        )
        #expect(prot.configDirectoryPath == "/tmp/mcl-custom-root/nested/config")
        #expect(prot.isProtectedPath("\(homePath)/.local/bin"))
        #expect(prot.isProtectedPath("\(homePath)/.local/bin/mcl"))
        #expect(prot.isProtectedPath("\(homePath)/.local"))
        #expect(prot.containsProtectedPath("\(homePath)/.local"))
        #expect(prot.isProtectedPath("/tmp/mcl-custom-root/nested/config"))
        #expect(prot.isProtectedPath("/tmp/mcl-custom-root/nested/config/config.json"))
        #expect(prot.isProtectedPath("/tmp/mcl-custom-root"))
        #expect(prot.containsProtectedPath("/tmp/mcl-custom-root"))
        #expect(!prot.isProtectedPath("/tmp/mcl-other-root"))
    }

    @Test("PKGManager preserves paths containing ._ in directories, skips ._ AppleDouble basenames, and excludes shared BOM files")
    func pkgManagerBOMParsingAndSharedFiltering() {
        let bomOutput = """
        .
        ./Library/Application Support/foo._bar/tool.dylib
        ./Library/Application Support/foo._bar/._tool.dylib
        ./usr/local/share/my._plugin/data.txt
        ./usr/local/bin/._hidden_resource_fork
        ./Applications/.DS_Store
        ./usr/local/bin/mytool
        """
        let parsed = PKGManager.parseBOMListing(bomOutput, installPrefix: "/")
        #expect(parsed.contains("/Library/Application Support/foo._bar/tool.dylib"))
        #expect(parsed.contains("/usr/local/share/my._plugin/data.txt"))
        #expect(parsed.contains("/usr/local/bin/mytool"))
        #expect(!parsed.contains("/Library/Application Support/foo._bar/._tool.dylib"))
        #expect(!parsed.contains("/usr/local/bin/._hidden_resource_fork"))
        #expect(!parsed.contains("/Applications/.DS_Store"))

        let sharedKey = PKGManager.canonicalBOMPathKey("/usr/local/lib/libshared.dylib")
        let ownKey = PKGManager.canonicalBOMPathKey("/usr/local/lib/libmine.dylib")
        let firmlinkKey = PKGManager.canonicalBOMPathKey("/var/opt/shared.dat")
        #expect(firmlinkKey == PKGManager.canonicalBOMPathKey("/private/var/opt/shared.dat"))

        let sharedIndex: [String: Set<String>] = [
            sharedKey: ["com.other.runtime"],
            ownKey: ["com.target.pkg"],
            firmlinkKey: ["com.other.runtime", "com.target.pkg"]
        ]
        let candidates = [
            "/usr/local/lib/libshared.dylib",
            "/usr/local/lib/libmine.dylib",
            "/private/var/opt/shared.dat",
            "/usr/local/bin/unique-tool"
        ]
        let (unshared, skipped) = PKGManager.filterUnsharedFiles(
            candidates,
            excludingPackageId: "com.target.pkg",
            sharedBOMIndex: sharedIndex
        )
        #expect(skipped == 2)
        #expect(unshared == ["/usr/local/lib/libmine.dylib", "/usr/local/bin/unique-tool"])
    }

    @Test("AppCondition.matches enforces strict bundle ID equality and explicit prefixes only")
    func appConditionStrictMatching() {
        let conditions = SearchConditions.appConditions()
        let vscode = conditions.first(where: { $0.rawBundleId == "com.microsoft.vscode" })
        let firefox = conditions.first(where: { $0.rawBundleId == "org.mozilla.firefox" })
        let jetbrains = conditions.first(where: { $0.bundleIdPrefixes.contains("com.jetbrains.") })

        #expect(vscode != nil)
        #expect(firefox != nil)
        #expect(jetbrains != nil)

        #expect(vscode?.matches(bundleIdentifier: "com.microsoft.VSCode") == true)
        #expect(vscode?.matches(bundleIdentifier: "com.microsoft.VSCodeInsiders") == false)

        #expect(firefox?.matches(bundleIdentifier: "org.mozilla.firefox") == true)
        #expect(firefox?.matches(bundleIdentifier: "org.mozilla.firefox.nightly") == false)

        #expect(jetbrains?.matches(bundleIdentifier: "com.jetbrains.intellij") == true)
        #expect(jetbrains?.matches(bundleIdentifier: "com.jetbrains.pycharm") == true)
        #expect(jetbrains?.matches(bundleIdentifier: "com.other.jetbrains") == false)
    }

    @Test("AppPathsFetcher protects sibling variants (VSCode/Firefox) and does not recurse into sibling app folders")
    func appPathsFetcherSiblingProtectionAndNoRecursion() async throws {
        let vscode = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"),
            bundleIdentifier: "com.microsoft.VSCode",
            appName: "Visual Studio Code",
            appVersion: "1.95"
        )
        let vscodeInsiders = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Visual Studio Code - Insiders.app"),
            bundleIdentifier: "com.microsoft.VSCodeInsiders",
            appName: "Visual Studio Code - Insiders",
            appVersion: "1.96"
        )
        let firefox = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Firefox.app"),
            bundleIdentifier: "org.mozilla.firefox",
            appName: "Firefox",
            appVersion: "132.0"
        )
        let firefoxNightly = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Firefox Nightly.app"),
            bundleIdentifier: "org.mozilla.firefox.nightly",
            appName: "Firefox Nightly",
            appVersion: "134.0"
        )
        let cursor = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Cursor.app"),
            bundleIdentifier: "com.todesktop.230313mzl4w4u92",
            appName: "Cursor",
            appVersion: "0.44"
        )
        let obsidian = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Obsidian.app"),
            bundleIdentifier: "md.obsidian",
            appName: "Obsidian",
            appVersion: "1.7"
        )
        let slack = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Slack.app"),
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            appName: "Slack",
            appVersion: "4.40"
        )
        let allApps = [vscode, vscodeInsiders, firefox, firefoxNightly, cursor, obsidian, slack]

        // Uninstalling VS Code Insiders must protect stable VS Code Application Support/Code & plist
        let insidersFetcher = AppPathsFetcher(
            appInfo: vscodeInsiders,
            allApps: allApps,
            sensitivity: .enhanced,
            steamGames: []
        )
        #expect(insidersFetcher.isProtectedSystemOrSiblingURL(
            URL(fileURLWithPath: "\(homePath)/Library/Application Support/Code")
        ))
        #expect(insidersFetcher.isProtectedSystemOrSiblingURL(
            URL(fileURLWithPath: "\(homePath)/Library/Application Support/Code/User/settings.json")
        ))
        #expect(insidersFetcher.isProtectedSystemOrSiblingURL(
            URL(fileURLWithPath: "\(homePath)/Library/Preferences/com.microsoft.VSCode.plist")
        ))
        #expect(!insidersFetcher.isProtectedSystemOrSiblingURL(
            URL(fileURLWithPath: "\(homePath)/Library/Application Support/Code - Insiders")
        ))

        // Uninstalling Firefox Nightly must protect stable Firefox
        let nightlyFetcher = AppPathsFetcher(
            appInfo: firefoxNightly,
            allApps: allApps,
            sensitivity: .enhanced,
            steamGames: []
        )
        #expect(nightlyFetcher.isProtectedSystemOrSiblingURL(
            URL(fileURLWithPath: "\(homePath)/Library/Application Support/Firefox")
        ))
        #expect(nightlyFetcher.isProtectedSystemOrSiblingURL(
            URL(fileURLWithPath: "\(homePath)/Library/Preferences/org.mozilla.firefox.plist")
        ))
        #expect(!nightlyFetcher.isProtectedSystemOrSiblingURL(
            URL(fileURLWithPath: "\(homePath)/Library/Preferences/org.mozilla.firefox.nightly.plist")
        ))

        // End-to-end recursion guard: scanning a mock Library root must NOT recurse into Cursor, Obsidian, or Slack
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-sibling-rec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let targetApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/TargetWidget.app"),
            bundleIdentifier: "com.example.targetwidget",
            appName: "TargetWidget",
            appVersion: "1.0"
        )
        for siblingName in ["Cursor", "Obsidian", "Slack"] {
            let siblingDir = tmpRoot.appendingPathComponent(siblingName, isDirectory: true)
            try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)
            try "nested".write(
                to: siblingDir.appendingPathComponent("targetwidget-plugin.json"),
                atomically: true,
                encoding: .utf8
            )
        }
        let ownDir = tmpRoot.appendingPathComponent("TargetWidget", isDirectory: true)
        try FileManager.default.createDirectory(at: ownDir, withIntermediateDirectories: true)
        try "own".write(to: ownDir.appendingPathComponent("state.json"), atomically: true, encoding: .utf8)

        var customLocs = Locations()
        customLocs.apps.paths = [tmpRoot.path]
        let recFetcher = AppPathsFetcher(
            appInfo: targetApp,
            allApps: allApps + [targetApp],
            locations: customLocs,
            sensitivity: .enhanced,
            steamGames: []
        )
        let foundPaths = await recFetcher.findRelatedFiles().map(\.url.path)
        #expect(foundPaths.contains(ownDir.path))
        #expect(!foundPaths.contains(where: { $0.contains("/Cursor/") || $0.hasSuffix("/Cursor") }))
        #expect(!foundPaths.contains(where: { $0.contains("/Obsidian/") || $0.hasSuffix("/Obsidian") }))
        #expect(!foundPaths.contains(where: { $0.contains("/Slack/") || $0.hasSuffix("/Slack") }))
    }

    @Test("AppPathsFetcher validates bundle IDs, safeLettersOnlyName, and non-dataless regular files")
    func bundleIdAndLettersOnlyHardening() throws {
        #expect(!AppPathsFetcher.isValidBundleIdentifier("a.b"))
        #expect(!AppPathsFetcher.isValidBundleIdentifier("ab"))
        #expect(!AppPathsFetcher.isValidBundleIdentifier("com."))
        #expect(!AppPathsFetcher.isValidBundleIdentifier(".app"))
        #expect(!AppPathsFetcher.isValidBundleIdentifier("com.a.b"))
        #expect(!AppPathsFetcher.isValidBundleIdentifier("com.bad/id"))
        #expect(AppPathsFetcher.isValidBundleIdentifier("com.example.app"))
        #expect(AppPathsFetcher.isValidBundleIdentifier("org.mozilla.firefox"))

        #expect(AppPathsFetcher.safeLettersOnlyName(formattedAppName: "1password") == nil)
        #expect(AppPathsFetcher.safeLettersOnlyName(formattedAppName: "notes2") == nil)
        #expect(AppPathsFetcher.safeLettersOnlyName(formattedAppName: "code2") == nil)
        #expect(AppPathsFetcher.safeLettersOnlyName(formattedAppName: "app2") == nil)
        #expect(AppPathsFetcher.safeLettersOnlyName(formattedAppName: "foo2bar") == nil)
        #expect(AppPathsFetcher.safeLettersOnlyName(formattedAppName: "slack") == nil)
        #expect(AppPathsFetcher.safeLettersOnlyName(formattedAppName: "photoshop2026") == "photoshop")

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-regfile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let regFile = tmpRoot.appendingPathComponent("sample.plist")
        try "hello".write(to: regFile, atomically: true, encoding: .utf8)
        let symFile = tmpRoot.appendingPathComponent("sym.plist")
        try FileManager.default.createSymbolicLink(atPath: symFile.path, withDestinationPath: regFile.path)

        let regRes = AppPathsFetcher.isRegularNonDatalessFile(atPath: regFile.path)
        #expect(regRes.isRegular)
        #expect(regRes.size == 5)
        #expect(!AppPathsFetcher.isRegularNonDatalessFile(atPath: symFile.path).isRegular)
        #expect(!AppPathsFetcher.isRegularNonDatalessFile(atPath: tmpRoot.path).isRegular)
    }

    @Test("SteamLibraryScanner and OrphanScanner protect installed Steam games (RimWorld) and /Applications/Utilities while flagging real orphans")
    func steamLibraryAndUtilitiesOrphanProtection() throws {
        // 1. VDF parsing (modern nested + legacy numeric + spaces)
        let sampleVDF = """
        "libraryfolders"
        {
            "0"
            {
                "path"      "/Users/tester/Library/Application Support/Steam"
                "label"     ""
            }
            "1"
            {
                "path"      "/Volumes/External SSD/SteamLibrary"
            }
            "2"     "/Volumes/LegacyDrive/Steam Games"
        }
        """
        let libPaths = SteamLibraryScanner.parseLibraryFoldersVDF(sampleVDF)
        #expect(libPaths == [
            "/Users/tester/Library/Application Support/Steam",
            "/Volumes/External SSD/SteamLibrary",
            "/Volumes/LegacyDrive/Steam Games"
        ])

        // 2. ACF parsing
        let rimworldACF = """
        "AppState"
        {
            "appid"         "294100"
            "Universe"      "1"
            "name"          "RimWorld"
            "StateFlags"    "4"
            "installdir"    "RimWorld"
        }
        """
        let manifest = SteamLibraryScanner.parseAppManifestACF(rimworldACF)
        #expect(manifest?.appId == "294100")
        #expect(manifest?.name == "RimWorld")
        #expect(manifest?.installDir == "RimWorld")

        // 3. End-to-end fake Steam library scan for RimWorld
        let tmpSteam = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-steam-\(UUID().uuidString)", isDirectory: true)
        let steamapps = tmpSteam.appendingPathComponent("steamapps", isDirectory: true)
        let rimworldContents = steamapps
            .appendingPathComponent("common/RimWorld/RimWorldMac.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: rimworldContents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpSteam) }

        try rimworldACF.write(
            to: steamapps.appendingPathComponent("appmanifest_294100.acf"),
            atomically: true,
            encoding: .utf8
        )
        let rimworldPlist: [String: Any] = [
            "CFBundleIdentifier": "unity.Ludeon Studios.RimWorld by Ludeon Studios",
            "CFBundleName": "RimWorld by Ludeon Studios",
            "CFBundleExecutable": "RimWorldMac"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: rimworldPlist, format: .xml, options: 0)
        try plistData.write(to: rimworldContents.appendingPathComponent("Info.plist"))

        let discoveredGames = SteamLibraryScanner.scanLibrary(at: tmpSteam.path)
        #expect(discoveredGames.count == 1)
        #expect(discoveredGames[0].name == "RimWorld")
        #expect(discoveredGames[0].companies.contains("Ludeon Studios"))

        // 4. OrphanScanner protects RimWorld & /Applications/Utilities apps while still flagging real orphans
        let utilApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Utilities/CustomDiagUtility.app"),
            bundleIdentifier: "com.example.customdiagutility",
            appName: "CustomDiagUtility",
            appVersion: "1.0"
        )
        let scanner = OrphanScanner(
            installedApps: [],
            sensitivity: .enhanced,
            utilitiesApps: [utilApp],
            steamGames: discoveredGames
        )

        #expect(scanner.shouldSkipCandidate(
            name: "unity.Ludeon Studios.RimWorld by Ludeon Studios.plist",
            url: URL(fileURLWithPath: "\(homePath)/Library/Preferences/unity.Ludeon Studios.RimWorld by Ludeon Studios.plist")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "RimWorld by Ludeon Studios",
            url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/RimWorld by Ludeon Studios")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "Ludeon Studios",
            url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/Ludeon Studios")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "com.ludeon.rimworld",
            url: URL(fileURLWithPath: "\(homePath)/Library/Caches/com.ludeon.rimworld")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "com.example.customdiagutility.plist",
            url: URL(fileURLWithPath: "\(homePath)/Library/Preferences/com.example.customdiagutility.plist")
        ))

        // Unrelated uninstalled apps & Unity games must still be flagged as orphans
        #expect(!scanner.shouldSkipCandidate(
            name: "unity.RemovedStudio.GhostGame.plist",
            url: URL(fileURLWithPath: "\(homePath)/Library/Preferences/unity.RemovedStudio.GhostGame.plist")
        ))
        #expect(!scanner.shouldSkipCandidate(
            name: "com.uninstalledvendor.phantomapp.plist",
            url: URL(fileURLWithPath: "\(homePath)/Library/Preferences/com.uninstalledvendor.phantomapp.plist")
        ))
    }

    @Test("ProcessRunner hardens systemEnvironment and augmentedEnvironment PATH ordering")
    func processRunnerPathHardening() {
        #expect(ProcessRunner.systemEnvironment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")

        let augPath = ProcessRunner.augmentedEnvironment["PATH"] ?? ""
        let parts = augPath.split(separator: ":").map(String.init)
        #expect(!parts.contains("."))
        #expect(parts.allSatisfy { $0.hasPrefix("/") })

        let usrBinIdx = parts.firstIndex(of: "/usr/bin")
        let localBinIdx = parts.firstIndex(of: "\(homePath)/.local/bin")
        #expect(usrBinIdx != nil)
        #expect(localBinIdx != nil)
        if let u = usrBinIdx, let l = localBinIdx {
            #expect(u < l)
        }
    }

    @Test("HomebrewService.requiresInteractiveSudo rejects password-manager names and matches real sudo prompts")
    func homebrewInteractiveSudoDetection() {
        // False-positive rejection
        #expect(!HomebrewService.requiresInteractiveSudo(output: "Error: Cask '1password' is already installed."))
        #expect(!HomebrewService.requiresInteractiveSudo(output: "Error: Failed to install KeePassXC password manager."))
        #expect(!HomebrewService.requiresInteractiveSudo(output: "Caveats: Enter your 1Password vault password when prompted."))
        #expect(!HomebrewService.requiresInteractiveSudo(output: "Error: No available formula with the name \"sudo-helper\"."))

        // True sudo/password prompt matching
        #expect(HomebrewService.requiresInteractiveSudo(output: "sudo: a terminal is required to read the password; either use the -S option to read from standard input or configure an askpass helper"))
        #expect(HomebrewService.requiresInteractiveSudo(output: "sudo: a password is required"))
        #expect(HomebrewService.requiresInteractiveSudo(output: "[sudo] password for user:"))
        #expect(HomebrewService.requiresInteractiveSudo(output: "==> Running installer for pkg\nPassword:"))
    }

    @Test("LaunchServiceItem reports UNKNOWN (sudo) state accurately when root status is unavailable")
    func launchServiceUnknownState() {
        let unknownDaemon = LaunchServiceItem(
            label: "com.example.daemon",
            path: "/Library/LaunchDaemons/com.example.daemon.plist",
            domain: "global",
            status: "Unknown (sudo)",
            pid: nil,
            type: .daemon,
            bundlePath: nil,
            loadState: .unknown
        )
        #expect(unknownDaemon.statusSummary == "UNKNOWN (sudo)")
        #expect(unknownDaemon.isLoadStatusUnknown == true)
        #expect(unknownDaemon.isLoaded == false)
        #expect(unknownDaemon.launchctlNeedsRoot == true)

        // Verify fallback inference when loadState is omitted
        let inferredUnknown = LaunchServiceItem(
            label: "com.example.daemon2",
            path: "/Library/LaunchDaemons/com.example.daemon2.plist",
            domain: "global",
            status: "Unknown (sudo)",
            pid: nil,
            type: .daemon,
            bundlePath: nil
        )
        #expect(inferredUnknown.loadState == .unknown)
        #expect(inferredUnknown.statusSummary == "UNKNOWN (sudo)")
        #expect(inferredUnknown.isLoadStatusUnknown == true)

        let unloadedAgent = LaunchServiceItem(
            label: "com.example.agent",
            path: "\(homePath)/Library/LaunchAgents/com.example.agent.plist",
            domain: "user",
            status: "Not Loaded",
            pid: nil,
            type: .agent,
            bundlePath: nil
        )
        #expect(unloadedAgent.loadState == .unloaded)
        #expect(unloadedAgent.statusSummary == "UNLOADED")
        #expect(!unloadedAgent.isLoadStatusUnknown)
    }

    // MARK: - Phase 2 Verification Tests

    @Test("deduplicateBatchRelatedFiles collapses APFS case-insensitive duplicates and ancestor-covered children, and totalSizeOnDisk avoids double-counting hardlinks")
    func batchDeduplicationAndHardlinkSize() throws {
        let items: [AppRelatedFile] = [
            AppRelatedFile(url: URL(fileURLWithPath: "/tmp/BatchApp/Support/child.db"), category: .applicationSupport, size: 100),
            AppRelatedFile(url: URL(fileURLWithPath: "/tmp/BatchApp/Support"), category: .applicationSupport, size: 500),
            AppRelatedFile(url: URL(fileURLWithPath: "/tmp/batchapp/support/"), category: .applicationSupport, size: 500),
            AppRelatedFile(url: URL(fileURLWithPath: "/tmp/BatchApp/Support/nested/deep.log"), category: .logs, size: 50),
            AppRelatedFile(url: URL(fileURLWithPath: "/tmp/BatchApp/Prefs.plist"), category: .preferences, size: 20),
            AppRelatedFile(url: URL(fileURLWithPath: "/tmp/BATCHAPP/prefs.plist"), category: .preferences, size: 20),
        ]

        let deduped = deduplicateBatchRelatedFiles(items)
        #expect(deduped.map(\.url.path) == [
            "/tmp/BatchApp/Support",
            "/tmp/BatchApp/Prefs.plist"
        ])

        // Hardlink size deduplication
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-hardlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let origFile = tmpDir.appendingPathComponent("original.bin")
        let linkFile = tmpDir.appendingPathComponent("hardlink.bin")
        let payload = Data(repeating: 0x5A, count: 65_536)
        try payload.write(to: origFile)

        let sizeSingle = totalSizeOnDisk(for: tmpDir)
        #expect(sizeSingle >= 65_536)

        let linkRC = link(origFile.path, linkFile.path)
        #expect(linkRC == 0)

        let sizeWithHardlink = totalSizeOnDisk(for: tmpDir)
        #expect(sizeWithHardlink == sizeSingle)
    }

    @Test("TrashManager writes user-owned restore-paths.txt, preflights immutable bundles, and PluginScanner restricts Audio extensions")
    func trashManifestPreflightAndPluginAudioFilter() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-trash-p2-\(UUID().uuidString)", isDirectory: true)
        let bundleDir = tmpRoot.appendingPathComponent("bundle", isDirectory: true)
        let sampleDir = tmpRoot.appendingPathComponent("sample-bundle", isDirectory: true)
        let lockedFile = sampleDir.appendingPathComponent("locked.dat")
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        try "hello".write(to: lockedFile, atomically: true, encoding: .utf8)
        defer {
            _ = chflags(lockedFile.path, 0)
            try? FileManager.default.removeItem(at: tmpRoot)
        }

        // 1. restore-paths.txt manifest
        let manifestURL = try TrashManager.writeRestorePathsManifest(
            entries: [
                (destName: "Demo.app", originalPath: "/Applications/Demo.app"),
                (destName: "demo-1.plist", originalPath: "\(homePath)/Library/Preferences/com.example.demo.plist")
            ],
            in: bundleDir.path
        )
        let manifestContent = try String(contentsOf: manifestURL, encoding: .utf8)
        #expect(manifestContent == "Demo.app -> /Applications/Demo.app\ndemo-1.plist -> \(homePath)/Library/Preferences/com.example.demo.plist\n")

        var st = stat()
        #expect(lstat(manifestURL.path, &st) == 0)
        #expect(st.st_uid == getuid())
        let mode = st.st_mode & 0o777
        #expect((mode & 0o002) == 0)
        #expect(mode == 0o600 || mode == 0o644)

        // 2. checkBundleRemovable preflight
        #expect(TrashManager.shared.checkBundleRemovable(at: sampleDir) == .removable)

        let flagRC = chflags(lockedFile.path, UInt32(UF_IMMUTABLE))
        #expect(flagRC == 0)
        let blockedCheck = TrashManager.shared.checkBundleRemovable(at: sampleDir)
        if case .blocked = blockedCheck {
            // Expected
        } else {
            Issue.record("Expected .blocked for immutable item inside dir, got \(blockedCheck)")
        }
        #expect(chflags(lockedFile.path, 0) == 0)

        // User-owned read-only (0o444) files inside a writable directory must stay `.removable` (e.g. Go modcache)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: lockedFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lockedFile.path) }
        #expect(TrashManager.shared.checkBundleRemovable(at: sampleDir) == .removable)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lockedFile.path)

        // 3. PluginScanner Audio extension allowlist + Motion Templates guard
        let validAudio = [
            "Synth.component", "EQ.vst", "Reverb.vst3", "Comp.dpm",
            "Delay.aaxplugin", "Driver.bundle", "Filter.lv2", "Meter.clap"
        ]
        for fileName in validAudio {
            let url = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/Components/\(fileName)")
            #expect(PluginScanner.matchesCategoryExtension(url, category: "Audio"), "Expected Audio allowlist to accept \(fileName)")
        }
        let invalidAudio = ["ReadMe.txt", "cover.png", ".DS_Store", "Manual.pdf"]
        for fileName in invalidAudio {
            let url = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/Components/\(fileName)")
            #expect(!PluginScanner.matchesCategoryExtension(url, category: "Audio"), "Expected Audio allowlist to reject \(fileName)")
        }

        let motionPaths = Locations().plugins.subcategories["Motion Templates"] ?? []
        #expect(!motionPaths.contains(where: { $0.contains("Movies/Motion Templates") }))
    }

    @Test("TUI sanitizeDisplayName, filterRowIndices, and validateCustomAppFolder enforce safety and Cyrillic fidelity")
    func tuiSanitizerFilterAndValidation() {
        // 1. sanitizeDisplayName
        let dirty = "\u{1B}[31mRed\u{1B}[0m \u{1B}]0;title\u{07}Safe\u{00}\u{07}\n\r\t\u{85}\u{9B} \u{202E}gpj.exe\u{2066} Привет мир"
        let clean = sanitizeDisplayName(dirty)
        #expect(clean == "Red Safe gpj.exe Привет мир")
        #expect(sanitizeDisplayName("Кириллица + UTF-8 🚀") == "Кириллица + UTF-8 🚀")

        // 2. filterRowIndices
        let rows = [
            (name: "Alpha Tool", sub: "com.example.alpha"),
            (name: "Кинотеатр Плеер", sub: "com.example.kino"),
            (name: "Beta Studio", sub: "com.example.beta"),
            (name: "Медиа Плеер Pro", sub: "com.example.media")
        ]
        #expect(filterRowIndices(in: rows, query: "") { [$0.name, $0.sub] } == [0, 1, 2, 3])
        #expect(filterRowIndices(in: rows, query: "beta") { [$0.name, $0.sub] } == [2])
        #expect(filterRowIndices(in: rows, query: "плеер") { [$0.name, $0.sub] } == [1, 3])
        #expect(filterRowIndices(in: rows, query: "nonexistent") { [$0.name, $0.sub] }.isEmpty)

        // 3. validateCustomAppFolder
        let invalidFolders = [
            "/",
            "/System",
            "/etc",
            "~",
            "/nonexistent-mcl-custom-folder-\(UUID().uuidString)"
        ]
        for folder in invalidFolders {
            let res = validateCustomAppFolder(folder)
            #expect(res.normalizedPath == nil, "Expected rejection for \(folder)")
            #expect(res.error != nil, "Expected error message for \(folder)")
        }

        let validRes = validateCustomAppFolder("/Applications")
        #expect(validRes.normalizedPath == "/Applications")
        #expect(validRes.error == nil)
    }

    @Test("Config backup, CLI dotdir protection, sibling-install guard, mdfind timeout, and DevScanner Phase 2 guards")
    func configBackupCliDotdirsSiblingGuardMdfindTimeoutAndDevScanner() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-p2-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        // 1. ConfigStore.loadOrResetConfig backup on corrupted JSON
        let cfgDir = tmpRoot.appendingPathComponent("cfg", isDirectory: true)
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let configURL = cfgDir.appendingPathComponent("config.json")
        let brokenBytes = "{ invalid json ::: not valid"
        try brokenBytes.write(to: configURL, atomically: true, encoding: .utf8)

        let loaded = ConfigStore.loadOrResetConfig(at: configURL)
        #expect(loaded == MclConfig.default)

        let backupURL = cfgDir.appendingPathComponent("config.json.bak")
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        #expect(try String(contentsOf: backupURL, encoding: .utf8) == brokenBytes)

        let resetData = try Data(contentsOf: configURL)
        let decodedReset = try JSONDecoder().decode(MclConfig.self, from: resetData)
        #expect(decodedReset == MclConfig.default)

        // 2. CLI dotdirs (~/.claude, ~/.codex, ~/.gemini + descendants) in AppPathsFetcher & OrphanScanner
        let probeApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Claude.app"),
            bundleIdentifier: "com.anthropic.claudefordesktop",
            appName: "Claude",
            appVersion: "1.0"
        )
        let cliFetcher = AppPathsFetcher(appInfo: probeApp, allApps: [probeApp], sensitivity: .enhanced, steamGames: [])
        let orphanScanner = OrphanScanner(installedApps: [], sensitivity: .enhanced, utilitiesApps: [], steamGames: [], mdfindAppPaths: [])

        for dotdir in [".claude", ".codex", ".gemini"] {
            let rootURL = URL(fileURLWithPath: "\(homePath)/\(dotdir)")
            let childURL = URL(fileURLWithPath: "\(homePath)/\(dotdir)/settings.json")
            #expect(AppPathsFetcher.isProtectedCLIDotdirPath(rootURL.path))
            #expect(AppPathsFetcher.isProtectedCLIDotdirPath(childURL.path))
            #expect(cliFetcher.isProtectedSystemOrSiblingURL(rootURL))
            #expect(cliFetcher.isProtectedSystemOrSiblingURL(childURL))
            #expect(orphanScanner.shouldSkipCandidate(name: dotdir, url: rootURL))
            #expect(orphanScanner.shouldSkipCandidate(name: "settings.json", url: childURL))
        }

        // 3. Sibling-install guard: duplicate bundle ID at two different bundle paths
        let copy1URL = tmpRoot.appendingPathComponent("Copy1/DupSibling.app", isDirectory: true)
        let copy2URL = tmpRoot.appendingPathComponent("Copy2/DupSibling.app", isDirectory: true)
        let mockLibDir = tmpRoot.appendingPathComponent("MockLibrary", isDirectory: true)
        let sharedSupportDir = mockLibDir.appendingPathComponent("DupSibling", isDirectory: true)
        try FileManager.default.createDirectory(at: copy1URL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: copy2URL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedSupportDir, withIntermediateDirectories: true)
        try "shared".write(to: sharedSupportDir.appendingPathComponent("data.db"), atomically: true, encoding: .utf8)

        let copy1 = AppInfo(
            path: copy1URL,
            bundleIdentifier: "com.example.dupsibling",
            appName: "DupSibling",
            appVersion: "1.0"
        )
        let copy2 = AppInfo(
            path: copy2URL,
            bundleIdentifier: "com.example.dupsibling",
            appName: "DupSibling",
            appVersion: "2.0"
        )
        var customLocs = Locations()
        customLocs.apps.paths = [mockLibDir.path]

        let dupFetcher = AppPathsFetcher(
            appInfo: copy1,
            allApps: [copy1, copy2],
            locations: customLocs,
            sensitivity: .enhanced,
            steamGames: []
        )
        #expect(dupFetcher.hasDuplicateSiblingInstall == true)
        let dupFiles = await dupFetcher.findRelatedFiles()
        #expect(dupFiles.count == 1)
        #expect(dupFiles.first?.url.standardizedFileURL.path == copy1URL.standardizedFileURL.path)

        let singleFetcher = AppPathsFetcher(
            appInfo: copy1,
            allApps: [copy1],
            locations: customLocs,
            sensitivity: .enhanced,
            steamGames: []
        )
        #expect(singleFetcher.hasDuplicateSiblingInstall == false)

        // 4. Non-blocking mdfind timeout fallback
        let start = Date()
        let timedOutPaths = AppScanner.discoverMDfindAppPaths(
            timeoutSeconds: 0.2,
            executable: "/bin/sleep",
            arguments: ["5"]
        )
        let elapsed = Date().timeIntervalSince(start)
        #expect(timedOutPaths.isEmpty)
        #expect(elapsed < 1.5)

        // 5. DevScanner pipProtectionReason(name:location:) & shouldSkipOrphanedWorkspacePath
        let userSite = "\(homePath)/Library/Python/3.12/lib/python/site-packages"
        #expect(DevScanner.pipProtectionReason(name: "pip", location: userSite) != nil)
        #expect(DevScanner.pipProtectionReason(name: "setuptools", location: userSite) != nil)
        #expect(DevScanner.pipProtectionReason(name: "wheel", location: userSite) != nil)
        #expect(DevScanner.pipProtectionReason(name: "requests", location: "/opt/homebrew/lib/python3.13/site-packages") != nil)
        #expect(DevScanner.pipProtectionReason(name: "requests", location: userSite) == nil)

        #expect(DevScanner.shouldSkipOrphanedWorkspacePath("\(homePath)/Library/CloudStorage/GoogleDrive-user/My Drive/Repo"))
        #expect(DevScanner.shouldSkipOrphanedWorkspacePath("\(homePath)/Library/Mobile Documents/com~apple~CloudDocs/Repo"))
        #expect(!DevScanner.shouldSkipOrphanedWorkspacePath("\(homePath)/Projects/LocalRepo"))

        // 6. Display name resolution prefers bundle filename (e.g. "Visual Studio Code" over short "Code")
        let vscodeInfo: [String: Any] = ["CFBundleDisplayName": "Code", "CFBundleName": "Code"]
        let vscodeURL = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        #expect(AppScanner.resolveDisplayAppName(infoDict: vscodeInfo, bundleURL: vscodeURL) == "Visual Studio Code")
        let dottedAppURL = URL(fileURLWithPath: "/Applications/My.app.Tool.app")
        #expect(AppScanner.resolveDisplayAppName(infoDict: [:], bundleURL: dottedAppURL) == "My.app.Tool")
    }

    // MARK: - Scanner Bug Fix Regression Tests

    @Test("AppPathsFetcher matches reverse-DNS folders in Strict mode without stripping last segment and protects shared framework cache roots")
    func reverseDNSFolderMatchingAndSparkleRootGuard() async throws {
        // 1. stripKnownFileExtension preserves reverse-DNS IDs while stripping real file suffixes
        #expect(AppPathsFetcher.stripKnownFileExtension("com.hnc.Discord") == "com.hnc.Discord")
        #expect(AppPathsFetcher.stripKnownFileExtension("com.spotify.client") == "com.spotify.client")
        #expect(AppPathsFetcher.stripKnownFileExtension("com.tinyspeck.slackmacgap") == "com.tinyspeck.slackmacgap")
        #expect(AppPathsFetcher.stripKnownFileExtension("com.hnc.Discord.plist") == "com.hnc.Discord")
        #expect(AppPathsFetcher.stripKnownFileExtension("com.hnc.Discord.savedState") == "com.hnc.Discord")

        let discordTokens = AppPathsFetcher.extractBoundaryTokens(from: "com.hnc.Discord")
        #expect(discordTokens.contains("discord"))

        // 2. End-to-end Strict scan finds Caches/com.hnc.Discord & HTTPStorages/com.hnc.Discord
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-rdns-\(UUID().uuidString)", isDirectory: true)
        let mockLib = tmpRoot.appendingPathComponent("Library", isDirectory: true)
        let cachesDir = mockLib.appendingPathComponent("Caches/com.hnc.Discord", isDirectory: true)
        let httpDir = mockLib.appendingPathComponent("HTTPStorages/com.hnc.Discord", isDirectory: true)
        let sparkleRoot = mockLib.appendingPathComponent("Caches/org.sparkle-project.Sparkle", isDirectory: true)
        let sparkleChild = sparkleRoot.appendingPathComponent("com.hnc.Discord", isDirectory: true)
        try FileManager.default.createDirectory(at: cachesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: httpDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sparkleChild, withIntermediateDirectories: true)
        try "x".write(to: cachesDir.appendingPathComponent("cache.dat"), atomically: true, encoding: .utf8)
        try "x".write(to: httpDir.appendingPathComponent("http.db"), atomically: true, encoding: .utf8)
        try "x".write(to: sparkleChild.appendingPathComponent("feed.xml"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let discord = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Discord.app"),
            bundleIdentifier: "com.hnc.Discord",
            appName: "Discord",
            appVersion: "0.0.320"
        )
        var locs = Locations()
        locs.apps.paths = [cachesDir.deletingLastPathComponent().path, httpDir.deletingLastPathComponent().path, sparkleRoot.path]
        let fetcher = AppPathsFetcher(
            appInfo: discord,
            allApps: [discord],
            locations: locs,
            sensitivity: .strict,
            steamGames: []
        )
        let foundPaths = Set(await fetcher.findRelatedFiles().map(\.url.standardizedFileURL.path))
        #expect(foundPaths.contains(cachesDir.standardizedFileURL.path))
        #expect(foundPaths.contains(httpDir.standardizedFileURL.path))
        #expect(foundPaths.contains(sparkleChild.standardizedFileURL.path))
        #expect(!foundPaths.contains(sparkleRoot.standardizedFileURL.path))
    }

    @Test("AppScanner extracts Contents/MacOS names for unsigned bundles and parses Homebrew Cask metadata artifacts")
    func unsignedBundleExecutablesAndCaskMetadataParsing() throws {
        let tmpApp = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-unsigned-\(UUID().uuidString).app", isDirectory: true)
        let macosDir = tmpApp.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macosDir, withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: macosDir.appendingPathComponent("CustomBinaryName"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpApp) }

        let ents = AppScanner.extractEntitlements(for: tmpApp.path)
        #expect(ents.contains("CustomBinaryName"))

        // JSON artifacts parsing
        let jsonArtifacts: [Any] = [
            ["app": ["Visual Studio Code.app"]],
            ["app": ["Inner.app", ["target": "Renamed Tool.app"]]]
        ]
        let parsedJSON = AppScanner.extractAppArtifactsFromJSON(jsonArtifacts)
        #expect(parsedJSON.contains("Visual Studio Code.app"))
        #expect(parsedJSON.contains("Renamed Tool.app"))

        // Ruby cask parsing
        let rb = """
        cask "google-chrome" do
          app "Google Chrome.app"
          app "Helper.app", target: "Custom Helper.app"
        end
        """
        let parsedRuby = AppScanner.extractAppArtifactsFromRuby(rb)
        #expect(parsedRuby.contains("Google Chrome.app"))
        #expect(parsedRuby.contains("Custom Helper.app"))
    }

    @Test("OrphanScanner detects Desktop/Sync/Firefox orphans while keeping exact shared roots protected")
    func orphanScannerExactSkipReverseFix() {
        let scanner = OrphanScanner(
            installedApps: [],
            sensitivity: .strict,
            utilitiesApps: [],
            steamGames: [],
            mdfindAppPaths: []
        )

        // Real user orphans that used to be hidden by substring skipReverse ("desktop", "sync", "mozilla")
        #expect(!scanner.shouldSkipCandidate(
            name: "Notion Desktop",
            url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/Notion Desktop")
        ))
        #expect(!scanner.shouldSkipCandidate(
            name: "Telegram Desktop",
            url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/Telegram Desktop")
        ))
        #expect(!scanner.shouldSkipCandidate(
            name: "Syncthing",
            url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/Syncthing")
        ))
        #expect(!scanner.shouldSkipCandidate(
            name: "org.mozilla.firefox.plist",
            url: URL(fileURLWithPath: "\(homePath)/Library/Preferences/org.mozilla.firefox.plist")
        ))

        // Exact shared roots / system names must remain skipped
        #expect(scanner.shouldSkipCandidate(
            name: "Google",
            url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/Google")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "Microsoft",
            url: URL(fileURLWithPath: "\(homePath)/Library/Application Support/Microsoft")
        ))
        #expect(scanner.shouldSkipCandidate(
            name: "pbs.plist",
            url: URL(fileURLWithPath: "\(homePath)/Library/Preferences/pbs.plist")
        ))
    }

    @Test("ServiceScanner preserves spaces in launchctl list labels and parses non-root launchctl print system")
    func serviceScannerParsers() {
        let listOut = """
        PID\tStatus\tLabel
        -\t0\tcom.example.My Helper Agent
        421\t0\tcom.example.daemon
        """
        let listEntries = ServiceScanner.parseLaunchctlListEntries(listOut)
        #expect(listEntries.count == 2)
        #expect(listEntries[0].label == "com.example.My Helper Agent")
        #expect(listEntries[0].pid == nil)
        #expect(listEntries[1].label == "com.example.daemon")
        #expect(listEntries[1].pid == "421")

        let printSysOut = """
        system = {
            type = system
            services = {
                       0      - \tcom.docker.vmnetd
                     512      - \tcom.example.Root Helper
                       0     78 \tcom.example.failing
            }
        }
        """
        let sysEntries = ServiceScanner.parseLaunchctlPrintSystemEntries(printSysOut)
        #expect(sysEntries.count == 3)
        #expect(sysEntries[0].label == "com.docker.vmnetd")
        #expect(sysEntries[0].pid == nil)
        #expect(sysEntries[0].status == "0")
        #expect(sysEntries[1].label == "com.example.Root Helper")
        #expect(sysEntries[1].pid == "512")
        #expect(sysEntries[2].label == "com.example.failing")
        #expect(sysEntries[2].status == "78")
    }

    @Test("PluginScanner discovers nested vendor Audio plugins and Fonts while rejecting arbitrary non-plugin dirs")
    func pluginScannerRecursiveVendorFolders() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-plugins-\(UUID().uuidString)", isDirectory: true)
        let vst3Vendor = tmpRoot.appendingPathComponent("VST3/FabFilter/Pro-Q 3.vst3", isDirectory: true)
        let fontVendor = tmpRoot.appendingPathComponent("Fonts/JetBrainsMono", isDirectory: true)
        let ctxDir = tmpRoot.appendingPathComponent("Contextual/RandomFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: vst3Vendor, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fontVendor, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ctxDir, withIntermediateDirectories: true)
        let fontFile = fontVendor.appendingPathComponent("JetBrainsMono-Regular.ttf")
        try "font".write(to: fontFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        var locs = Locations()
        locs.plugins.subcategories = [
            "Audio": [tmpRoot.appendingPathComponent("VST3").path],
            "Fonts": [tmpRoot.appendingPathComponent("Fonts").path],
            "Contextual Menu": [tmpRoot.appendingPathComponent("Contextual").path]
        ]

        let scanned = await PluginScanner.scan(locations: locs)
        let names = Set(scanned.map(\.name))
        #expect(names.contains("Pro-Q 3.vst3"))
        #expect(names.contains("JetBrainsMono-Regular.ttf"))
        #expect(!names.contains("RandomFolder"))
    }

    @Test("DevScanner.resolvePipExecutable prefers active VIRTUAL_ENV and user PATH over /usr/bin")
    func devScannerPipResolutionPriority() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-venv-\(UUID().uuidString)", isDirectory: true)
        let venvBin = tmpRoot.appendingPathComponent("venv/bin", isDirectory: true)
        let fakePip = venvBin.appendingPathComponent("pip3")
        try FileManager.default.createDirectory(at: venvBin, withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: fakePip, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePip.path)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let resolved = DevScanner.resolvePipExecutable(environment: [
            "VIRTUAL_ENV": tmpRoot.appendingPathComponent("venv").path,
            "PATH": "/usr/bin:/bin"
        ])
        #expect(resolved?.executable == fakePip.path)
    }

    @Test("DevScanner uses JetBrains wildcards, env-variable cache overrides with fallbacks, and expanded IDE workspace targets")
    func devScannerEnvOverridesJetBrainsAndWorkspaces() async throws {
        // 1. Default templates include JetBrains wildcards and standard defaults
        let defaults = DevScanner.resolvedTemplates(environment: [:])
        let jb = defaults.first(where: { $0.name == "JetBrains" })?.items.map(\.path) ?? []
        #expect(jb.contains("~/Library/Caches/JetBrains/*/"))
        #expect(jb.contains("~/Library/Application Support/JetBrains/*/"))

        let defaultPaths = Set(defaults.flatMap { $0.items.map(\.path) })
        #expect(defaultPaths.contains("~/.cargo/registry/"))
        #expect(defaultPaths.contains("~/go/pkg/mod/"))
        #expect(defaultPaths.contains("~/.gradle/caches/"))
        #expect(defaultPaths.contains("~/.npm/"))
        #expect(defaultPaths.contains("~/Library/pnpm/store"))
        #expect(defaultPaths.contains("~/.cache/uv/"))
        #expect(defaultPaths.contains("~/Library/Caches/pip/"))
        #expect(defaultPaths.contains("~/.pub-cache/"))

        // 2. Custom env variables override default cache paths
        let customEnv: [String: String] = [
            "CARGO_HOME": "/tmp/custom-cargo",
            "GOPATH": "/tmp/custom-go",
            "GOMODCACHE": "/tmp/custom-gomod",
            "GRADLE_USER_HOME": "/tmp/custom-gradle",
            "NPM_CONFIG_CACHE": "/tmp/custom-npm",
            "PNPM_HOME": "/tmp/custom-pnpm",
            "UV_CACHE_DIR": "/tmp/custom-uv",
            "PIP_CACHE_DIR": "/tmp/custom-pip",
            "PUB_CACHE": "/tmp/custom-pub",
            "XDG_CACHE_HOME": "/tmp/custom-xdg"
        ]
        let overridden = Set(DevScanner.resolvedTemplates(environment: customEnv).flatMap { $0.items.map(\.path) })
        #expect(overridden.contains("/tmp/custom-cargo/registry/"))
        #expect(overridden.contains("/tmp/custom-gomod/"))
        #expect(overridden.contains("/tmp/custom-go/bin/"))
        #expect(overridden.contains("/tmp/custom-gradle/caches/"))
        #expect(overridden.contains("/tmp/custom-npm/"))
        #expect(overridden.contains("/tmp/custom-pnpm/store"))
        #expect(overridden.contains("/tmp/custom-uv/"))
        #expect(overridden.contains("/tmp/custom-pip/"))
        #expect(overridden.contains("/tmp/custom-pub/"))
        #expect(overridden.contains("/tmp/custom-xdg/nix/"))
        #expect(overridden.contains("/tmp/custom-xdg/yarn/"))

        // 3. Expanded IDE workspace targets
        let ideNames = Set(DevScanner.workspaceStorageTargets.map(\.ide))
        for expected in ["VS Code", "VS Code Insiders", "VSCodium", "Cursor", "Windsurf", "Positron", "Antigravity"] {
            #expect(ideNames.contains(expected))
        }

        // End-to-end orphaned workspace detection
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-ws-\(UUID().uuidString)", isDirectory: true)
        let wsHash = tmpRoot.appendingPathComponent("antigravity-ws/abc123", isDirectory: true)
        try FileManager.default.createDirectory(at: wsHash, withIntermediateDirectories: true)
        let missingProject = tmpRoot.appendingPathComponent("deleted-project").path
        let wsJSON = #"{"folder": "file://\#(missingProject)"}"#
        try wsJSON.write(to: wsHash.appendingPathComponent("workspace.json"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let found = await DevScanner.scanOrphanedWorkspaces(targets: [
            (ide: "Antigravity", path: tmpRoot.appendingPathComponent("antigravity-ws").path)
        ])
        #expect(found.count == 1)
        #expect(found[0].ideName == "Antigravity")
        #expect(found[0].missingFolderPath == missingProject)
    }

    @Test("OrphanScanner safely handles Group Containers (TeamID, application-groups, group.*, and *.apple.*) with matchReason")
    func orphanScannerGroupContainersAndMatchReason() {
        #expect(OrphanScanner.splitTeamIdPrefix("AB12CD34EF.com.vendor.app")?.teamId == "AB12CD34EF")
        #expect(OrphanScanner.splitTeamIdPrefix("ab12cd34ef.com.vendor.app") == nil) // lowercase not valid TeamID
        #expect(OrphanScanner.splitTeamIdPrefix("group.com.vendor.app") == nil)

        let installedApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/KeepApp.app"),
            bundleIdentifier: "com.keepvendor.keepapp",
            appName: "KeepApp",
            appVersion: "1.0",
            entitlements: ["ZZ99YY88XX.shared.suite", "group.com.keepvendor.suite"],
            teamIdentifier: "TM11AA22BB"
        )
        let scanner = OrphanScanner(
            installedApps: [installedApp],
            sensitivity: .strict,
            utilitiesApps: [],
            steamGames: [],
            mdfindAppPaths: []
        )

        func gcURL(_ name: String) -> URL {
            URL(fileURLWithPath: "\(homePath)/Library/Group Containers/\(name)")
        }

        // 1. Apple & systemgroup containers must ALWAYS be skipped
        #expect(scanner.orphanMatchReason(name: "group.com.apple.notes", url: gcURL("group.com.apple.notes")) == nil)
        #expect(scanner.orphanMatchReason(name: "AB12CD34EF.com.apple.something", url: gcURL("AB12CD34EF.com.apple.something")) == nil)
        #expect(scanner.orphanMatchReason(name: "systemgroup.com.apple.shared", url: gcURL("systemgroup.com.apple.shared")) == nil)

        // 2. Matching installed TeamID or application-groups entitlement must be skipped
        #expect(scanner.orphanMatchReason(name: "TM11AA22BB.com.keepvendor.other", url: gcURL("TM11AA22BB.com.keepvendor.other")) == nil)
        #expect(scanner.orphanMatchReason(name: "ZZ99YY88XX.shared.suite", url: gcURL("ZZ99YY88XX.shared.suite")) == nil)
        #expect(scanner.orphanMatchReason(name: "group.com.keepvendor.suite", url: gcURL("group.com.keepvendor.suite")) == nil)

        // 3. Non-TeamID `group.*` belonging to an installed app (via bundle ID remainder) must be skipped
        #expect(scanner.orphanMatchReason(name: "group.com.keepvendor.keepapp", url: gcURL("group.com.keepvendor.keepapp")) == nil)

        // 4. Truly orphaned TeamID and `group.*` containers are flagged with clear matchReason
        #expect(scanner.orphanMatchReason(name: "QQ00WW11EE.com.removedvendor.ghost", url: gcURL("QQ00WW11EE.com.removedvendor.ghost")) == "unmatched TeamID")
        #expect(scanner.orphanMatchReason(name: "group.com.removedvendor.ghost", url: gcURL("group.com.removedvendor.ghost")) == "unmatched group")
    }

    @Test("AppPathsFetcher populates matchReason and ServiceScanner parses launchctl print-disabled & LoginItem state")
    func appPathsMatchReasonAndServiceDisabledParsing() async throws {
        // 1. AppPathsFetcher matchReason
        let demo = AppInfo(
            path: URL(fileURLWithPath: "/Applications/ReasonDemo.app"),
            bundleIdentifier: "com.example.reasondemo",
            appName: "ReasonDemo",
            appVersion: "1.0",
            entitlements: ["group.example.reasondemo.shared"]
        )
        let fetcher = AppPathsFetcher(appInfo: demo, allApps: [demo], sensitivity: .strict, steamGames: [])
        #expect(fetcher.matchReasonForApp(
            normalizedItemName: "comexamplereasondemo",
            scannedItemURL: URL(fileURLWithPath: "\(homePath)/Library/Caches/com.example.reasondemo")
        ) == "bundle ID")
        #expect(fetcher.matchReasonForApp(
            normalizedItemName: "groupexamplereasondemoshared",
            scannedItemURL: URL(fileURLWithPath: "\(homePath)/Library/Group Containers/group.example.reasondemo.shared")
        ) == "entitlement")
        #expect(fetcher.matchReasonForApp(
            normalizedItemName: "reasondemo",
            scannedItemURL: URL(fileURLWithPath: "\(homePath)/Library/Application Support/ReasonDemo")
        ) == "name")

        // 2. ServiceScanner print-disabled parsing (modern `disabled`/`enabled` & legacy `true`/`false`)
        let disabledOut = """
        disabled services = {
            "com.example.disabledNew" => disabled
            "com.example.enabledNew" => enabled
            "com.example.disabledLegacy" => true
            "com.example.enabledLegacy" => false
        }
        """
        let disabledSet = ServiceScanner.parseLaunchctlDisabledLabels(disabledOut)
        #expect(disabledSet.contains("com.example.disabledNew"))
        #expect(disabledSet.contains("com.example.disabledLegacy"))
        #expect(!disabledSet.contains("com.example.enabledNew"))
        #expect(!disabledSet.contains("com.example.enabledLegacy"))

        // 3. LaunchServiceItem DISABLED and LoginItem properties
        let disabledItem = LaunchServiceItem(
            label: "com.example.disabledNew",
            path: "\(homePath)/Library/LaunchAgents/com.example.disabledNew.plist",
            domain: "user",
            status: "Disabled",
            pid: nil,
            type: .agent,
            bundlePath: nil
        )
        #expect(disabledItem.loadState == .disabled)
        #expect(disabledItem.isDisabled)
        #expect(disabledItem.statusSummary == "DISABLED")

        let loginItem = LaunchServiceItem(
            label: "com.example.helper.login",
            path: "/Applications/Demo.app/Contents/Library/LoginItems/DemoLoginHelper.app",
            domain: "user",
            status: "Not Loaded",
            pid: nil,
            type: .loginItem,
            bundlePath: "/Applications/Demo.app"
        )
        #expect(loginItem.isInsideAppBundle)
        #expect(!loginItem.canRemove)
        #expect(loginItem.type == .loginItem)
    }

    @Test("SystemInventoryCache preserves system caches across invalidation, guards against cancelled writes, and PKGManager checks Apple + third-party BOMs sequentially")
    func systemInventoryCacheAndSequentialBOMCheck() async {
        // 1. Invalidation preserves system-immutable caches and clears user-mutable ones
        let cache = SystemInventoryCache()
        await cache.seedTestEntries()
        await cache.invalidateUserInventory()

        let snap = await cache.inspectTestEntries()
        #expect(snap.hasSystemNames == true)
        #expect(snap.hasAppleBOM == true)
        #expect(snap.hasSteam == false)
        #expect(snap.hasMDfind == false)
        #expect(snap.hasCLI == false)
        #expect(snap.hasThirdPartyBOM == false)

        // 2. Cancelled task must not poison the cache
        let freshCache = SystemInventoryCache()
        let cancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = await freshCache.systemNames()
        }
        await cancelledTask.value
        let afterCancel = await freshCache.inspectTestEntries()
        #expect(afterCancel.hasSystemNames == false)

        // 3. Sequential Apple (flat Set) + third-party BOM filtering without merging dictionaries
        let appleBOM: Set<String> = [
            PKGManager.canonicalBOMPathKey("/usr/local/lib/apple-shared.dylib")
        ]
        let thirdPartyBOM: [String: Set<String>] = [
            PKGManager.canonicalBOMPathKey("/usr/local/lib/vendor-shared.dylib"): ["com.other.pkg"],
            PKGManager.canonicalBOMPathKey("/usr/local/lib/target-only.dylib"): ["com.target.pkg"]
        ]
        let (unshared, skipped) = PKGManager.filterUnsharedFiles(
            [
                "/usr/local/lib/apple-shared.dylib",
                "/usr/local/lib/vendor-shared.dylib",
                "/usr/local/lib/target-only.dylib",
                "/usr/local/bin/fresh-tool"
            ],
            excludingPackageId: "com.target.pkg",
            sharedBOMIndex: thirdPartyBOM,
            appleBOMPaths: appleBOM
        )
        #expect(skipped == 2)
        #expect(unshared == ["/usr/local/lib/target-only.dylib", "/usr/local/bin/fresh-tool"])

        // 4. Volume-keyed BOM cache separation
        let volCache = SystemInventoryCache()
        await volCache.seedVolumeTestEntries()
        let rootIdx = await volCache.appleBOMIndex(volume: "/")
        let extIdx = await volCache.appleBOMIndex(volume: "/Volumes/Other")
        #expect(rootIdx.contains("/root/only"))
        #expect(extIdx.contains("/ext/only"))
        #expect(!rootIdx.contains("/ext/only"))
    }

    @Test("Stage B optimizations: formatBytes, fts totalSizeOnDisk, pearFormat ASCII fast-path, and brew search parsing")
    func stageBOptimizations() throws {
        // 1. Pure Swift formatBytes (base 1000)
        #expect(formatBytes(-5) == "0 B")
        #expect(formatBytes(0) == "0 B")
        #expect(formatBytes(512) == "512 B")
        #expect(formatBytes(1_000) == "1 KB")
        #expect(formatBytes(65_536) == "66 KB")
        #expect(formatBytes(1_500_000) == "1.5 MB")
        #expect(formatBytes(2_000_000) == "2 MB")
        #expect(formatBytes(2_350_000_000) == "2.35 GB")
        #expect(formatBytes(1_050_000_000) == "1.05 GB")
        #expect(formatBytes(1_250_000_000_000) == "1.25 TB")

        // 2. POSIX fts_open totalSizeOnDisk: nested files + hardlinks + non-followed symlink loop
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-fts-\(UUID().uuidString)", isDirectory: true)
        let subDir = tmpRoot.appendingPathComponent("sub/deep", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let f1 = tmpRoot.appendingPathComponent("a.bin")
        let f2 = subDir.appendingPathComponent("b.bin")
        let hl = subDir.appendingPathComponent("a-hardlink.bin")
        let loopSym = subDir.appendingPathComponent("loop-to-root")
        try Data(repeating: 0x11, count: 16_384).write(to: f1)
        try Data(repeating: 0x22, count: 32_768).write(to: f2)
        #expect(link(f1.path, hl.path) == 0)
        try FileManager.default.createSymbolicLink(atPath: loopSym.path, withDestinationPath: tmpRoot.path)

        let f1Size = totalSizeOnDisk(for: f1)
        let f2Size = totalSizeOnDisk(for: f2)
        let treeSize = totalSizeOnDisk(for: tmpRoot)
        #expect(f1Size >= 16_384)
        #expect(f2Size >= 32_768)
        // Hardlink must not double-count f1, and symlink loop must not recurse
        #expect(treeSize >= f1Size + f2Size)
        #expect(treeSize < f1Size * 2 + f2Size)

        // 3. pearFormat ASCII fast-path and Unicode fallback
        #expect("com.hnc.Discord-Beta_2".pearFormat() == "comhncdiscordbeta2")
        #expect("Привет-Мир 123".pearFormat() == "приветмир123")
        #expect("---".pearFormat() == "---")

        // 4. Single-process Homebrew catalog output parser
        let pipedMixed = "gojq\njq\n\nfirefox\nfirefox@beta\n"
        let mixed = HomebrewService.parseSearchCatalogOutput(pipedMixed, installedNames: ["formula:jq"])
        #expect(mixed.count == 4)
        #expect(mixed[0].name == "gojq" && !mixed[0].isCask && !mixed[0].isInstalled)
        #expect(mixed[1].name == "jq" && !mixed[1].isCask && mixed[1].isInstalled)
        #expect(mixed[2].name == "firefox" && mixed[2].isCask)
        #expect(mixed[3].name == "firefox@beta" && mixed[3].isCask)

        let pipedSingleCask = "1password\n1password-cli\n"
        let singleCask = HomebrewService.parseSearchCatalogOutput(
            pipedSingleCask,
            installedNames: [],
            knownCaskNames: ["1password", "1password-cli"]
        )
        #expect(singleCask.count == 2)
        #expect(singleCask.allSatisfy { $0.isCask })
    }

    @Test("Stage A regression: CRITICAL-01 bundle detection, wide-char ScreenBuffer cleanup, SudoRunner env hardening")
    func stageARegressions() {
        // [CRITICAL-01] Only cache/log selection must NOT count as removing the .app bundle
        let cacheOnly: [AppRelatedFile] = [
            AppRelatedFile(url: URL(fileURLWithPath: "\(homePath)/Library/Caches/com.example.demo"), category: .caches, size: 1024),
            AppRelatedFile(url: URL(fileURLWithPath: "\(homePath)/Library/Logs/Demo"), category: .logs, size: 512)
        ]
        #expect(!containsApplicationBundle(cacheOnly))

        let withBundle = cacheOnly + [
            AppRelatedFile(url: URL(fileURLWithPath: "/Applications/Demo.app"), category: .application, size: 4096)
        ]
        #expect(containsApplicationBundle(withBundle))

        // [HIGH-05] ScreenBuffer wide-character overwrite cleanup & expanded emoji widths
        let buf = ScreenBuffer(width: 10, height: 1)
        buf.write(x: 0, y: 0, text: "🔒abc")
        #expect(buf.cells[0].text == "🔒")
        #expect(buf.cells[1].isContinuation == true)
        // Overwrite left half of 🔒 with 1-col char -> right continuation cell must be cleared
        buf.write(x: 0, y: 0, text: "X")
        #expect(buf.cells[0].text == "X")
        #expect(buf.cells[1].isContinuation == false)
        #expect(buf.cells[1].text == " ")
        // Write 🔒 again and overwrite right continuation cell -> left half must be cleared
        buf.write(x: 0, y: 0, text: "🔒")
        buf.write(x: 1, y: 0, text: "Y")
        #expect(buf.cells[0].text == " ")
        #expect(buf.cells[1].text == "Y")
        #expect(buf.cells[1].isContinuation == false)

        for wideEmoji: Character in ["✅", "❌", "✨", "⭐", "⌚", "🔒"] {
            #expect(ScreenBuffer.displayWidth(of: wideEmoji) == 2)
        }

        // [MED-02] SudoRunner.safeSystemEnvironment strips dangerous keys & pins PATH
        let safeEnv = SudoRunner.safeSystemEnvironment
        #expect(safeEnv["PATH"] == ProcessRunner.systemPath)
        #expect(safeEnv["SUDO_ASKPASS"] == nil)
        #expect(safeEnv["ENV"] == nil)
        #expect(safeEnv["BASH_ENV"] == nil)
        #expect(safeEnv["IFS"] == nil)
        #expect(!safeEnv.keys.contains { $0.hasPrefix("DYLD_") })

        // [LOW-01] darwinCacheAndTempDirs returns absolute non-empty directories
        let dirs = darwinCacheAndTempDirs()
        #expect(dirs.cacheDir.hasPrefix("/"))
        #expect(dirs.tempDir.hasPrefix("/"))
    }

    @Test("[HIGH-05] AppPathsFetcher normalizes bundleLastTwoComponents via pearFormat for hyphenated and underscored bundle IDs")
    func bundleLastTwoComponentsPearFormat() {
        let hyphenApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Synth App.app"),
            bundleIdentifier: "com.acme-audio.synth-hub",
            appName: "Synth App",
            appVersion: "1.0"
        )
        let enhancedHyphen = AppPathsFetcher(appInfo: hyphenApp, allApps: [hyphenApp], sensitivity: .enhanced, steamGames: [])
        let strictHyphen = AppPathsFetcher(appInfo: hyphenApp, allApps: [hyphenApp], sensitivity: .strict, steamGames: [])
        let hyphenItemURL = URL(fileURLWithPath: "\(homePath)/Library/Preferences/acme-audio.synth-hub.plist")
        let hyphenNorm = AppPathsFetcher.stripKnownFileExtension(hyphenItemURL.lastPathComponent).pearFormat()

        #expect(enhancedHyphen.matchReasonForApp(normalizedItemName: hyphenNorm, scannedItemURL: hyphenItemURL) == "bundle ID")
        #expect(strictHyphen.matchReasonForApp(normalizedItemName: hyphenNorm, scannedItemURL: hyphenItemURL) == nil)

        let underscoreApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Synth App.app"),
            bundleIdentifier: "com.acme_audio.synth_hub",
            appName: "Synth App",
            appVersion: "1.0"
        )
        let enhancedUnderscore = AppPathsFetcher(appInfo: underscoreApp, allApps: [underscoreApp], sensitivity: .enhanced, steamGames: [])
        let underscoreItemURL = URL(fileURLWithPath: "\(homePath)/Library/Caches/acme_audio_synth_hub")
        let underscoreNorm = AppPathsFetcher.stripKnownFileExtension(underscoreItemURL.lastPathComponent).pearFormat()

        #expect(enhancedUnderscore.matchReasonForApp(normalizedItemName: underscoreNorm, scannedItemURL: underscoreItemURL) == "bundle ID")
    }

    @Test("[HIGH-04] DevScanner.resolvePipExecutable respects VIRTUAL_ENV and CONDA_PREFIX priority when only python3 or pip exists")
    func pipResolutionRespectsVenvAndCondaWithoutPip3() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcl-test-pip-prio-\(UUID().uuidString)", isDirectory: true)
        let venvBin = tmpRoot.appendingPathComponent("venv/bin", isDirectory: true)
        let condaBin = tmpRoot.appendingPathComponent("conda/bin", isDirectory: true)
        let fallbackBin = tmpRoot.appendingPathComponent("fallback/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: venvBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: condaBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fallbackBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        func makeExec(_ url: URL) throws {
            try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        let venvPy3 = venvBin.appendingPathComponent("python3")
        let condaPip = condaBin.appendingPathComponent("pip")
        let fallbackPip3 = fallbackBin.appendingPathComponent("pip3")
        try makeExec(venvPy3)
        try makeExec(condaPip)
        try makeExec(fallbackPip3)

        // 1. VIRTUAL_ENV with only python3 must beat lower-priority PATH pip3 (and /opt/homebrew/bin/pip3)
        let fromVenv = DevScanner.resolvePipExecutable(environment: [
            "VIRTUAL_ENV": tmpRoot.appendingPathComponent("venv").path,
            "PATH": "\(fallbackBin.path):/usr/bin:/bin"
        ])
        #expect(fromVenv?.executable == venvPy3.path)
        #expect(fromVenv?.baseArgs == ["-m", "pip"])

        // 2. CONDA_PREFIX with pip (no pip3) must beat lower-priority PATH pip3
        let fromConda = DevScanner.resolvePipExecutable(environment: [
            "CONDA_PREFIX": tmpRoot.appendingPathComponent("conda").path,
            "PATH": "\(fallbackBin.path):/usr/bin:/bin"
        ])
        #expect(fromConda?.executable == condaPip.path)
        #expect(fromConda?.baseArgs == [])
    }

    @Test("[HIGH-02] SystemInventoryCache invalidation cancels in-flight tasks and prevents stale writes over fresh cache")
    func systemInventoryCacheInvalidationGenerationGuard() async {
        final class AtomicBool: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
            func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
        }

        let cache = SystemInventoryCache()
        let (staleEnteredStream, staleEnteredCont) = AsyncStream<Void>.makeStream()
        let staleRelease = DispatchSemaphore(value: 0)
        let staleObservedCancel = AtomicBool()

        let staleGame = SteamGameInfo(
            appId: "1",
            name: "StaleGame",
            installDir: "StaleGame",
            installPath: URL(fileURLWithPath: "/tmp/StaleGame")
        )
        let freshGame = SteamGameInfo(
            appId: "2",
            name: "FreshGame",
            installDir: "FreshGame",
            installPath: URL(fileURLWithPath: "/tmp/FreshGame")
        )

        await cache.setSteamGamesLoaderForTest {
            staleEnteredCont.yield()
            staleEnteredCont.finish()
            staleRelease.wait()
            staleObservedCancel.set(Task.isCancelled)
            return [staleGame]
        }

        // Start in-flight stale fetch
        let staleTask = Task { await cache.steamGames() }
        for await _ in staleEnteredStream { break }

        // Invalidate while stale fetch is still running
        await cache.invalidateUserInventory()

        // Swap loader to fresh data and fetch while stale task is STILL blocked
        await cache.setSteamGamesLoaderForTest { [freshGame] }
        let freshResult = await cache.steamGames()
        #expect(freshResult == [freshGame])

        // Now let the old stale task finish — it must observe cancellation and NOT overwrite cache
        staleRelease.signal()
        _ = await staleTask.value

        #expect(staleObservedCancel.get() == true)
        let cachedAfter = await cache.steamGames()
        #expect(cachedAfter == [freshGame])

        // Also verify stale completion into an empty invalidated cache does not populate it
        let cache2 = SystemInventoryCache()
        let (entered2Stream, entered2Cont) = AsyncStream<Void>.makeStream()
        let release2 = DispatchSemaphore(value: 0)
        await cache2.setSteamGamesLoaderForTest {
            entered2Cont.yield()
            entered2Cont.finish()
            release2.wait()
            return [staleGame]
        }
        let staleTask2 = Task { await cache2.steamGames() }
        for await _ in entered2Stream { break }
        await cache2.invalidateUserInventory()
        release2.signal()
        _ = await staleTask2.value

        let snap2 = await cache2.inspectTestEntries()
        #expect(snap2.hasSteam == false)
    }

    @Test("[HIGH-03] TrashManager handles EACCES/EPERM paths via lstat and runs sudo/preCommand before trashing unprivileged files")
    func trashManagerInaccessiblePathsAndPrivilegedOrdering() throws {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory
            .appendingPathComponent("mcl-test-high03-\(UUID().uuidString)", isDirectory: true)
        let lockedDir = tmpRoot.appendingPathComponent("locked-000", isDirectory: true)
        let roDir = tmpRoot.appendingPathComponent("readonly-555", isDirectory: true)
        let lockedFile = lockedDir.appendingPathComponent("root-style-secret.dat")
        let roFile = roDir.appendingPathComponent("protected-item.dat")
        let unprivFile = tmpRoot.appendingPathComponent("user-file.txt")
        let danglingLink = tmpRoot.appendingPathComponent("dangling-link")
        let missingFile = tmpRoot.appendingPathComponent("does-not-exist.txt")

        try fm.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: roDir, withIntermediateDirectories: true)
        try "secret".write(to: lockedFile, atomically: true, encoding: .utf8)
        try "protected".write(to: roFile, atomically: true, encoding: .utf8)
        try "user".write(to: unprivFile, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: danglingLink.path, withDestinationPath: "/tmp/mcl-nonexistent-\(UUID().uuidString)")

        defer {
            _ = chmod(lockedDir.path, 0o755)
            _ = chmod(roDir.path, 0o755)
            try? fm.removeItem(at: tmpRoot)
        }

        // 1. lstat-based pathExistsOrInaccessible handles normal files, dangling symlinks, missing files, and EACCES dirs
        #expect(TrashManager.pathExistsOrInaccessible(unprivFile.path) == true)
        #expect(TrashManager.pathExistsOrInaccessible(danglingLink.path) == true)
        #expect(TrashManager.pathExistsOrInaccessible(missingFile.path) == false)

        if geteuid() != 0 {
            #expect(chmod(lockedDir.path, 0o000) == 0)
            #expect(fm.fileExists(atPath: lockedFile.path) == false)
            #expect(isSymlinkAtPath(lockedFile.path) == false)
            #expect(TrashManager.pathExistsOrInaccessible(lockedFile.path) == true)
            if case .requiresSudo = TrashManager.shared.checkBundleRemovable(at: lockedFile) {
                // Expected
            } else {
                Issue.record("Expected .requiresSudo for EACCES path inside 0000 dir")
            }
            #expect(chmod(lockedDir.path, 0o755) == 0)
        }

        // Prepare a read-only parent directory (0555) so roFile routes to sudoURLs and passes validatePrivilegedSourcePath
        #expect(chmod(roDir.path, 0o555) == 0)

        // 2. Mixed batch + sudo auth cancelled -> must fail BEFORE touching unprivileged file
        let cancelSudo = SudoRunner()
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var authCalls = 0
            var shellCalls: [String] = []
            var unprivExistedDuringPre = false
            func incAuth() { lock.lock(); authCalls += 1; lock.unlock() }
            func recordShell(_ cmd: String, unprivExists: Bool) {
                lock.lock()
                if shellCalls.isEmpty { unprivExistedDuringPre = unprivExists }
                shellCalls.append(cmd)
                lock.unlock()
            }
        }

        let cancelCounter = Counter()
        cancelSudo.authenticateOverride = { _ in
            cancelCounter.incAuth()
            return false
        }
        let cancelTrash = TrashManager(sudoRunner: cancelSudo)
        let cancelRes = cancelTrash.moveToTrash(urls: [unprivFile, roFile])
        #expect(cancelRes.success == false)
        #expect(cancelRes.trashedCount == 0)
        #expect(cancelCounter.authCalls == 1)
        #expect(fm.fileExists(atPath: unprivFile.path) == true)
        #expect(fm.fileExists(atPath: roFile.path) == true)

        // 3a. Mixed batch + failing preCommand -> runs preCommand BEFORE unprivileged Trash and aborts cleanly
        let failPreSudo = SudoRunner()
        let failPreCounter = Counter()
        failPreSudo.runPrivilegedShellOverride = { cmd, _ in
            failPreCounter.recordShell(cmd, unprivExists: FileManager.default.fileExists(atPath: unprivFile.path))
            return (false, "bootout failed")
        }
        let failPreTrash = TrashManager(sudoRunner: failPreSudo)
        let failPreRes = failPreTrash.moveToTrash(urls: [unprivFile, roFile], preCommand: "echo __MCL_PRE_FAIL__")
        #expect(failPreRes.success == false)
        #expect(failPreRes.trashedCount == 0)
        #expect(failPreCounter.shellCalls == ["echo __MCL_PRE_FAIL__"])
        #expect(failPreCounter.unprivExistedDuringPre == true)
        #expect(fm.fileExists(atPath: unprivFile.path) == true)

        // 3b. Mixed batch + succeeding preCommand -> runs preCommand BEFORE unprivileged Trash and does NOT repeat it in mv chunk
        let okPreSudo = SudoRunner()
        let okPreCounter = Counter()
        let unprivPathCopy = unprivFile.path
        okPreSudo.authenticateOverride = { _ in
            okPreCounter.incAuth()
            return true
        }
        okPreSudo.runPrivilegedShellOverride = { cmd, _ in
            let existed = FileManager.default.fileExists(atPath: unprivPathCopy)
            okPreCounter.recordShell(cmd, unprivExists: existed)
            if cmd == "echo __MCL_PRE_OK__" {
                // Remove temp user file so test never pollutes ~/.Trash while still verifying execution ordering
                try? FileManager.default.removeItem(atPath: unprivPathCopy)
            }
            return (true, "")
        }
        let okPreTrash = TrashManager(sudoRunner: okPreSudo)
        _ = okPreTrash.moveToTrash(urls: [unprivFile, roFile], preCommand: "echo __MCL_PRE_OK__")
        #expect(okPreCounter.unprivExistedDuringPre == true)
        #expect(okPreCounter.authCalls == 0) // preCommand already authenticated sudo
        #expect(okPreCounter.shellCalls.count == 2)
        #expect(okPreCounter.shellCalls[0] == "echo __MCL_PRE_OK__")
        #expect(okPreCounter.shellCalls[1].contains("/bin/mv --"))
        #expect(!okPreCounter.shellCalls[1].contains("__MCL_PRE_OK__"))
    }

    @Test("[LOW-01] formatBytes rolls over rounding boundaries cleanly and rounds TB without overflow")
    func formatBytesRoundingBoundaries() {
        #expect(formatBytes(999_499) == "999 KB")
        #expect(formatBytes(999_500) == "1 MB")
        #expect(formatBytes(999_949_999) == "999.9 MB")
        #expect(formatBytes(999_950_000) == "1 GB")
        #expect(formatBytes(999_994_999_999) == "999.99 GB")
        #expect(formatBytes(999_995_000_000) == "1 TB")
        #expect(formatBytes(1_254_999_999_999) == "1.25 TB")
        #expect(formatBytes(1_255_000_000_000) == "1.26 TB")
        #expect(formatBytes(Int64.max).hasSuffix(" TB"))
    }

    @Test("[MEDIUM-02] HomebrewService.requiresInteractiveSudo detects sudo prompts during brew upgrade")
    func homebrewUpgradeAllSudoDetection() {
        let upgradeCaskPrompt = """
        ==> Upgrading 1 outdated package:
        docker 4.30 -> 4.31
        ==> Running installer for docker; the password may be necessary.
        sudo: a terminal is required to read the password; either use the -S option to read from standard input or configure an askpass helper
        """
        #expect(HomebrewService.requiresInteractiveSudo(output: upgradeCaskPrompt) == true)

        let normalUpgradeFailure = """
        ==> Upgrading 1 outdated package:
        1password-cli 2.29 -> 2.30
        Error: Download failed on Cask '1password-cli'
        """
        #expect(HomebrewService.requiresInteractiveSudo(output: normalUpgradeFailure) == false)
    }

    @Test("[MEDIUM-08] TUIWidgets.drawVirtualList aligns titles identically across unselected, selected, and protected rows")
    func virtualListLockIconAlignment() {
        let buf = ScreenBuffer(width: 60, height: 5)
        let rows = [
            ListRow(id: "1", title: "Alpha", isSelected: false, isProtected: false),
            ListRow(id: "2", title: "Beta", isSelected: true, isProtected: false),
            ListRow(id: "3", title: "Gamma", isSelected: false, isProtected: true)
        ]
        TUIWidgets.drawVirtualList(
            into: buf,
            y: 0,
            height: 3,
            rows: rows,
            cursor: 0,
            scrollOffset: 0,
            emptyMessage: "",
            isLoading: false,
            loadingMessage: "",
            tick: 0
        )

        func columnOf(_ char: String, onRow y: Int) -> Int? {
            let start = y * buf.width
            for col in 0..<buf.width {
                if buf.cells[start + col].text == char {
                    return col
                }
            }
            return nil
        }

        let colA = columnOf("A", onRow: 0)
        let colB = columnOf("B", onRow: 1)
        let colG = columnOf("G", onRow: 2)
        #expect(colA != nil)
        #expect(colA == colB)
        #expect(colA == colG)
    }

    @Test("TUIWidgets.drawBottomBar supports static busy indicator without spinner frames")
    func bottomBarStaticBusyIndicator() {
        let bufWithSpinner = ScreenBuffer(width: 80, height: 3)
        TUIWidgets.drawBottomBar(
            into: bufWithSpinner,
            confirm: nil,
            statusMessage: nil,
            statusIsError: false,
            isBusy: true,
            busyText: "Working...",
            tick: 0,
            showBusySpinner: true
        )
        let rowStart = 2 * bufWithSpinner.width
        let textWithSpinner = bufWithSpinner.cells[rowStart..<(rowStart + bufWithSpinner.width)].map(\.text).joined()
        #expect(textWithSpinner.contains("⠋ Working..."))

        let bufStatic = ScreenBuffer(width: 80, height: 3)
        TUIWidgets.drawBottomBar(
            into: bufStatic,
            confirm: nil,
            statusMessage: nil,
            statusIsError: false,
            isBusy: true,
            busyText: "Running brew upgrade... (this may take a while)",
            tick: 0,
            showBusySpinner: false
        )
        let textStatic = bufStatic.cells[rowStart..<(rowStart + bufStatic.width)].map(\.text).joined()
        #expect(!textStatic.contains("⠋"))
        #expect(textStatic.contains("• Running brew upgrade... (this may take a while)"))
    }

    @Test("[HIGH-01] Terminal.runInCookedMode releases lock before body, blocks inactive writes, and waitForTaskWithTimeout never hangs on blocked tasks")
    func terminalCookedModeLockReleaseAndShutdownTimeout() async {
        // 1. Verify Terminal.lock is strictly released BEFORE body() executes in runInCookedMode
        let term = Terminal()
        term.setActiveForTest(true)
        #expect(term.isActive == true)

        let (enteredStream, enteredCont) = AsyncStream<Void>.makeStream()
        let allowBodyExit = DispatchSemaphore(value: 0)
        let cookedTask = Task.detached(priority: .userInitiated) {
            term.runInCookedMode {
                enteredCont.yield()
                enteredCont.finish()
                _ = allowBodyExit.wait(timeout: .now() + 2.0)
                return 42
            }
        }

        for await _ in enteredStream { break }

        // While body() is blocked (simulating posix_spawn sudo password prompt),
        // isActive and writeRawIfActive MUST NOT deadlock on Terminal.lock and must report inactive.
        #expect(term.isActive == false)
        #expect(term.writeRawIfActive("should-not-write") == false)

        let renderer = ScreenRenderer()
        let buf = ScreenBuffer(width: 20, height: 2)
        buf.write(x: 0, y: 0, text: "hidden")
        renderer.flush(buf, to: term, forceFull: true)

        // Simulate SIGTERM arriving during cooked mode: enterRawMode must NOT re-enable raw mode
        Terminal.setTerminatePendingForTest(true)
        defer { Terminal.setTerminatePendingForTest(false) }

        allowBodyExit.signal()
        let bodyResult = await cookedTask.value
        #expect(bodyResult == 42)
        #expect(term.isActive == false)

        // 2. waitForTaskWithTimeout returns true immediately for fast tasks
        let fastTask: Task<Void, Never> = Task {
            _ = try? await Task.sleep(for: .milliseconds(20))
        }
        let fastStart = CFAbsoluteTimeGetCurrent()
        let fastDone = await waitForTaskWithTimeout(fastTask, seconds: 2.0)
        let fastElapsed = CFAbsoluteTimeGetCurrent() - fastStart
        #expect(fastDone == true)
        #expect(fastElapsed < 1.0)

        // 3. waitForTaskWithTimeout returns false promptly even when a task is blocked in a non-cancellable POSIX wait
        func blockOnSemaphore(_ sem: DispatchSemaphore) {
            _ = sem.wait(timeout: .now() + 5.0)
        }
        let blockSem = DispatchSemaphore(value: 0)
        let stuckTask: Task<Void, Never> = Task.detached {
            blockOnSemaphore(blockSem)
        }
        let stuckStart = CFAbsoluteTimeGetCurrent()
        let stuckDone = await waitForTaskWithTimeout(stuckTask, seconds: 0.15)
        let stuckElapsed = CFAbsoluteTimeGetCurrent() - stuckStart
        blockSem.signal()
        #expect(stuckDone == false)
        #expect(stuckElapsed < 1.0)
    }

    @Test("[HIGH-02..05] Dangling symlinks need no sudo, invalid bundle IDs blocked in Enhanced, privileged preCommand uses &&, and typed brew search is deterministic")
    func auditHighFixesRegressions() throws {
        // HIGH-02: User-owned dangling symlink in writable dir must NOT report isProtected or require sudo
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory
            .appendingPathComponent("mcl-test-high02-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        let danglingLink = tmpRoot.appendingPathComponent("dangling-user.link")
        try fm.createSymbolicLink(atPath: danglingLink.path, withDestinationPath: "/tmp/mcl-missing-\(UUID().uuidString)")
        #expect(danglingLink.isProtected == false)
        #expect(TrashManager.shared.requiresPrivileges(danglingLink) == false)

        // HIGH-03: Invalid bundle IDs must NOT match via bundleLastTwoComponents or formattedBaseBundleId
        let badBundleApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/UnrelatedName.app"),
            bundleIdentifier: "com.bad/id",
            appName: "UnrelatedName",
            appVersion: "1.0"
        )
        let badFetcher = AppPathsFetcher(appInfo: badBundleApp, allApps: [badBundleApp], sensitivity: .enhanced, steamGames: [])
        #expect(badFetcher.matchReasonForApp(
            normalizedItemName: "combadid",
            scannedItemURL: URL(fileURLWithPath: "\(homePath)/Library/Caches/combadid")
        ) == nil)

        let singleSegApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/OtherApp.app"),
            bundleIdentifier: "singlewordid",
            appName: "OtherApp",
            appVersion: "1.0"
        )
        let singleFetcher = AppPathsFetcher(appInfo: singleSegApp, allApps: [singleSegApp], sensitivity: .enhanced, steamGames: [])
        #expect(singleFetcher.matchReasonForApp(
            normalizedItemName: "singlewordid",
            scannedItemURL: URL(fileURLWithPath: "\(homePath)/Library/Caches/singlewordid")
        ) == nil)

        // HIGH-04: Privileged-only batch with preCommand must chain preCommand with && (not ;) so failure aborts mv
        let roDir = tmpRoot.appendingPathComponent("ro-dir", isDirectory: true)
        try fm.createDirectory(at: roDir, withIntermediateDirectories: true)
        let roFile = roDir.appendingPathComponent("item.dat")
        try "data".write(to: roFile, atomically: true, encoding: .utf8)
        #expect(chmod(roDir.path, 0o555) == 0)
        defer { _ = chmod(roDir.path, 0o755) }

        final class CmdCapture: @unchecked Sendable {
            private let lock = NSLock()
            var commands: [String] = []
            func add(_ c: String) { lock.lock(); commands.append(c); lock.unlock() }
        }
        let capture = CmdCapture()
        let mockSudo = SudoRunner()
        mockSudo.authenticateOverride = { _ in true }
        mockSudo.runPrivilegedShellOverride = { cmd, _ in
            capture.add(cmd)
            return (false, "preCommand failed")
        }
        let mockTrash = TrashManager(sudoRunner: mockSudo)
        let preRes = mockTrash.moveToTrash(urls: [roFile], preCommand: "false", forcePrivileged: true)
        #expect(preRes.success == false)
        #expect(capture.commands.first?.contains("( false ) && /bin/mkdir") == true)

        // HIGH-05: Typed brew search parser classifies formulae vs casks deterministically even for shared names
        let formulaPkgs = HomebrewService.parseTypedSearchOutput("==> Formulae\ndocker\nWarning: ignored\ndocker-compose\n", isCask: false, installedNames: ["formula:docker"])
        #expect(formulaPkgs.map(\.name) == ["docker", "docker-compose"])
        #expect(formulaPkgs.allSatisfy { !$0.isCask })
        #expect(formulaPkgs[0].isInstalled == true)
        #expect(formulaPkgs[1].isInstalled == false)

        let caskPkgs = HomebrewService.parseTypedSearchOutput("docker\ndocker-desktop\n", isCask: true, installedNames: ["cask:docker-desktop"])
        #expect(caskPkgs.map(\.name) == ["docker", "docker-desktop"])
        #expect(caskPkgs.allSatisfy { $0.isCask })
        #expect(caskPkgs[0].isInstalled == false)
        #expect(caskPkgs[1].isInstalled == true)
    }

    @Test("[MEDIUM & LOW] skipLibrarySubdirs sensitive dirs, Settings modal at height 12, pip protection/flag guard, and ScreenBuffer displayWidth")
    func auditMediumAndLowFixesRegressions() async {
        // MEDIUM-01: Sensitive Apple Library folders are excluded from AppPathsFetcher recursion
        for dir in ["Notes", "Passwords", "VoiceMemos", "Health"] {
            #expect(SearchConditions.skipLibrarySubdirs.contains(dir))
        }

        // MEDIUM-03: Settings modal renders cleanly at minimum terminal height 12
        let shortBuf = ScreenBuffer(width: 60, height: 12)
        TUIWidgets.drawSettingsModal(
            into: shortBuf,
            config: .default,
            selectedRow: 0,
            configPath: "\(homePath)/.config/mcl/config.json",
            addingFolder: false,
            folderDraft: ""
        )
        let renderedText = shortBuf.cells.map(\.text).joined()
        #expect(renderedText.contains("Settings"))
        #expect(renderedText.contains("Search Sensitivity"))

        // MEDIUM-05: OrphanScanner does not keep Google SDK hidden when zero Google apps are installed
        let noGoogleScanner = OrphanScanner(
            installedApps: [],
            sensitivity: .strict,
            utilitiesApps: [],
            steamGames: [],
            mdfindAppPaths: [],
            systemNames: [],
            cliIndex: InstalledCLIIndex(exactNames: [], longFormattedNames: [])
        )
        #expect(!noGoogleScanner.shouldSkipCandidate(
            name: "cctclearcutlogger",
            url: URL(fileURLWithPath: "\(homePath)/Library/Caches/cctclearcutlogger")
        ))

        // MEDIUM-08: DevScanner.uninstallPipPackages rejects flag-like names and protected PipPackageItems
        let badArgRes = await DevScanner.uninstallPipPackages(["--help"])
        #expect(!badArgRes.success)
        let brewPip = PipPackageItem(
            name: "requests",
            version: "2.32.0",
            location: "/opt/homebrew/lib/python3.13/site-packages",
            isProtected: true,
            protectionReason: "Homebrew"
        )
        let blockedPipRes = await DevScanner.uninstallPipPackages([brewPip])
        #expect(!blockedPipRes.success)

        // LOW-01: ScreenBuffer.displayWidth treats ⌘/⌥/⏎ as width 1, ⌚ as width 2, and ZWSP/BOM as width 0
        #expect(ScreenBuffer.displayWidth(of: "⌘") == 1)
        #expect(ScreenBuffer.displayWidth(of: "⌥") == 1)
        #expect(ScreenBuffer.displayWidth(of: "⏎") == 1)
        #expect(ScreenBuffer.displayWidth(of: "⌚") == 2)
        #expect(ScreenBuffer.displayWidth(of: "\u{200B}") == 0)
        #expect(ScreenBuffer.displayWidth(of: "\u{FEFF}") == 0)
    }

    @Test("ReleaseVerification validates GitHub HTTPS URLs, SemVer 2.0.0 ordering, and SHA-256 checksum formats")
    func releaseVerificationSafety() {
        // 1. HTTPS GitHub download URL allowlist & `/releases/latest` redirect tag extraction
        #expect(ReleaseVerification.isAllowedGitHubDownloadURL(URL(string: "https://github.com/Conniedbdh/macCLIner/releases/download/v1.8/mcl")!))
        #expect(ReleaseVerification.isAllowedGitHubDownloadURL(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/123")!))
        #expect(ReleaseVerification.isAllowedGitHubDownloadURL(URL(string: "https://release-assets.githubusercontent.com/abc")!))
        #expect(!ReleaseVerification.isAllowedGitHubDownloadURL(URL(string: "http://github.com/Conniedbdh/macCLIner/releases/download/v1.8/mcl")!))
        #expect(!ReleaseVerification.isAllowedGitHubDownloadURL(URL(string: "https://github.com.evil.example/mcl")!))
        #expect(!ReleaseVerification.isAllowedGitHubDownloadURL(URL(string: "https://evilgithubusercontent.com/mcl")!))
        #expect(!ReleaseVerification.isAllowedGitHubDownloadURL(URL(string: "file:///tmp/mcl")!))

        #expect(ReleaseVerification.extractReleaseTag(
            fromLatestRedirectURL: URL(string: "https://github.com/Conniedbdh/macCLIner/releases/tag/v1.8")!,
            repo: "Conniedbdh/macCLIner"
        ) == "v1.8")
        #expect(ReleaseVerification.extractReleaseTag(
            fromLatestRedirectURL: URL(string: "https://github.com/Conniedbdh/macCLIner/releases")!,
            repo: "Conniedbdh/macCLIner"
        ) == nil)
        #expect(ReleaseVerification.extractReleaseTag(
            fromLatestRedirectURL: URL(string: "https://evil.example/Conniedbdh/macCLIner/releases/tag/v1.8")!,
            repo: "Conniedbdh/macCLIner"
        ) == nil)
        #expect(ReleaseVerification.releaseDownloadURL(
            repo: "Conniedbdh/macCLIner",
            tag: "v1.8",
            assetName: "mcl"
        )?.absoluteString == "https://github.com/Conniedbdh/macCLIner/releases/download/v1.8/mcl")
        #expect(ReleaseVerification.releaseDownloadURL(
            repo: "Conniedbdh/macCLIner",
            tag: "../evil",
            assetName: "mcl"
        ) == nil)

        // 2. SemVer 2.0.0 precedence
        #expect(ReleaseVerification.isNewer(latest: "v1.8", current: "1.7") == true)
        #expect(ReleaseVerification.isNewer(latest: "1.10", current: "1.9") == true)
        #expect(ReleaseVerification.isNewer(latest: "1.7.0", current: "1.7") == false)
        #expect(ReleaseVerification.isNewer(latest: "1.7", current: "1.8") == false)
        #expect(ReleaseVerification.isNewer(latest: "1.8.0", current: "1.8.0-beta.2") == true)
        #expect(ReleaseVerification.isNewer(latest: "1.8.0-beta.2", current: "1.8.0") == false)
        #expect(ReleaseVerification.isNewer(latest: "1.8.0-beta.10", current: "1.8.0-beta.2") == true)
        #expect(ReleaseVerification.isNewer(latest: "1.8.0+build.42", current: "1.8.0+build.1") == false)
        #expect(ReleaseVerification.isNewer(latest: "not-a-version", current: "1.7") == false)

        // 3. SHA-256 checksum parsing (single-hash, shasum binary `*`, path prefix, multi-line checksums.txt, malformed)
        let validHex = String(repeating: "a1", count: 32)
        let upperHex = String(repeating: "B2", count: 32)
        let otherHex = String(repeating: "c3", count: 32)

        #expect(ReleaseVerification.extractExpectedSHA256(from: "\(validHex)\n", assetName: "mcl") == validHex)
        #expect(ReleaseVerification.extractExpectedSHA256(from: "\(upperHex)  mcl\n", assetName: "mcl") == upperHex.lowercased())
        #expect(ReleaseVerification.extractExpectedSHA256(from: "\(validHex) *mcl\n", assetName: "mcl") == validHex)
        #expect(ReleaseVerification.extractExpectedSHA256(from: "\(validHex)  dist/mcl\n", assetName: "mcl") == validHex)

        let multiLine = """
        \(otherHex)  other-binary
        \(validHex)  mcl
        """
        #expect(ReleaseVerification.extractExpectedSHA256(from: multiLine, assetName: "mcl") == validHex)
        #expect(ReleaseVerification.extractExpectedSHA256(from: multiLine, assetName: "missing-asset") == nil)
        #expect(ReleaseVerification.extractExpectedSHA256(from: "deadbeef  mcl\n", assetName: "mcl") == nil)
        #expect(ReleaseVerification.extractExpectedSHA256(from: "", assetName: "mcl") == nil)
    }

    @Test("Enhanced mode includes company & TeamID matching, keeps Google Shared SDK protected, and Settings draws Strict / Enhanced toggle")
    func mergedEnhancedModeAndSettingsToggle() {
        #expect(SearchSensitivityLevel.allCases == [.strict, .enhanced])
        #expect(SearchSensitivityLevel.strict.next() == .enhanced)
        #expect(SearchSensitivityLevel.enhanced.next() == .strict)

        // 1. Enhanced matches non-shared company & TeamID while Strict does not
        let indieApp = AppInfo(
            path: URL(fileURLWithPath: "/Applications/NovaPad.app"),
            bundleIdentifier: "com.acmeworks.novapad",
            appName: "NovaPad",
            appVersion: "1.0",
            teamIdentifier: "ZX98CV76BN"
        )
        let strictFetcher = AppPathsFetcher(appInfo: indieApp, allApps: [indieApp], sensitivity: .strict, steamGames: [])
        let enhancedFetcher = AppPathsFetcher(appInfo: indieApp, allApps: [indieApp], sensitivity: .enhanced, steamGames: [])

        let companyURL = URL(fileURLWithPath: "\(homePath)/Library/Caches/acmeworks-shared")
        let teamURL = URL(fileURLWithPath: "\(homePath)/Library/Group Containers/ZX98CV76BN.sync")
        #expect(strictFetcher.matchReasonForApp(normalizedItemName: "acmeworksshared", scannedItemURL: companyURL) == nil)
        #expect(enhancedFetcher.matchReasonForApp(normalizedItemName: "acmeworksshared", scannedItemURL: companyURL) == "company")
        #expect(strictFetcher.matchReasonForApp(normalizedItemName: "zx98cv76bnsync", scannedItemURL: teamURL) == nil)
        #expect(enhancedFetcher.matchReasonForApp(normalizedItemName: "zx98cv76bnsync", scannedItemURL: teamURL) == "TeamID")

        // 2. OrphanScanner always keeps Google Shared SDK protected in Enhanced when a Google app is installed
        let chrome = AppInfo(
            path: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            bundleIdentifier: "com.google.Chrome",
            appName: "Google Chrome",
            appVersion: "130.0"
        )
        let enhancedOrphans = OrphanScanner(
            installedApps: [chrome],
            sensitivity: .enhanced,
            utilitiesApps: [],
            steamGames: [],
            mdfindAppPaths: [],
            systemNames: [],
            cliIndex: InstalledCLIIndex(exactNames: [], longFormattedNames: [])
        )
        #expect(enhancedOrphans.shouldSkipCandidate(
            name: "cctclearcutlogger",
            url: URL(fileURLWithPath: "\(homePath)/Library/Caches/cctclearcutlogger")
        ))

        // 3. Settings modal renders "Strict / Enhanced" with active option in cyan bold and inactive in muted
        func findCellStyle(in buf: ScreenBuffer, forSubstring sub: String) -> CellStyle? {
            for y in 0..<buf.height {
                let rowStart = y * buf.width
                let rowText = buf.cells[rowStart..<(rowStart + buf.width)].map(\.text).joined()
                if let range = rowText.range(of: sub) {
                    let col = rowText.distance(from: rowText.startIndex, to: range.lowerBound)
                    return buf.cells[rowStart + col].style
                }
            }
            return nil
        }

        let strictBuf = ScreenBuffer(width: 72, height: 16)
        TUIWidgets.drawSettingsModal(
            into: strictBuf,
            config: MclConfig(searchSensitivity: .strict),
            selectedRow: 0,
            configPath: "\(homePath)/.config/mcl/config.json",
            addingFolder: false,
            folderDraft: ""
        )
        let sStrict = findCellStyle(in: strictBuf, forSubstring: "Strict")
        let sEnhanced = findCellStyle(in: strictBuf, forSubstring: "Enhanced")
        #expect(sStrict?.fg == Theme.cyan && sStrict?.bold == true)
        #expect(sEnhanced?.fg == Theme.muted && sEnhanced?.bold == false)

        let enhBuf = ScreenBuffer(width: 72, height: 16)
        TUIWidgets.drawSettingsModal(
            into: enhBuf,
            config: MclConfig(searchSensitivity: .enhanced),
            selectedRow: 0,
            configPath: "\(homePath)/.config/mcl/config.json",
            addingFolder: false,
            folderDraft: ""
        )
        let eStrict = findCellStyle(in: enhBuf, forSubstring: "Strict")
        let eEnhanced = findCellStyle(in: enhBuf, forSubstring: "Enhanced")
        #expect(eStrict?.fg == Theme.muted && eStrict?.bold == false)
        #expect(eEnhanced?.fg == Theme.cyan && eEnhanced?.bold == true)
    }
}

private extension SystemInventoryCache {
    func setSteamGamesLoaderForTest(_ loader: @escaping @Sendable () -> [SteamGameInfo]) {
        steamGamesLoader = loader
    }

    func seedTestEntries() {
        systemNamesCache = ["finder"]
        appleBOMIndexCache["/"] = ["/usr/bin/true"]
        steamGamesCache = []
        mdfindAppPathsCache = ["/Applications/Demo.app"]
        cliIndexCache = InstalledCLIIndex(exactNames: ["git"], longFormattedNames: [])
        thirdPartyBOMIndexCache["/"] = ["/usr/local/bin/demo": ["com.example.demo"]]
    }

    func seedVolumeTestEntries() {
        appleBOMIndexCache["/"] = ["/root/only"]
        appleBOMIndexCache["/Volumes/Other"] = ["/ext/only"]
    }

    func inspectTestEntries() -> (
        hasSystemNames: Bool,
        hasAppleBOM: Bool,
        hasSteam: Bool,
        hasMDfind: Bool,
        hasCLI: Bool,
        hasThirdPartyBOM: Bool
    ) {
        (
            systemNamesCache != nil,
            !appleBOMIndexCache.isEmpty,
            steamGamesCache != nil,
            mdfindAppPathsCache != nil,
            cliIndexCache != nil,
            !thirdPartyBOMIndexCache.isEmpty
        )
    }
}
