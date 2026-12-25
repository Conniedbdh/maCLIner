import Foundation
import Darwin
import ObjectiveC

public struct PKGInfo: Identifiable, Hashable, Sendable {
    public var id: String { packageId }
    public let packageId: String
    public let packageFileName: String
    public let version: String
    public let installDate: Date?
    public let installLocation: String
    public let installProcessName: String
    public let receiptStoragePaths: [String]
    public let totalSizeFromBOM: Int64
    public let totalFilesInBOM: Int
    public let isProtected: Bool

    public var displayName: String {
        if !packageFileName.isEmpty {
            return packageFileName.replacingOccurrences(of: ".pkg", with: "")
        }
        return packageId
    }
}

/// Manages macOS `.pkg` receipts & BOM files using dynamically loaded `PackageKit.framework`
/// (`dlopen` + ObjC runtime — zero private SDK linking needed!) with automatic `/usr/sbin/pkgutil`/`/usr/bin/lsbom` fallback.
public enum PKGManager {
    private static let packageKitLoaded: Bool = {
        dlopen("/System/Library/PrivateFrameworks/PackageKit.framework/PackageKit", RTLD_NOW) != nil
    }()

    private struct ReceiptEntry: Sendable {
        let packageId: String
        let installLocation: String
        let bomPath: String?
    }

    public static func listPackages(volume: String = "/") async -> [PKGInfo] {
        await Task.detached(priority: .userInitiated) {
            if packageKitLoaded, let pkgs = loadViaPackageKit(volume: volume), !pkgs.isEmpty {
                return pkgs
            }
            return loadViaPkgutil(volume: volume)
        }.value
    }

