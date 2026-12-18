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
/// (`dlopen` + ObjC runtime — zero private SDK linking needed!) with automatic `pkgutil`/`lsbom` fallback.
public enum PKGManager {
    private static let packageKitLoaded: Bool = {
        dlopen("/System/Library/PrivateFrameworks/PackageKit.framework/PackageKit", RTLD_NOW) != nil
    }()

    public static func listPackages(volume: String = "/") async -> [PKGInfo] {
        await Task.detached(priority: .userInitiated) {
            if packageKitLoaded, let pkgs = loadViaPackageKit(volume: volume), !pkgs.isEmpty {
                return pkgs
            }
            return loadViaPkgutil()
        }.value
    }

    public static func loadBOMFiles(for package: PKGInfo) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            // Try lsbom directly on the .bom receipt (fast and reliable on macOS 27)
            if let bomPath = package.receiptStoragePaths.first(where: { $0.hasSuffix(".bom") }),
               FileManager.default.fileExists(atPath: bomPath) {
                let res = ProcessRunner.runSync(executable: "/usr/bin/lsbom", arguments: ["-f", "-s", bomPath])
                if res.succeeded {
                    let prefix = package.installLocation.hasSuffix("/") ? package.installLocation : package.installLocation + "/"
                    return res.stdout
                        .components(separatedBy: .newlines)
                        .compactMap { raw -> String? in
                            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty, trimmed != ".", !trimmed.contains("._") else { return nil }
                            let cleaned = trimmed.hasPrefix("./") ? String(trimmed.dropFirst(2)) : trimmed
                            let abs = cleaned.hasPrefix("/") ? cleaned : (prefix + cleaned)
                            return URL(fileURLWithPath: abs).standardizedFileURL.path
                        }
                }
            }

            // Fallback: pkgutil --files
            let res = ProcessRunner.runSync(executable: "/usr/sbin/pkgutil", arguments: ["--files", package.packageId])
            guard res.succeeded else { return [] }
            let prefix = package.installLocation.hasSuffix("/") ? package.installLocation : package.installLocation + "/"
            return res.stdout
                .components(separatedBy: .newlines)
                .compactMap { raw -> String? in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !trimmed.contains("._") else { return nil }
                    let abs = trimmed.hasPrefix("/") ? trimmed : (prefix + trimmed)
                    return URL(fileURLWithPath: abs).standardizedFileURL.path
                }
        }.value
    }

    /// Forgets a package receipt by moving its receipt files to Trash (uses `sudo` for `/var/db/receipts`).
    public static func forgetPackage(_ package: PKGInfo) async -> TrashResult {
        await Task.detached(priority: .userInitiated) {
            guard !package.isProtected else {
                return TrashResult(success: false, trashedCount: 0, skippedProtectedCount: 1, bundleFolderPath: nil, error: "Package is protected")
            }
            let urls = package.receiptStoragePaths.map { URL(fileURLWithPath: $0) }
            if !urls.isEmpty {
                return TrashManager.shared.moveToTrash(urls: urls, bundleName: "PKG-\(package.displayName)", forcePrivileged: true)
            }
            // Fallback to pkgutil --forget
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

    /// Moves selected existing BOM files + receipt files to Trash.
    public static func uninstallPackage(_ package: PKGInfo, selectedFiles: [String]) async -> TrashResult {
        await Task.detached(priority: .userInitiated) {
            guard !package.isProtected else {
                return TrashResult(success: false, trashedCount: 0, skippedProtectedCount: 1, bundleFolderPath: nil, error: "Package is protected")
            }
            let fm = FileManager.default
            var urls = selectedFiles
                .filter { fm.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
            for receipt in package.receiptStoragePaths where fm.fileExists(atPath: receipt) {
                urls.append(URL(fileURLWithPath: receipt))
            }
            return TrashManager.shared.moveToTrash(urls: urls, bundleName: "PKG-\(package.displayName)", forcePrivileged: true)
        }.value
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
                if pkgId.hasPrefix("com.apple.") { continue }

                let fileName = receipt._packageName?() ?? ""
                let version = receipt.packageVersion?() ?? ""
                let installLoc = receipt.installPrefixPath?() ?? "/"
                let processName = receipt.installProcessName?() ?? ""
                let installDate = receipt.installDate?()
                let storagePaths = receipt.receiptStoragePaths?() ?? []

                var bomSize: Int64 = 0
                var bomFiles: Int = 0
                if let bom = receipt._BOM?() {
                    if let sz = bom.totalSize?() { bomSize = Int64(sz) }
                    if let fc = bom.fileCount?() { bomFiles = Int(fc) }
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

    private static func loadViaPkgutil() -> [PKGInfo] {
        let res = ProcessRunner.runSync(executable: "/usr/sbin/pkgutil", arguments: ["--pkgs"])
        guard res.succeeded else { return [] }
        let fm = FileManager.default
        let ids = res.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("com.apple.") }

        var pkgs: [PKGInfo] = []
        for id in ids {
            let plistPath = "/var/db/receipts/\(id).plist"
            let bomPath = "/var/db/receipts/\(id).bom"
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
