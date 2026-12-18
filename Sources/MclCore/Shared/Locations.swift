import Foundation

public struct Locations: Sendable {
    public struct Category: Sendable {
        public let name: String
        public var paths: [String]
    }

    public struct PluginCategory: Sendable {
        public let name: String
        public var subcategories: [String: [String]]
    }

    public static let standardLibrarySubdirectories: Set<String> = [
        "Application Scripts",
        "Application Support",
        "Caches",
        "Containers",
        "Group Containers",
        "HTTPStorages",
        "Internet Plug-Ins",
        "LaunchAgents",
        "LaunchDaemons",
        "Logs",
        "Preferences",
        "PreferencePanes",
        "PrivilegedHelperTools",
        "Saved Application State",
        "Services",
        "WebKit",
        "Extensions",
        "Frameworks"
    ]

    public let cacheDir: String
    public let tempDir: String
    public var apps: Category
    public var reverse: Category
    public var plugins: PluginCategory

    public init() {
        let h = homePath
        let (cacheDir, tempDir) = darwinCacheAndTempDirs()
        self.cacheDir = cacheDir
        self.tempDir = tempDir

        var appPaths: [String] = [
            "\(h)",
            "\(h)/.config",
            "\(h)/Documents",
            "\(h)/Desktop",
            "\(h)/Applications",
            "\(h)/Library",
            "\(h)/Library/Application Scripts",
            "\(h)/Library/Application Support",
            "\(h)/Library/Application Support/CrashReporter",
            "\(h)/Library/Application Support/Steam/steamapps",
            "\(h)/Library/Application Support/Steam/steamapps/common",
            "\(h)/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments",
            "\(h)/Library/Containers",
            "\(h)/Library/Caches",
            "\(h)/Library/Caches/com.apple.helpd/Generated",
            "\(h)/Library/Caches/com.crashlytics",
            "\(h)/Library/Caches/com.google.SoftwareUpdate",
            "\(h)/Library/Caches/com.google.Keystone",
            "\(h)/Library/Caches/org.sparkle-project.Sparkle",
            "\(h)/Library/Caches/com.segment.analytics",
            "\(h)/Library/Caches/SentryCrash",
            "\(h)/Library/Caches/Rollbar",
            "\(h)/Library/Caches/Amplitude",
            "\(h)/Library/Caches/Realm",
            "\(h)/Library/Caches/Parse",
            "\(h)/Library/Group Containers",
            "\(h)/Library/HTTPStorages",
            "\(h)/Library/Internet Plug-Ins",
            "\(h)/Library/LaunchAgents",
            "\(h)/Library/Logs",
            "\(h)/Library/Logs/DiagnosticReports",
            "\(h)/Library/Preferences",
            "\(h)/Library/PreferencePanes",
            "\(h)/Library/Preferences/ByHost",
            "\(h)/Library/Saved Application State",
            "\(h)/Library/Services",
            "\(h)/Library/WebKit",
            "/Applications",
            "/Users/Shared",
            "/Users/Library",
            "/Users/Shared/Library/Application Support",
            "/Library",
            "/Library/Application Support",
            "/Library/Application Support/CrashReporter",
            "/Library/Caches",
            "/Library/Extensions",
            "/Library/Internet Plug-Ins",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/Logs",
            "/Library/Logs/DiagnosticReports",
            "/Library/Preferences",
            "/Library/PrivilegedHelperTools",
            "/private/var/db/receipts",
            "/private/tmp",
            "/usr/local/bin",
            "/usr/local/etc",
            "/usr/local/opt",
            "/usr/local/sbin",
            "/usr/local/share",
            "/usr/local/var",
            cacheDir,
            tempDir
        ]

        for folder in listAppSupportDirectories() {
            appPaths.append("\(h)/Library/Application Support/\(folder)")
        }

        self.apps = Category(name: "Apps", paths: appPaths)

        self.reverse = Category(name: "Reverse", paths: [
            "\(h)/Library/Application Scripts",
            "\(h)/Library/Application Support",
            "\(h)/Library/Application Support/Caches",
            "\(h)/Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments",
            "\(h)/Library/Containers",
            "\(h)/Library/Caches",
            "\(h)/Library/HTTPStorages",
            "\(h)/Library/Internet Plug-Ins",
            "\(h)/Library/LaunchAgents",
            "\(h)/Library/Logs",
            "\(h)/Library/Preferences",
            "\(h)/Library/PreferencePanes",
            "\(h)/Library/Preferences/ByHost",
            "\(h)/Library/Saved Application State",
            "\(h)/Library/WebKit",
            "/Users/Shared/Library/Application Support",
            "/Library/Application Support",
            "/Library/Application Support/CrashReporter",
            "/Library/Internet Plug-Ins",
            "/Library/LaunchAgents",
            "/Library/LaunchDaemons",
            "/Library/PrivilegedHelperTools",
        ])

        self.plugins = PluginCategory(name: "Plugins", subcategories: [
            "Audio": [
                "\(h)/Library/Audio/Plug-Ins/Components",
                "\(h)/Library/Audio/Plug-Ins/HAL",
                "\(h)/Library/Audio/Plug-Ins/MAS",
                "\(h)/Library/Audio/Plug-Ins/VST",
                "\(h)/Library/Audio/Plug-Ins/VST3",
                "\(h)/Library/Audio/Plug-Ins/CLAP",
                "/Library/Audio/Plug-Ins/HAL",
                "/Library/Audio/Plug-Ins/VST",
                "/Library/Audio/Plug-Ins/VST3",
                "/Library/Audio/Plug-Ins/CLAP",
                "/Library/Audio/Plug-Ins/Components",
                "/Library/Application Support/Avid/Audio/Plug-Ins",
                "/Library/Application Support/Digidesign/Plug-Ins"
            ],
            "PreferencePanes": [
                "/Library/PreferencePanes",
                "\(h)/Library/PreferencePanes"
            ],
            "QuickLook": [
                "/Library/QuickLook",
                "\(h)/Library/QuickLook"
            ],
            "Screen Savers": [
                "/Library/Screen Savers",
                "\(h)/Library/Screen Savers"
            ],
            "Internet Plug-Ins": [
                "/Library/Internet Plug-Ins",
                "\(h)/Library/Internet Plug-Ins"
            ],
            "Core Image": [
                "/Library/CoreImage",
                "\(h)/Library/CoreImage"
            ],
            "ColorPickers": [
                "/Library/ColorPickers",
                "\(h)/Library/ColorPickers"
            ],
            "Fonts": [
                "\(h)/Library/Fonts"
            ],
            "Dictionaries": [
                "/Library/Dictionaries",
                "\(h)/Library/Dictionaries"
            ],
            "Automator": [
                "/Library/Automator",
                "\(h)/Library/Automator"
            ],
            "Safari Extensions": [
                "/Library/Safari/Extensions",
                "\(h)/Library/Safari/Extensions"
            ],
            "Motion Templates": [
                "\(h)/Movies/Motion Templates",
                "/Library/Application Support/Final Cut Pro System Support/Plug-ins"
            ],
            "Spotlight": [
                "/Library/Spotlight",
                "\(h)/Library/Spotlight"
            ],
            "Services": [
                "/Library/Services",
                "\(h)/Library/Services"
            ],
            "Address Book": [
                "\(h)/Library/Address Book Plug-Ins"
            ],
            "Contextual Menu": [
                "/Library/Contextual Menu Items",
                "\(h)/Library/Contextual Menu Items"
            ],
            "Input Methods": [
                "/Library/Input Methods",
                "\(h)/Library/Input Methods"
            ],
            "Widgets": [
                "/Library/Widgets",
                "\(h)/Library/Widgets"
            ]
        ])
    }
}
