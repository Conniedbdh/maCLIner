# macCLIner (`mcl`)

Clean, reactive, zero-dependency TUI uninstaller and package manager for **macOS 27**.

```sh
curl -fsSL https://raw.githubusercontent.com/Conniedbdh/macCLIner/main/scripts/install.sh | sh
```

Then run **`mcl`** in your terminal (`mcl version`, `mcl update`, `mcl uninstall`, `mcl help`).
*Installs a single native `arm64` binary to `/usr/local/bin/mcl` (or `~/.local/bin/mcl`) with SHA-256 verification and no Gatekeeper quarantine.*

---

## Features (7 Interactive Tabs)

Switch tabs instantly with `Tab` / `Shift+Tab` (full EN & RU keyboard layout support):

1. **Apps** — Uninstall applications and all leftovers (`Strict` / `Enhanced` / `Deep` sensitivity, multi-app vendor protection, short-name word-boundary matching, optional Homebrew Cask sync). Press `Enter` / `→` to inspect every related file by category.
2. **Dev** — Clean caches for 26 developer toolchains & IDEs (with `Strict` user-data protection and `Clear Contents`), clean orphaned VS Code / Cursor workspaces, and manage Python `pip` packages. Switch modes with `m` / `Shift+M`.
3. **Homebrew** — Manage installed formulae & casks, search & install from the catalog, upgrade, pin/unpin, manage taps, and run maintenance (`update`, `cleanup`, `autoremove`, `doctor`, analytics) — without background auto-update daemons. Switch modes with `m` / `Shift+M`.
4. **Orphaned** — Find leftover files from previously uninstalled apps while protecting native macOS subsystems, active Homebrew packages, and CLI tools in `PATH`.
5. **PKGs** — Inspect third-party macOS `.pkg` receipts & BOM files (via dynamic `PackageKit.framework` with `pkgutil`/`lsbom` fallback), forget receipts (`f`), or perform full uninstalls (`d`).
6. **Plugins** — Inspect and remove macOS plugins across 18 categories (Audio AU/VST/VST3/CLAP, QuickLook, PreferencePanes, Fonts, Screen Savers, etc.).
7. **Services** — Manage LaunchAgents, LaunchDaemons, and XPC services (`load`/`unload`/`remove`) with SIP and embedded `.app` bundle plist protection.

## Keybindings

Press `h` at any time to open the **Controls** menu.

## Safety & Permissions

- **Trash by default** with mandatory two-step `[y/n]` confirmation on every deletion.
- **Self-Protection (`[🔒 self]`)**: `mcl` resolves its own executable path, symlinks, config directory (`~/.config/mcl`), and Homebrew formula/tap (if installed via brew) and refuses to delete itself.
- **Full Disk Access check** on startup (shows `! No FDA` in the top-right only if missing).
- **On-demand native `sudo`**: prompts in the terminal only when touching protected system directories (`/Library`, `/var/db/receipts`, system LaunchDaemons).

## License

Apache License 2.0 with Commons Clause (see [LICENSE.md](LICENSE.md)).
