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
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var items: [PluginItem] = []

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
                        guard !name.hasPrefix("."), !name.hasPrefix("~") else { continue }
                        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                        let isDir = values?.isDirectory ?? false
                        let modified = values?.contentModificationDate ?? Date.distantPast
                        guard shouldIncludeFile(name: name, isDirectory: isDir, category: category) else { continue }

                        let size = totalSizeOnDisk(for: url)
                        let prot = !TrashManager.shared.isSafeToDelete(url.path)
                        items.append(PluginItem(
                            name: name,
                            path: url.path,
                            category: category,
                            isDirectory: isDir,
                            size: size,
                            dateModified: modified,
                            isProtected: prot
                        ))
                    }
                }
            }

            return items.sorted { lhs, rhs in
                if lhs.category != rhs.category {
                    return lhs.category < rhs.category
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }.value
    }

    public static func shouldIncludeFile(name: String, isDirectory: Bool, category: String) -> Bool {
        let lower = name.lowercased()
        switch category {
        case "Audio":
            return true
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
