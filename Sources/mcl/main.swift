import Foundation
import MclCore
import MclTUI

@main
struct MclCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let commandsList = """
          mcl             Launch interactive TUI
          mcl version     Show version
          mcl update      Update binary from GitHub Releases (\(MclMeta.githubRepo))
          mcl uninstall   Uninstall macCLIner and its configuration
          mcl help        Show this help message
        """

        if !args.isEmpty {
            if args.count == 1 {
                switch args[0] {
                case "version":
                    print("\(MclMeta.appName) (\(MclMeta.binaryName)) v\(MclMeta.version) — \(MclMeta.targetPlatform)")
                    exit(0)
                case "update":
                    let code = await SelfUpdater.runUpdate()
                    exit(code)
                case "uninstall":
                    let code = await SelfUpdater.runUninstall()
                    exit(code)
                case "help":
                    print("""
                    \(MclMeta.appName) (\(MclMeta.binaryName)) v\(MclMeta.version) — Reactive TUI uninstaller & package manager for macOS 27 (arm64)

                    Usage:
                    \(commandsList)
                    """)
                    exit(0)
                default:
                    break
                }
            }
            fputs("""
            Unknown command '\(args.joined(separator: " "))'. Here is the list of available commands:

            \(commandsList)

            """, stderr)
            exit(2)
        }

        guard Terminal.shared.isTTY else {
            fputs("macCLIner requires an interactive terminal (TTY).\n", stderr)
            exit(1)
        }

        ConfigStore.shared.ensureConfigFileExists()
        SudoRunner.shared.ttyDelegate = Terminal.shared

        let controller = AppController()
        await controller.run()
    }
}
