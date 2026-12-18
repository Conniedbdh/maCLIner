import Foundation

public struct AppCondition: Sendable {
    public let bundleId: String
    public let include: [String]
    public let exclude: [String]
    public let includeForce: [URL]
    public let excludeForce: [URL]

    public init(
        bundleId: String,
        include: [String],
        exclude: [String],
        includeForce: [String] = [],
        excludeForce: [String] = []
    ) {
        self.bundleId = bundleId.pearFormat()
        self.include = include.map { $0.pearFormat() }
        self.exclude = exclude.map { $0.pearFormat() }
        self.includeForce = includeForce.compactMap { path in
            let expanded = expandTilde(path)
            return FileManager.default.fileExists(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }
        self.excludeForce = excludeForce.compactMap { path in
            let expanded = expandTilde(path)
            return FileManager.default.fileExists(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }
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
                include: ["com.apple.dt", "xcode", "simulator"],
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
            AppCondition(bundleId: "us.zoom.xos", include: ["zoom"], exclude: []),
            AppCondition(bundleId: "com.brave.browser", include: ["brave"], exclude: []),
            AppCondition(bundleId: "com.okta.mobile", include: ["okta"], exclude: []),
            AppCondition(bundleId: "com.google.chrome", include: ["google", "chrome"], exclude: ["iterm", "chromefeaturestate", "monochrome"]),
            AppCondition(bundleId: "com.microsoft.edgemac", include: [], exclude: ["vscode", "rdc", "appcenter", "office", "oneauth"]),
            AppCondition(bundleId: "com.microsoft.teams2", include: [], exclude: ["office"]),
            AppCondition(bundleId: "org.mozilla.firefox", include: ["firefox"], exclude: ["thunderbird"]),
            AppCondition(bundleId: "org.mozilla.thunderbird", include: [], exclude: ["firefox"]),
            AppCondition(bundleId: "org.mozilla.firefox.nightly", include: ["mozilla", "firefox"], exclude: ["thunderbird"]),
            AppCondition(bundleId: "com.logi.optionsplus", include: ["logi", "logipluginservice"], exclude: ["login", "logic"]),
            AppCondition(
                bundleId: "com.microsoft.VSCode",
                include: ["vscode"],
                exclude: ["vscodeinsiders", "insiders"],
                includeForce: ["\(h)/Library/Application Support/Code/"]
            ),
            AppCondition(
                bundleId: "com.microsoft.VSCodeInsiders",
                include: ["vscodeinsiders", "insiders"],
                exclude: [],
                includeForce: ["\(h)/Library/Application Support/Code - Insiders/"]
            ),
            AppCondition(bundleId: "com.facebook.archon.developerid", include: ["archon.loginhelper"], exclude: []),
            AppCondition(bundleId: "eu.exelban.stats", include: [], exclude: ["video"]),
            AppCondition(bundleId: "me.mhaeuser.BatteryToolkit", include: ["memhaeuser"], exclude: []),
            AppCondition(
                bundleId: "jetbrains",
                include: ["jcef"],
                exclude: [],
                includeForce: [
                    "\(h)/Library/Application Support/JetBrains/",
                    "\(h)/Library/Caches/JetBrains/",
                    "\(h)/Library/Logs/JetBrains/"
                ]
            ),
            AppCondition(
                bundleId: "company.thebrowser.Browser",
                include: ["firestore"],
                exclude: [],
                includeForce: ["\(h)/Library/Application Support/Arc/", "\(h)/Library/Caches/Arc/"]
            ),
            AppCondition(bundleId: "com.1password.1password", include: ["waveboxapp", "sidekick"], exclude: []),
            AppCondition(bundleId: "com.now.gg.BlueStacks", include: ["bst_boost_interprocess"], exclude: []),
            AppCondition(bundleId: "com.electron.sdm", include: ["strongdm"], exclude: []),
            AppCondition(bundleId: "com.github.githubclient", include: ["comgithubelectron"], exclude: []),
            AppCondition(bundleId: "com.native-instruments.nativeaccess", include: ["comnative", "nativeinstruments"], exclude: []),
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

    public static let skipDeepSearch: Set<String> = [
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
        "News", "Passes", "PersonalizationPortrait", "Photos", "PrivateCloudCompute",
        "Reminders", "ResponseKit", "Safari", "SafariSafeBrowsing", "SafariSandboxBroker",
        "ScreenRecordings", "StatusKit", "Suggestions", "SyncedPreferences", "Translation",
        "UnifiedAssetFramework", "Weather", "homeenergyd", "studentd",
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
        "sharedimagecache", "desktop", "mbuseragent", "swiftpm", "baseband", "coresimulator",
        "photoslegacyupgrade", "photosupgrade", "siritts", "ipod", "globalpreferences",
        "apmanalytics", "apmexperiment", "avatarcache", "byhost", "contextstoreagent",
        "mobilemeaccounts", "mobiledocuments", "mobile", "intentbuilderc", "loginwindow",
        "momc", "replayd", "sharedfilelistd", "clang", "audiocomponent", "csexattrcryptoservice",
        "livetranscriptionagent", "sandboxhelper", "statuskitagent", "betaenrollmentd",
        "contentlinkingd", "diagnosticextensionsd", "gamed", "heard", "homed", "itunescloudd",
        "lldb", "mds", "mediaanalysisd", "metrickitd", "mobiletimerd", "proactived",
        "ptpcamerad", "studentd", "talagent", "watchlistd", "apptranslocation", "xcrun",
        "ds_store", "caches", "crashreporter", "trash", "pearcleaner", "macliner", "mcl",
        "amsdatamigratortool", "arfilecache", "assistant", "chromium", "cloudkit", "webkit",
        "databases", "diagnostic", "cache", "gamekit", "homebrew", "logi", "microsoft",
        "mozilla", "sync", "google", "sentinel", "hexnode", "sentry", "tvappservices",
        "reminders", "pbs", "notarytool", "differentialprivacy", "storeassetd", "webpush",
        "storedownloadd", "fsck", "crash", "python", "discrecording", "photossearch",
        "pylint", "jamf", "scopedbookmarkagent", "anonymous", "identifier", "isolated",
        "nobackup", "privacypreservingmeasurement", "symbols", "stickersd", "privatecloudcomputed",
        "tipsd", "controlcenter", "contactsd", "staticcheck", "index", "segment", "sparkle",
        "summaryevents", "launchdarkly", "identityservicesd", "embeddedbinaryvalidationutility",
        "comalienator88", "comconniedbdh", "aaprofilepicture", "minilauncher", "jna",
        "automator", "locationaccessstored", "spotlight", "cef"
    ]
}
