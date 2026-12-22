import Foundation

public struct PluginItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let category: String
    public let isDirectory: Bool
    public let size: Int64
    public let dateModified: Date
    public let isProtected: Bool
    public let isSelfProtected: Bool

    public init(
        name: String,
        path: String,
        category: String,
        isDirectory: Bool,
        size: Int64,
        dateModified: Date,
        isProtected: Bool = false,
        isSelfProtected: Bool = false
    ) {
        self.name = name
        self.path = path
        self.category = category
        self.isDirectory = isDirectory
        self.size = size
        self.dateModified = dateModified
        self.isProtected = isProtected
        self.isSelfProtected = isSelfProtected
    }
}

public enum PluginScanner {
    private static let recursiveCategories: Set<String> = [
        "Audio", "Fonts", "Motion Templates"
    ]

    private static let nonRecursablePluginPackageExtensions: Set<String> = [
        "component", "vst", "vst3", "dpm", "aaxplugin", "bundle", "lv2", "clap",
        "prefpane", "qlgenerator", "saver", "plugin", "webplugin", "colorpicker",
        "dictionary", "action", "workflow", "safariextz", "appex", "mdimporter",
        "service", "app", "wdgt", "framework", "kext"
    ]

    public static func scan(locations: Locations = Locations()) async -> [PluginItem] {
        struct RawPlugin: Sendable {
            let name: String
            let url: URL
            let category: String
            let isDirectory: Bool
            let dateModified: Date
        }

        let candidates: [RawPlugin] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var found: [RawPlugin] = []
            var seen = Set<String>()

            func walk(dirPath: String, category: String, depth: Int, maxDepth: Int) {
                guard !Task.isCancelled else { return }
                guard let contents = try? fm.contentsOfDirectory(
                    at: URL(fileURLWithPath: dirPath),
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) else { return }

                for url in contents {
                    if Task.isCancelled { break }
                    let name = url.lastPathComponent
                    guard !name.hasPrefix("."), !name.hasPrefix("~"), !name.lowercased().hasPrefix("com.apple.") else { continue }
                    let stdURL = url.standardizedFileURL
                    let stdPath = stdURL.path
                    let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey])
                    let isLink = (values?.isSymbolicLink == true) || stdURL.isSymlink
                    let isDir = !isLink && (values?.isDirectory ?? false)
                    let modified = values?.contentModificationDate ?? Date.distantPast

                    if shouldIncludeFile(name: name, isDirectory: isDir, category: category) {
                        if seen.insert(stdPath.lowercased()).inserted {
                            found.append(RawPlugin(name: name, url: stdURL, category: category, isDirectory: isDir, dateModified: modified))
                        }
                        continue
                    }

                    // Recurse into vendor subfolders (e.g. `VST3/FabFilter/Pro-Q 3.vst3`, `Fonts/JetBrainsMono/*.ttf`)
                    if isDir && depth < maxDepth {
                        let ext = (name as NSString).pathExtension.lowercased()
                        if ext.isEmpty || !nonRecursablePluginPackageExtensions.contains(ext) {
                            walk(dirPath: stdPath, category: category, depth: depth + 1, maxDepth: maxDepth)
                        }
                    }
                }
            }

            for (category, paths) in locations.plugins.subcategories.sorted(by: { $0.key < $1.key }) {
                let maxDepth = recursiveCategories.contains(category) ? 2 : 0
                for dirPath in paths where fm.fileExists(atPath: dirPath) {
                    if Task.isCancelled { break }
                    walk(dirPath: dirPath, category: category, depth: 0, maxDepth: maxDepth)
                }
            }
            return found
        }.value

        let items = await parallelMap(candidates, maxConcurrency: 8) { cand -> PluginItem? in
            if Task.isCancelled { return nil }
            let size = totalSizeOnDisk(for: cand.url)
            let prot = !TrashManager.shared.isSafeToDelete(cand.url.path)
            let selfProt = prot && SelfProtection.shared.isProtectedPath(cand.url.path)
            return PluginItem(
                name: cand.name,
                path: cand.url.path,
                category: cand.category,
                isDirectory: cand.isDirectory,
                size: size,
                dateModified: cand.dateModified,
                isProtected: prot,
                isSelfProtected: selfProt
            )
        }

        return items.compactMap { $0 }.sorted { lhs, rhs in
            if lhs.category != rhs.category {
                return lhs.category < rhs.category
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static let audioPluginExtensions: Set<String> = [
        "component", "vst", "vst3", "dpm", "aaxplugin", "bundle", "lv2", "clap"
    ]

    /// Checks whether `url` matches the allowed plugin extension rules for `category`.
    public static func matchesCategoryExtension(_ url: URL, category: String) -> Bool {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        return shouldIncludeFile(name: url.lastPathComponent, isDirectory: isDir, category: category)
    }

    public static func shouldIncludeFile(name: String, isDirectory: Bool, category: String) -> Bool {
        let lower = name.lowercased()
        switch category {
        case "Audio":
            let ext = (name as NSString).pathExtension.lowercased()
            return audioPluginExtensions.contains(ext)
        case "PreferencePanes":
            return lower.hasSuffix(".prefpane")
        case "QuickLook":
            return lower.hasSuffix(".qlgenerator")
        case "Screen Savers":
            return lower.hasSuffix(".saver")
        case "Internet Plug-Ins":
            return lower.hasSuffix(".plugin") || lower.hasSuffix(".webplugin")
        case "Core Image":
            return lower.hasSuffix(".plugin")
        case "ColorPickers":
            return lower.hasSuffix(".colorpicker")
        case "Fonts":
            return lower.hasSuffix(".ttf") || lower.hasSuffix(".otf") || lower.hasSuffix(".dfont") || lower.hasSuffix(".ttc")
        case "Dictionaries":
            return lower.hasSuffix(".dictionary")
        case "Automator":
            return lower.hasSuffix(".action") || lower.hasSuffix(".workflow")
        case "Safari Extensions":
            return lower.hasSuffix(".safariextz") || lower.hasSuffix(".appex")
        case "Motion Templates":
            return lower.hasSuffix(".motn") || lower.hasSuffix(".moti") || lower.hasSuffix(".motr")
                || lower.hasSuffix(".moef") || lower.hasSuffix(".fxplug") || lower.hasSuffix(".pluginkit")
                || lower.hasSuffix(".bundle") || lower.contains("template")
        case "Spotlight":
            return lower.hasSuffix(".mdimporter")
        case "Services":
            return lower.hasSuffix(".service")
        case "Address Book":
            return lower.hasSuffix(".plugin") || lower.hasSuffix(".bundle")
        case "Contextual Menu":
            return lower.hasSuffix(".plugin") || lower.hasSuffix(".bundle")
        case "Input Methods":
            return lower.hasSuffix(".app") || lower.hasSuffix(".bundle") || lower.hasSuffix(".inputplugin")
        case "Widgets":
            return lower.hasSuffix(".wdgt") || lower.hasSuffix(".appex")
        default:
            return true
        }
    }
}
