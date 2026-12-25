# macCLIner (`mcl`)

Clean, reactive, zero-dependency TUI uninstaller and package manager for **macOS 27**.

```sh
curl -fsSL https://raw.githubusercontent.com/Conniedbdh/macCLIner/main/scripts/install.sh | sh
```

Then run **`mcl`** in your terminal (`mcl version`, `mcl update`, `mcl uninstall`, `mcl help`).
*Installs a single native `arm64` binary to `/usr/local/bin/mcl` (or `~/.local/bin/mcl`) with SHA-256 verification and no Gatekeeper quarantine.*

---

## Features (7 Interactive Tabs)

Switch tabs with `Tab` / `Shift+Tab` and filter any list with `/` (full EN & RU keyboard layout support):

1. **Apps** — Uninstall applications or selectively clean caches and leftovers (`Strict` / `Enhanced` sensitivity, running-app detection, multi-app vendor protection, optional Homebrew Cask sync). Press `Enter` / `→` to inspect related files by category.
2. **Dev** — Clean caches for 26 developer toolchains & IDEs (with `Strict` user-data protection), remove orphaned IDE workspaces (VS Code, Cursor, Windsurf, Antigravity, etc.), and manage Python `pip` packages. Switch modes with `m` / `Shift+M`.
3. **Homebrew** — Manage installed formulae & casks, search & install from the catalog, upgrade, pin/unpin, manage taps, and run maintenance (`update`, `cleanup`, `autoremove`, `doctor`, analytics) — without background auto-update daemons. Switch modes with `m` / `Shift+M`.
4. **Orphaned** — Find leftover files (including Containers & Group Containers) from uninstalled apps while protecting native macOS subsystems, Steam games, Homebrew packages, and CLI tools.
5. **PKGs** — Inspect third-party `.pkg` receipts & installed files and perform full uninstalls (`d`) while preserving files shared with other packages (or forget receipts when no files are selected).
6. **Plugins** — Inspect and remove macOS plugins across 18 categories (Audio AU/VST/VST3/CLAP, QuickLook, PreferencePanes, Fonts, Screen Savers, etc.).
7. **Services** — Manage LaunchAgents, LaunchDaemons, Login Items, and XPC services (`load`/`unload`/`remove`) with SIP and embedded `.app` bundle protection.

## Keybindings

Use `↑`/`↓` to navigate, `Space` to select, `d` to move to Trash, `/` to filter, `s` for **Settings**, `h` for **Controls**, and `q` to quit.

## Safety & Permissions

- **Trash by default** with mandatory two-step `[y/n]` confirmation on every deletion.
- **Self-Protection (`[🔒 self]`)**: protects `mcl`, its symlinks, `~/.config/mcl`, and its Homebrew formula/tap from accidental removal.
- **Full Disk Access check** on startup and refresh (`r`) — shows `! No FDA` only if missing.
- **On-demand native `sudo`**: prompts in the terminal only when touching protected system paths (`/Library`, `/var/db/receipts`, system LaunchDaemons).

## License

Apache License 2.0 with Commons Clause (see [LICENSE.md](LICENSE.md)).