    /// Normalizes PKG `InstallPrefixPath` so relative prefixes like `"Applications"` or `"."`
    /// resolve under `/` instead of the current working directory.
    public static func normalizeInstallPrefix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == "/" {
            return "/"
        }
        var path = trimmed
        if path.hasPrefix("./") {
            path = String(path.dropFirst(2))
        }
        if path.isEmpty || path == "." {
            return "/"
        }
        if !path.hasPrefix("/") {
            path = "/" + path
        }
        if !path.hasSuffix("/") {
            path += "/"
        }
        return path
    }

    /// Parses raw `/usr/bin/lsbom -f -s` or `/usr/sbin/pkgutil --only-files --files` output into normalized absolute paths.
    /// Filters AppleDouble resource forks (`lastPathComponent.hasPrefix("._")`) and `.DS_Store` without
    /// falsely rejecting paths that merely contain `._` in an intermediate directory or filename.
    public static func parseBOMListing(_ output: String, installPrefix: String) -> [String] {
        let prefix = normalizeInstallPrefix(installPrefix)
        return output
            .components(separatedBy: .newlines)
            .compactMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
                let cleaned = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
                guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else { return nil }
                let abs = cleaned.hasPrefix("/") ? cleaned : (prefix + cleaned)
                guard let normalized = normalizeAbsolutePath(abs) else { return nil }
                let lastComponent = (normalized as NSString).lastPathComponent
                if lastComponent.hasPrefix("._") || lastComponent == ".DS_Store" {
                    return nil
                }
                return normalized
            }
    }

    /// Canonicalizes a path for cross-package BOM ownership comparison (case-insensitive APFS + macOS firmlinks).
    public static func canonicalBOMPathKey(_ path: String) -> String {
        guard let norm = normalizeAbsolutePath(path) else {
            return path.lowercased()
        }
        var lower = norm.lowercased()
        let dataPrefix = "/system/volumes/data"
        if lower.hasPrefix(dataPrefix + "/") {
            lower = String(lower.dropFirst(dataPrefix.count))
        }
        if lower == "/var" || lower.hasPrefix("/var/") {
            return "/private" + lower
        }
        if lower == "/etc" || lower.hasPrefix("/etc/") {
            return "/private" + lower
        }
        if lower == "/tmp" || lower.hasPrefix("/tmp/") {
            return "/private" + lower
        }
        return lower
    }

    /// System-immutable prefixes already blocked unconditionally by `TrashManager` Layer A,
    /// so indexing Apple BOM entries under these prefixes would only waste RAM and CPU.
    private static let alwaysProtectedAppleBOMPrefixes: [String] = [
        "/system/", "/usr/bin/", "/usr/lib/", "/usr/libexec/", "/usr/sbin/", "/usr/share/",
        "/bin/", "/sbin/", "/private/etc/", "/private/var/db/", "/library/apple/"
    ]

    private static func isAlwaysProtectedAppleBOMPath(_ canonicalLowerPath: String) -> Bool {
        alwaysProtectedAppleBOMPrefixes.contains { canonicalLowerPath.hasPrefix($0) }
    }

    /// Filters out any candidate files that are still claimed by another installed package in `sharedBOMIndex`
    /// or by any Apple system receipt in `appleBOMPaths` (flat `Set<String>`).
    public static func filterUnsharedFiles(
        _ candidateFiles: [String],
        excludingPackageId: String,
        sharedBOMIndex: [String: Set<String>],
        appleBOMPaths: Set<String> = []
    ) -> (unshared: [String], skippedSharedCount: Int) {
        var unshared: [String] = []
        unshared.reserveCapacity(candidateFiles.count)
        var skippedShared = 0
        for file in candidateFiles {
            let key = canonicalBOMPathKey(file)
            let claimedByApple = appleBOMPaths.contains(key)
            let claimedByThirdParty = !claimedByApple
                && sharedBOMIndex[key]?.contains(where: { $0 != excludingPackageId }) == true
            if claimedByApple || claimedByThirdParty {
                skippedShared += 1
                continue
            }
            unshared.append(file)
        }
        return (unshared, skippedShared)
    }

    private static func buildBOMIndex(for targets: [ReceiptEntry]) async -> [String: Set<String>] {
        struct PackageBOMResult: Sendable {
            let packageId: String
            let files: [String]
        }

        let perPackageFiles: [PackageBOMResult] = await parallelMap(targets, maxConcurrency: 8) { entry in
            if Task.isCancelled {
                return PackageBOMResult(packageId: entry.packageId, files: [])
            }
            let files = readBOMFilesSync(
                packageId: entry.packageId,
                installLocation: entry.installLocation,
                bomPath: entry.bomPath
            )
            return PackageBOMResult(packageId: entry.packageId, files: files)
        }

        var index: [String: Set<String>] = [:]
        for item in perPackageFiles {
            if Task.isCancelled { return [:] }
            for file in item.files {
                let key = canonicalBOMPathKey(file)
                index[key, default: []].insert(item.packageId)
            }
        }
        return index
    }

    /// Builds a compact flat `Set<String>` of canonical paths claimed by `com.apple.*` receipts
    /// outside always-protected OS prefixes (cutting RAM from hundreds of MB to a few MB).
    public static func buildAppleBOMIndex(volume: String = "/") async -> Set<String> {
        let entries: [ReceiptEntry] = await Task.detached(priority: .userInitiated) {
            loadAllReceiptEntries(volume: volume).filter { entry in
                guard entry.packageId.lowercased().hasPrefix("com.apple.") else { return false }
                let normPrefix = canonicalBOMPathKey(normalizeInstallPrefix(entry.installLocation))
                let prefixWithSlash = normPrefix.hasSuffix("/") ? normPrefix : normPrefix + "/"
                return !isAlwaysProtectedAppleBOMPath(prefixWithSlash)
            }
        }.value

        let perPackageFiles: [[String]] = await parallelMap(entries, maxConcurrency: 8) { entry in
            if Task.isCancelled { return [] }
            return readBOMFilesSync(
                packageId: entry.packageId,
                installLocation: entry.installLocation,
                bomPath: entry.bomPath
            )
        }

        var pathSet = Set<String>()
        for files in perPackageFiles {
            if Task.isCancelled { return [] }
            for file in files {
                let key = canonicalBOMPathKey(file)
                if !isAlwaysProtectedAppleBOMPath(key) {
                    pathSet.insert(key)
                }
            }
        }
        return pathSet
    }

    /// Builds a BOM ownership index for third-party (non-Apple) receipts only.
    public static func buildThirdPartyBOMIndex(volume: String = "/") async -> [String: Set<String>] {
        let entries: [ReceiptEntry] = await Task.detached(priority: .userInitiated) {
            loadAllReceiptEntries(volume: volume).filter { !$0.packageId.lowercased().hasPrefix("com.apple.") }
        }.value
        return await buildBOMIndex(for: entries)
    }

    public static func loadBOMFiles(for package: PKGInfo) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let bomPath = package.receiptStoragePaths.first(where: { $0.hasSuffix(".bom") })
            return readBOMFilesSync(
                packageId: package.packageId,
                installLocation: package.installLocation,
                bomPath: bomPath
            )
        }.value
    }

    /// Forgets a package receipt by moving its receipt files to Trash (uses `sudo` for `/private/var/db/receipts`).
    public static func forgetPackage(_ package: PKGInfo) async -> TrashResult {
        await Task.detached(priority: .userInitiated) {
            guard !package.isProtected, !package.packageId.lowercased().hasPrefix("com.apple.") else {
                return TrashResult(success: false, trashedCount: 0, skippedProtectedCount: 1, bundleFolderPath: nil, error: "Package is protected")
            }
            let urls = package.receiptStoragePaths.map { URL(fileURLWithPath: $0) }
            if !urls.isEmpty {
                return TrashManager.shared.moveToTrash(
                    urls: urls,
                    bundleName: "PKG-\(package.displayName)",
                    forcePrivileged: true,
                    allowThirdPartyPkgReceipts: true
                )
            }
            guard !package.packageId.isEmpty, !package.packageId.hasPrefix("-") else {
                return TrashResult(success: false, trashedCount: 0, skippedProtectedCount: 1, bundleFolderPath: nil, error: "Invalid package identifier")
            }
            // Fallback to /usr/sbin/pkgutil --forget
            let res = SudoRunner.shared.runPrivilegedShell(
                "/usr/sbin/pkgutil --forget \(shellQuote(package.packageId))",
                reason: "Administrator privileges required to forget package \(package.packageId)."
            )
            return TrashResult(
                success: res.success,
                trashedCount: res.success ? 1 : 0,
                skippedProtectedCount: 0,
                bundleFolderPath: nil,
                error: res.success ? nil : res.output
            )
        }.value
    }

    /// Moves selected existing BOM files (excluding any files still claimed by another installed `.pkg` receipt)
    /// plus this package's receipt files to Trash using batched privileged moves.
    /// Uses session-cached Apple + third-party BOM indices sequentially without copying `appleBOMIndex`.
    public static func uninstallPackage(
        _ package: PKGInfo,
        selectedFiles: [String],
        sharedBOMIndex: [String: Set<String>]? = nil,
        appleBOMPaths: Set<String>? = nil
    ) async -> TrashResult {
        guard !package.isProtected, !package.packageId.lowercased().hasPrefix("com.apple.") else {
            return TrashResult(success: false, trashedCount: 0, skippedProtectedCount: 1, bundleFolderPath: nil, error: "Package is protected")
        }

        guard !selectedFiles.isEmpty else {
            return await forgetPackage(package)
        }

        let thirdPartyIndex: [String: Set<String>]
        let applePaths: Set<String>
        if let precomputed = sharedBOMIndex {
            thirdPartyIndex = precomputed
            applePaths = appleBOMPaths ?? []
        } else {
            async let appleTask = SystemInventoryCache.shared.appleBOMIndex()
            async let thirdPartyTask = SystemInventoryCache.shared.thirdPartyBOMIndex()
            (applePaths, thirdPartyIndex) = await (appleTask, thirdPartyTask)
        }
        let (unsharedFiles, skippedSharedCount) = filterUnsharedFiles(
            selectedFiles,
            excludingPackageId: package.packageId,
            sharedBOMIndex: thirdPartyIndex,
            appleBOMPaths: applePaths
        )

        let existingTargets: [URL] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var urls = unsharedFiles
                .filter { fm.fileExists(atPath: $0) || isSymlinkAtPath($0) }
                .map { URL(fileURLWithPath: $0) }
            for receipt in package.receiptStoragePaths where fm.fileExists(atPath: receipt) || isSymlinkAtPath(receipt) {
                urls.append(URL(fileURLWithPath: receipt))
            }
            return urls
        }.value

        if existingTargets.isEmpty {
            let forgot = await forgetPackage(package)
            if skippedSharedCount == 0 {
                return forgot
            }
            return TrashResult(
                success: forgot.success,
                trashedCount: forgot.trashedCount,
                skippedProtectedCount: forgot.skippedProtectedCount + skippedSharedCount,
                bundleFolderPath: forgot.bundleFolderPath,
                error: forgot.error,
                trashedURLs: forgot.trashedURLs
            )
        }

        return await Task.detached(priority: .userInitiated) {
            let result = TrashManager.shared.moveToTrash(
                urls: existingTargets,
                bundleName: "PKG-\(package.displayName)",
                forcePrivileged: true,
                allowThirdPartyPkgReceipts: true
            )
            if skippedSharedCount == 0 {
                return result
            }
            return TrashResult(
                success: result.success,
                trashedCount: result.trashedCount,
                skippedProtectedCount: result.skippedProtectedCount + skippedSharedCount,
                bundleFolderPath: result.bundleFolderPath,
                error: result.error,
                trashedURLs: result.trashedURLs
            )
        }.value
    }

    // MARK: - Internal BOM Reader

    private static func readBOMFilesSync(
        packageId: String,
        installLocation: String,
        bomPath: String?
    ) -> [String] {
        // Prefer /usr/bin/lsbom directly on the .bom receipt (fast and includes regular files + symlinks via `-f -l`, excluding shared directories)
        if let bomPath, FileManager.default.fileExists(atPath: bomPath) {
            let res = ProcessRunner.runSync(
                executable: "/usr/bin/lsbom",
                arguments: ["-f", "-l", "-s", bomPath],
                environment: ProcessRunner.systemEnvironment
            )
            if res.succeeded {
                return parseBOMListing(res.stdout, installPrefix: installLocation)
            }
        }

        guard !packageId.isEmpty, !packageId.hasPrefix("-") else {
            return []
        }

        // Fallback: /usr/sbin/pkgutil --only-files --files (never return shared directories!)
        let res = ProcessRunner.runSync(
            executable: "/usr/sbin/pkgutil",
            arguments: ["--only-files", "--files", packageId],
            environment: ProcessRunner.systemEnvironment
        )
        guard res.succeeded else { return [] }
        return parseBOMListing(res.stdout, installPrefix: installLocation)
    }

    /// Loads ALL installed receipts (including `com.apple.*`) for shared BOM ownership indexing.
    private static func loadAllReceiptEntries(volume: String) -> [ReceiptEntry] {
        if packageKitLoaded, let pkEntries = loadAllReceiptEntriesViaPackageKit(volume: volume), !pkEntries.isEmpty {
            return pkEntries
        }
        return loadAllReceiptEntriesViaPkgutil(volume: volume)
    }

    // MARK: - Dynamic PackageKit Bridge (ARC-safe @objc optional dispatch)

    @objc private protocol PKReceiptAPI {
        @objc optional static func receiptsOnVolumeAtPath(_ path: String) -> [AnyObject]?
        @objc optional func packageIdentifier() -> String?
        @objc optional func _packageName() -> String?
        @objc optional func packageVersion() -> String?
        @objc optional func installPrefixPath() -> String?
        @objc optional func installProcessName() -> String?
        @objc optional func installDate() -> Date?
        @objc optional func receiptStoragePaths() -> [String]?
        @objc optional func _BOM() -> AnyObject?
    }

    @objc private protocol PKBOMAPI {
        @objc optional func totalSize() -> UInt64
        @objc optional func fileCount() -> UInt64
    }

    private static func loadAllReceiptEntriesViaPackageKit(volume: String) -> [ReceiptEntry]? {
        autoreleasepool {
            guard let receiptClass: AnyClass = NSClassFromString("PKReceipt"),
                  let receipts = receiptClass.receiptsOnVolumeAtPath?(volume) else {
                return nil
            }

            var entries: [ReceiptEntry] = []
            entries.reserveCapacity(receipts.count)

            for receipt in receipts {
                guard let pkgId = receipt.packageIdentifier?(), !pkgId.isEmpty else { continue }
                let installLoc = receipt.installPrefixPath?() ?? "/"
                let storagePaths = receipt.receiptStoragePaths?() ?? []
                let bomPath = storagePaths.first(where: { $0.hasSuffix(".bom") })
                entries.append(ReceiptEntry(
                    packageId: pkgId,
                    installLocation: installLoc,
                    bomPath: bomPath
                ))
            }
            return entries
        }
    }

    private static func loadAllReceiptEntriesViaPkgutil(volume: String = "/") -> [ReceiptEntry] {
        let res = ProcessRunner.runSync(
            executable: "/usr/sbin/pkgutil",
            arguments: ["--volume", volume, "--pkgs"],
            environment: ProcessRunner.systemEnvironment
        )
        guard res.succeeded else { return [] }
        let fm = FileManager.default
        let ids = res.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var entries: [ReceiptEntry] = []
        entries.reserveCapacity(ids.count)
        for id in ids {
            let plistPath = "/private/var/db/receipts/\(id).plist"
            var location = "/"
            if let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
               let loc = dict["InstallPrefixPath"] as? String {
                location = loc
            }
            let candidates = [
                "/private/var/db/receipts/\(id).bom",
                "/System/Library/Receipts/\(id).bom"
            ]
            let bomPath = candidates.first { fm.fileExists(atPath: $0) }
            entries.append(ReceiptEntry(packageId: id, installLocation: location, bomPath: bomPath))
        }
        return entries
    }

    private static func loadViaPackageKit(volume: String) -> [PKGInfo]? {
        autoreleasepool {
            guard let receiptClass: AnyClass = NSClassFromString("PKReceipt"),
                  let receipts = receiptClass.receiptsOnVolumeAtPath?(volume) else {
                return nil
            }

            var packages: [PKGInfo] = []
            packages.reserveCapacity(receipts.count)

            for receipt in receipts {
                guard let pkgId = receipt.packageIdentifier?(), !pkgId.isEmpty else { continue }
                // Hide Apple OS & built-in Apple MAS receipts (matches Pearcleaner's PackageView filter)
                if pkgId.lowercased().hasPrefix("com.apple.") { continue }

                let fileName = receipt._packageName?() ?? ""
                let version = receipt.packageVersion?() ?? ""
                let installLoc = receipt.installPrefixPath?() ?? "/"
                let processName = receipt.installProcessName?() ?? ""
                let installDate = receipt.installDate?()
                let storagePaths = receipt.receiptStoragePaths?() ?? []

                var bomSize: Int64 = 0
                var bomFiles: Int = 0
                if let bom = receipt._BOM?() {
                    if let sz = bom.totalSize?() { bomSize = Int64(clamping: sz) }
                    if let fc = bom.fileCount?() { bomFiles = Int(clamping: fc) }
                }

                let isProt = SelfProtection.shared.isProtectedIdentifier(pkgId)
                    || storagePaths.contains(where: { SelfProtection.shared.isProtectedPath($0) })

                packages.append(PKGInfo(
                    packageId: pkgId,
                    packageFileName: fileName,
                    version: version,
                    installDate: installDate,
                    installLocation: installLoc,
                    installProcessName: processName,
                    receiptStoragePaths: storagePaths,
                    totalSizeFromBOM: bomSize,
                    totalFilesInBOM: bomFiles,
                    isProtected: isProt
                ))
            }

            return packages.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }
    }

    // MARK: - Fallback via /usr/sbin/pkgutil

    private static func loadViaPkgutil(volume: String = "/") -> [PKGInfo] {
        let res = ProcessRunner.runSync(
            executable: "/usr/sbin/pkgutil",
            arguments: ["--volume", volume, "--pkgs"],
            environment: ProcessRunner.systemEnvironment
        )
        guard res.succeeded else { return [] }
        let fm = FileManager.default
        let ids = res.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("com.apple.") }

        var pkgs: [PKGInfo] = []
        for id in ids {
            let plistPath = "/private/var/db/receipts/\(id).plist"
            let bomPath = "/private/var/db/receipts/\(id).bom"
            var version = ""
            var location = "/"
            var installDate: Date? = nil
            var processName = ""

            if let dict = NSDictionary(contentsOfFile: plistPath) as? [String: Any] {
                version = (dict["PackageVersion"] as? String) ?? ""
                location = (dict["InstallPrefixPath"] as? String) ?? "/"
                installDate = dict["InstallDate"] as? Date
                processName = (dict["InstallProcessName"] as? String) ?? ""
            }
            var storage: [String] = []
            if fm.fileExists(atPath: plistPath) { storage.append(plistPath) }
            if fm.fileExists(atPath: bomPath) { storage.append(bomPath) }

            pkgs.append(PKGInfo(
                packageId: id,
                packageFileName: "",
                version: version,
                installDate: installDate,
                installLocation: location,
                installProcessName: processName,
                receiptStoragePaths: storage,
                totalSizeFromBOM: 0,
                totalFilesInBOM: 0,
                isProtected: SelfProtection.shared.isProtectedIdentifier(id)
            ))
        }
        return pkgs.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}
