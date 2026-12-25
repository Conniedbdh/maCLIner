import Foundation

public struct AppCondition: Sendable {
    public let bundleId: String
    public let rawBundleId: String
    public let bundleIdPrefixes: [String]
    public let include: [String]
    public let exclude: [String]
    public let includeForce: [URL]
    public let excludeForce: [URL]
    /// Expanded standardized paths regardless of current disk existence (used for sibling/orphan matching & tests).
    public let includeForcePaths: [String]
    public let excludeForcePaths: [String]

    public init(
        bundleId: String = "",
        bundleIdPrefixes: [String] = [],
        include: [String],
        exclude: [String],
        includeForce: [String] = [],
        excludeForce: [String] = []
    ) {
        let trimmedId = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawBundleId = trimmedId.lowercased()
        self.bundleId = trimmedId.isEmpty ? "" : trimmedId.pearFormat()
        self.bundleIdPrefixes = bundleIdPrefixes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        self.include = include.map { $0.pearFormat() }.filter { !$0.isEmpty }
        self.exclude = exclude.map { $0.pearFormat() }.filter { !$0.isEmpty }

        let expandedInclude = includeForce.map { URL(fileURLWithPath: expandTilde($0)).standardizedFileURL.path }
        let expandedExclude = excludeForce.map { URL(fileURLWithPath: expandTilde($0)).standardizedFileURL.path }
        self.includeForcePaths = expandedInclude
        self.excludeForcePaths = expandedExclude

        self.includeForce = expandedInclude.compactMap { path in
            FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        self.excludeForce = expandedExclude.compactMap { path in
            FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
    }

    /// Strict exact bundle identifier match (`==`), plus explicit prefix matching ONLY via `bundleIdPrefixes`.
    public func matches(bundleIdentifier rawId: String, formattedBundleId: String? = nil) -> Bool {
        let lowerRaw = rawId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let formatted = formattedBundleId ?? (lowerRaw.isEmpty ? "" : lowerRaw.pearFormat())
        if !bundleId.isEmpty && !formatted.isEmpty && formatted == bundleId {
            return true
        }
        if !lowerRaw.isEmpty {
            for prefix in bundleIdPrefixes where lowerRaw.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }
}

public struct SkipCondition: Sendable {
    public let skipPrefix: [String]
    public let allowPrefixes: [String]
    public let skipPaths: [String]
}

public enum SearchConditions {
    public static func appConditions() -> [AppCondition] {
        let h = homePath
        return [
            AppCondition(
                bundleId: "com.apple.dt.xcode",
                include: ["com.apple.dt", "xcode", "coresimulator", "iphonesimulator"],
                exclude: ["com.robotsandpencils.xcodesapp", "com.xcodesorg.xcodesapp", "com.oneminutegames.xcodecleaner", "io.hyperapp.xcodecleaner", "available-xcodes", "xcodes", "cleaner for xcode"],
                includeForce: ["\(h)/Library/Containers/com.apple.iphonesimulator.ShareExtension"]
            ),
            AppCondition(
                bundleId: "com.robotsandpencils.xcodesapp",
                include: [],
                exclude: ["com.apple.dt.xcode", "com.oneminutegames.xcodecleaner", "io.hyperapp.xcodecleaner"]
            ),
            AppCondition(
                bundleId: "com.xcodesorg.xcodesapp",
                include: [],
                exclude: ["com.apple.dt.xcode", "com.oneminutegames.xcodecleaner", "io.hyperapp.xcodecleaner"]
            ),
            AppCondition(
                bundleId: "io.hyperapp.xcodecleaner",
                include: [],
                exclude: ["com.robotsandpencils.xcodesapp", "com.oneminutegames.xcodecleaner", "com.apple.dt.xcode", "xcodes.json"]
            ),
            AppCondition(bundleId: "us.zoom.xos", include: ["us.zoom", "zoom.us", "zoomus"], exclude: []),
            AppCondition(bundleId: "com.brave.browser", include: ["bravebrowser"], exclude: ["bravebrowserbeta", "bravebrowsernightly"]),
            AppCondition(bundleId: "com.okta.mobile", include: ["oktamobile", "comokta"], exclude: []),
            AppCondition(
                bundleId: "com.google.chrome",
                include: ["googlechrome", "comgooglechrome"],
                exclude: ["iterm", "chromefeaturestate", "monochrome", "chromecanary", "chromebeta", "chromedev", "chromium", "chromeremotedesktop"]
            ),
            AppCondition(bundleId: "com.microsoft.edgemac", include: [], exclude: ["vscode", "rdc", "appcenter", "office", "oneauth"]),
            AppCondition(bundleId: "com.microsoft.teams2", include: [], exclude: ["office"]),
            AppCondition(bundleId: "org.mozilla.firefox", include: ["firefox"], exclude: ["thunderbird", "firefoxnightly", "firefoxdeveloperedition", "firefoxbeta", "nightly"]),
            AppCondition(bundleId: "org.mozilla.thunderbird", include: [], exclude: ["firefox"]),
            AppCondition(bundleId: "org.mozilla.firefox.nightly", include: ["firefoxnightly"], exclude: ["thunderbird"]),
            AppCondition(bundleId: "org.mozilla.nightly", include: ["firefoxnightly"], exclude: ["thunderbird"]),
            AppCondition(bundleId: "com.logi.optionsplus", include: ["logioptionsplus", "logipluginservice"], exclude: ["login", "logic"]),
            AppCondition(
                bundleId: "com.microsoft.VSCode",
                include: ["vscode"],
                exclude: ["vscodeinsiders", "codeinsiders", "insiders"],
                includeForce: ["\(h)/Library/Application Support/Code/"]
            ),
            AppCondition(
                bundleId: "com.microsoft.VSCodeInsiders",
                include: ["vscodeinsiders", "codeinsiders"],
                exclude: [],
                includeForce: ["\(h)/Library/Application Support/Code - Insiders/"]
            ),
            AppCondition(bundleId: "com.facebook.archon.developerid", include: ["archon.loginhelper"], exclude: []),
            AppCondition(bundleId: "eu.exelban.stats", include: [], exclude: ["video"]),
            AppCondition(bundleId: "me.mhaeuser.BatteryToolkit", include: ["memhaeuser"], exclude: []),
            AppCondition(
                bundleId: "",
                bundleIdPrefixes: ["com.jetbrains."],
                include: [],
                exclude: [],
                includeForce: [
                    "\(h)/Library/Application Support/JetBrains/",
                    "\(h)/Library/Caches/JetBrains/",
                    "\(h)/Library/Logs/JetBrains/"
                ]
            ),
            AppCondition(
                bundleId: "company.thebrowser.Browser",
                include: [],
                exclude: [],
                includeForce: ["\(h)/Library/Application Support/Arc/", "\(h)/Library/Caches/Arc/"]
            ),
            AppCondition(bundleId: "com.now.gg.BlueStacks", include: ["bst_boost_interprocess"], exclude: []),
            AppCondition(bundleId: "com.electron.sdm", include: ["strongdm"], exclude: []),
            AppCondition(bundleId: "com.github.githubclient", include: ["comgithubelectron"], exclude: []),
            AppCondition(bundleId: "com.native-instruments.nativeaccess", include: ["comnativeinstruments", "nativeinstruments", "nativeaccess"], exclude: []),
        ]
    }

    public static func skipConditions() -> [SkipCondition] {
        let h = homePath
        return [
            SkipCondition(
                skipPrefix: ["mobiledocuments", "reminders", "dsstore", "comapplepasswordmanager"],
                allowPrefixes: [
                    "comappleconfigurator", "comappledt", "comappleiwork", "comapplesfsymbols",
                    "comappletestflight", "comapplesharedfilelist", "comapplelssharedfilelist"
                ],
                skipPaths: [
                    "\(h)/.Trash",
                    "\(h)/.config/mcl",
                    "/Library/SystemExtensions",
                    "/System/Volumes/Preboot/Cryptexes/App/System/Library/CoreServices/PasswordManagerBrowserExtensionHelper.app/Contents/MacOS/PasswordManagerBrowserExtensionHelper",
                    "\(h)/Library/Application Support/Chromium/NativeMessagingHosts/com.apple.passwordmanager.json",
                    "\(h)/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.apple.passwordmanager.json"
                ]
            )
        ]
    }

    public static let skipLibrarySubdirs: Set<String> = [
        "Apple", "Audio", "Bluetooth", "ColorSync", "Components", "CoreAnalytics",
        "CoreMediaIO", "DirectoryServices", "Filesystems", "GPUBundles", "Graphics",
        "KernelCollections", "OSAnalytics", "OpenDirectory", "Sandbox", "Security",
        "SystemExtensions", "SystemMigration", "SystemProfiler", "StagedDriverExtensions",
        "StagedExtensions", "StartupItems",
        "Accessibility", "Accounts", "AppleMediaServices", "Assistant", "Assistants",
        "Autosave Information", "Biome", "Calendars", "CallServices", "CloudStorage",
        "Contacts", "Cookies", "DataAccess", "DataDeliveryServices", "DoNotDisturb",
        "DuetExpertCenter", "Finance", "FinanceBackup", "FrontBoard", "GameKit",
        "GroupContainersAlias", "HomeKit", "IdentityServices", "IntelligencePlatform",
        "Intents", "KeyboardServices", "LanguageModeling", "LockdownMode", "Mail",
        "MediaAnalysis", "Messages", "Metadata", "Mobile Documents", "MobileDevice",
        "News", "Notes", "Passes", "Passwords", "PersonalizationPortrait", "Photos", "PrivateCloudCompute",
        "Reminders", "ResponseKit", "Safari", "SafariSafeBrowsing", "SafariSandboxBroker",
        "ScreenRecordings", "StatusKit", "Suggestions", "SyncedPreferences", "Translation",
        "UnifiedAssetFramework", "VoiceMemos", "Weather", "Health", "homeenergyd", "studentd",
        "Developer", "Perl", "Ruby", "Java", "Python", "Catacomb", "InstallerSandboxes",
        "Trial", "Updates", "Staging", "ContainerManager", "Daemon Containers",
        "ColorPickers", "Colors", "Compositions", "Contextual Menu Items", "Documentation",
        "DriverExtensions", "Favorites", "FontCollections", "Fonts", "Image Capture",
        "Input Methods", "Jupyter", "Keyboard", "Keyboard Layouts", "Keychains",
        "Managed Preferences", "PDF Services", "Printers", "QuickLook", "Receipts",
        "Screen Savers", "ScriptingAdditions", "Scripts", "Sharing", "Shortcuts",
        "Sounds", "Speech", "Spelling", "Spotlight", "User Pictures", "User Template",
        "Video", "WebServer", "Workflows",
        "com.apple.AppleMediaServices", "com.apple.WatchListKit", "com.apple.aiml.instrumentation",
        "com.apple.appleaccountd", "com.apple.bluetooth.services.cloud", "com.apple.bluetoothuser",
        "com.apple.familycircled", "com.apple.iTunesCloud", "com.apple.internal.ck"
    ]

    public static let skipReverse: [String] = [
        "apple", "temporary", "btserver", "proapps", "scripteditor", "ilife", "livefsd",
        "siritoday", "addressbook", "animoji", "appstore", "askpermission", "callhistory",
        "clouddocs", "diskimages", "dock", "facetime", "fileprovider", "instruments",
        "knowledge", "mobilesync", "syncservices", "homeenergyd", "icloud", "icdd",
        "networkserviceproxy", "familycircle", "geoservices", "installation", "passkit",
        "sharedimagecache", "mbuseragent", "swiftpm", "baseband", "coresimulator",
        "photoslegacyupgrade", "photosupgrade", "siritts", "ipod", "globalpreferences",
        "apmanalytics", "apmexperiment", "avatarcache", "byhost", "contextstoreagent",
        "mobilemeaccounts", "mobiledocuments", "intentbuilderc", "loginwindow",
        "momc", "replayd", "sharedfilelistd", "clang", "audiocomponent", "csexattrcryptoservice",
        "livetranscriptionagent", "sandboxhelper", "statuskitagent", "betaenrollmentd",
        "contentlinkingd", "diagnosticextensionsd", "gamed", "heard", "homed", "itunescloudd",
        "lldb", "mediaanalysisd", "metrickitd", "mobiletimerd", "proactived",
        "ptpcamerad", "studentd", "talagent", "watchlistd", "apptranslocation", "xcrun",
        "crashreporter", "pearcleaner", "maccliner",
        "amsdatamigratortool", "arfilecache", "chromium", "cloudkit", "webkit",
        "diagnostic", "gamekit", "homebrew", "sentinel", "hexnode", "sentry", "tvappservices",
        "reminders", "notarytool", "differentialprivacy", "storeassetd", "webpush",
        "storedownloadd", "fsck", "discrecording", "photossearch",
        "pylint", "jamf", "scopedbookmarkagent", "anonymous", "identifier", "isolated",
        "nobackup", "privacypreservingmeasurement", "symbols", "stickersd", "privatecloudcomputed",
        "tipsd", "controlcenter", "contactsd", "staticcheck", "segment", "sparkle",
        "summaryevents", "launchdarkly", "identityservicesd", "embeddedbinaryvalidationutility",
        "comalienator88", "comconniedbdh", "aaprofilepicture", "minilauncher",
        "locationaccessstored"
    ]

    /// Short or generic tokens matched ONLY against exact normalized stems (never substring `.contains()`),
    /// so shared roots like `Google`/`Microsoft`/`Caches` stay protected without hiding real orphans like
    /// `Docker Desktop`, `Telegram Desktop`, `Syncthing`, `Resilio Sync`, or uninstalled Firefox/Teams plists.
    public static let skipReverseExact: Set<String> = [
        "dsstore", "caches", "cache", "trash", "mcl", "cef", "jna", "pbs", "mds",
        "desktop", "mobile", "sync", "index", "crash", "databases", "assistant",
        "automator", "spotlight", "python", "google", "microsoft", "mozilla", "logi"
    ]
}
