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

    public init(
        name: String,
        path: String,
        category: String,
        isDirectory: Bool,
        size: Int64,
        dateModified: Date,
        isProtected: Bool = false
    ) {
        self.name = name
        self.path = path
        self.category = category
        self.isDirectory = isDirectory
        self.size = size
        self.dateModified = dateModified
        self.isProtected = isProtected
    }
}

public enum PluginScanner {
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

            for (category, paths) in locations.plugins.subcategories.sorted(by: { $0.key < $1.key }) {
                for dirPath in paths where fm.fileExists(atPath: dirPath) {
                    if Task.isCancelled { break }
                    guard let contents = try? fm.contentsOfDirectory(
                        at: URL(fileURLWithPath: dirPath),
                        includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                        options: [.skipsHiddenFiles]
                    ) else { continue }

                    for url in contents {
                        let name = url.lastPathComponent
                        guard !name.hasPrefix("."), !name.hasPrefix("~"), !name.lowercased().hasPrefix("com.apple.") else { continue }
                        let stdPath = url.standardizedFileURL.path
                        guard seen.insert(stdPath).inserted else { continue }
                        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                        let isDir = values?.isDirectory ?? false
                        let modified = values?.contentModificationDate ?? Date.distantPast
                        guard shouldIncludeFile(name: name, isDirectory: isDir, category: category) else { continue }
                        found.append(RawPlugin(name: name, url: url.standardizedFileURL, category: category, isDirectory: isDir, dateModified: modified))
                    }
                }
            }
            return found
        }.value

        let items = await parallelMap(candidates, maxConcurrency: 8) { cand -> PluginItem? in
            if Task.isCancelled { return nil }
            let size = totalSizeOnDisk(for: cand.url)
            let prot = !TrashManager.shared.isSafeToDelete(cand.url.path)
            return PluginItem(
                name: cand.name,
                path: cand.url.path,
                category: cand.category,
                isDirectory: cand.isDirectory,
                size: size,
                dateModified: cand.dateModified,
                isProtected: prot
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
            return isDirectory || lower.contains("template") || lower.hasSuffix(".motn")
        case "Spotlight":
            return lower.hasSuffix(".mdimporter")
        case "Services":
            return lower.hasSuffix(".service")
        case "Address Book":
            return isDirectory || lower.hasSuffix(".plugin")
        case "Contextual Menu":
            return isDirectory || lower.hasSuffix(".plugin") || lower.hasSuffix(".bundle")
        case "Input Methods":
            return isDirectory || lower.hasSuffix(".app") || lower.hasSuffix(".bundle")
        case "Widgets":
            return lower.hasSuffix(".wdgt") || lower.hasSuffix(".appex")
        default:
            return true
        }
    }
}
