# maCLIner (`mcl`)

Clean, reactive, zero-dependency TUI uninstaller and package manager written in pure Swift 6.3+ for **macOS 27+ (Apple Silicon `arm64` only)**, distilled from the hardened Pearcleaner fork.

## Features (7 Interactive Tabs)

Switch tabs instantly with `1`–`7` or `Tab` / `Shift+Tab` (full EN & RU keyboard layout support):

1. **Apps** — Uninstall applications and all leftovers (`Strict` / `Enhanced` / `Deep` sensitivity, multi-app vendor protection, short-name word-boundary matching, optional Homebrew Cask sync). Press `Enter` / `→` to inspect every related file by category.
2. **Homebrew** — Manage installed formulae & casks, search & install from the catalog, upgrade, pin/unpin, manage taps, and run maintenance (`update`, `cleanup`, `autoremove`, `doctor`, analytics) — without background auto-update daemons. Switch `Installed` → `Taps` → `Maintenance` with `m`.
3. **Orphaned** — Find leftover files from previously uninstalled apps while protecting native macOS subsystems, active Homebrew packages, and CLI tools in `PATH`.
4. **Dev** — Clean caches for 26 developer toolchains & IDEs (with `Strict` user-data protection and `Clear Contents` without deleting root folders), clean orphaned VS Code / Cursor workspaces, and manage Python `pip` packages. Switch modes with `m`.
5. **Plugins** — Inspect and remove macOS plugins across 18 categories (Audio AU/VST/VST3/CLAP, QuickLook, PreferencePanes, Fonts, Screen Savers, etc.).
6. **PKGs** — Inspect third-party macOS `.pkg` receipts & BOM files (via dynamic `PackageKit.framework` with `pkgutil`/`lsbom` fallback), forget receipts (`f`), or perform full uninstalls (`d`).
7. **Services** — Manage LaunchAgents, LaunchDaemons, and XPC services (`load`/`unload`/`remove`) with SIP and embedded `.app` bundle plist protection.

## Keybindings

### Global (always available)
| Key | Action |
|---|---|
| `1`–`7` / `Tab` | Switch tabs |
| `↑` / `↓` (`j` / `k`) | Move cursor |
| `Space` | Toggle checkbox selection |
| `a` | Select / deselect all safe items |
| `/` | Live fuzzy filter |
| `r` | Refresh current tab |
| `s` | Open Settings (`~/.config/mcl/config.json`) |
| `q` / `Ctrl+C` | Quit |

### Contextual (shown per tab)
| Key | Action |
|---|---|
| `Enter` / `→` | Drill into app files / PKG BOM / package details / run action |
| `Esc` / `←` | Go back / clear active filter |
| `d` / `Backspace` | Move selected item(s) to Trash (two-step `[y/n]` confirm) |
| `m` | Cycle submode (Homebrew: Installed / Taps / Maintenance; Dev: Caches / Workspaces / Pip) |
| `i` | Homebrew: search & install package (or add tap) |
| `u` / `U` / `p` | Homebrew: upgrade package / upgrade all / pin formula |
| `c` | Dev: clear folder contents without deleting the folder |
| `f` | PKGs: forget receipt only; Services: cycle filter |
| `l` | Services: load / unload service |

## Safety & Permissions

- **Trash by default** with two-step bottom-bar confirmation (`[y/n]`).
- **Self-Protection (`[🔒 self]`)**: `mcl` resolves its own executable path, symlinks, config directory (`~/.config/mcl`), and Homebrew formula/tap (if installed via brew) and refuses to delete itself.
- **Full Disk Access check** on startup (shows `! No FDA` in the top-right only if missing).
- **On-demand native `sudo`**: prompts in the terminal only when touching protected system directories (`/Library`, `/var/db/receipts`, system LaunchDaemons).

## Install

### One-line install (GitHub Releases, no Gatekeeper quarantine)

```sh
curl -fsSL https://raw.githubusercontent.com/Conniedbdh/maCLIner/main/scripts/install.sh | sh
```

The installer downloads the latest `arm64` binary from GitHub Releases, verifies its SHA-256 checksum (if provided), and installs it to `/usr/local/bin/mcl` (or `~/.local/bin/mcl` if `/usr/local/bin` is not writable).

### Build from source (macOS 27, Apple Silicon)

```sh
swift build -c release --arch arm64
sudo cp "$(swift build -c release --arch arm64 --show-bin-path)/mcl" /usr/local/bin/mcl
```

## CLI Usage

```sh
mcl            # Launch interactive TUI (or `mcl run`)
mcl -v         # Show version
mcl --update   # Update binary from GitHub Releases
```

## Configuration

Stored at `~/.config/mcl/config.json` (also editable inside the TUI via `s`):

```json
{
  "brewCleanupOnAppUninstall": false,
  "confirmBeforeDelete": true,
  "customAppFolders": [
    "/Applications",
    "~/Applications"
  ],
  "searchSensitivity": "strict",
  "searchTextContent": false
}
```

## Publishing a New Release

1. Bump `version` in `Sources/mcl/AppInfoVersion.swift` (e.g. `"1.1"`).
2. Build the release `arm64` binary and generate its SHA-256 checksum:

```sh
swift build -c release --arch arm64
cp "$(swift build -c release --arch arm64 --show-bin-path)/mcl" mcl-arm64
shasum -a 256 mcl-arm64 > mcl-arm64.sha256
```

3. Create a GitHub Release on `Conniedbdh/maCLIner` with tag `1.1` (or `v1.1` — both work identically) and upload both `mcl-arm64` and `mcl-arm64.sha256` as release assets.
4. Existing users can now update via `mcl --update`, and new users via the one-line `install.sh` command.

## License

Apache License 2.0 with Commons Clause (see [LICENSE.md](LICENSE.md)).
