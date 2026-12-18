import Foundation
import MclCore
import MclTUI

@main
struct MclCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())

        if let first = args.first {
            switch first {
            case "run":
                break
            case "-v", "--version":
                print("\(MclMeta.appName) (\(MclMeta.binaryName)) v\(MclMeta.version) — \(MclMeta.targetPlatform)")
                exit(0)
            case "--update":
                let code = await SelfUpdater.runUpdate()
                exit(code)
            case "-h", "--help":
                print("""
                \(MclMeta.appName) (\(MclMeta.binaryName)) v\(MclMeta.version) — Reactive TUI uninstaller & package manager for macOS 27 (arm64)

                Usage:
                  mcl            Launch interactive TUI
                  mcl -v         Show version
                  mcl --update   Update binary from GitHub Releases (\(MclMeta.githubRepo))
                """)
                exit(0)
            default:
                fputs("Unknown argument '\(first)'. Run 'mcl' to open the TUI, or 'mcl -h' for help.\n", stderr)
                exit(2)
            }
        }

        guard Terminal.shared.isTTY else {
            fputs("maCLIner requires an interactive terminal (TTY).\n", stderr)
            exit(1)
        }

        ConfigStore.shared.ensureConfigFileExists()
        SudoRunner.shared.ttyDelegate = Terminal.shared

        let controller = AppController()
        await controller.run()
    }
}
