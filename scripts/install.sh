#!/bin/sh
set -eu

REPO="Conniedbdh/macCLIner"
BIN_NAME="mcl"

# 1. Verify Apple Silicon macOS 27+
OS="$(uname -s)"
ARCH="$(uname -m)"
if [ "$OS" != "Darwin" ] || [ "$ARCH" != "arm64" ]; then
    echo "Error: macCLIner requires macOS on Apple Silicon (arm64). Detected: $OS/$ARCH" >&2
    exit 1
fi

MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [ "$MACOS_MAJOR" -lt 27 ]; then
    echo "Error: macCLIner requires macOS 27.0 or newer. Detected: $(sw_vers -productVersion)" >&2
    exit 1
fi

# 2. Resolve download URL from latest GitHub Release
echo "Fetching latest release from github.com/$REPO..."
RELEASE_JSON="$(curl -fsSL -H "Accept: application/vnd.github+json" "https://api.github.com/repos/$REPO/releases/latest")"
DOWNLOAD_URL="$(printf '%s' "$RELEASE_JSON" | grep -oE '"browser_download_url":[[:space:]]*"[^"]*(mcl-arm64|mcl-macos-arm64|/mcl)"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/')"

if [ -z "$DOWNLOAD_URL" ]; then
    echo "Error: Could not find an arm64 binary asset in the latest release." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
TMP_BIN="$TMP_DIR/$BIN_NAME"

echo "Downloading $DOWNLOAD_URL..."
curl -fsSL "$DOWNLOAD_URL" -o "$TMP_BIN"
chmod 755 "$TMP_BIN"

# Optional SHA-256 verification if checksum asset exists
SHA_URL="$(printf '%s' "$RELEASE_JSON" | grep -oE '"browser_download_url":[[:space:]]*"[^"]*(\.sha256|checksums\.txt)"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/' || true)"
if [ -n "$SHA_URL" ]; then
    EXPECTED_SHA="$(curl -fsSL "$SHA_URL" | grep -E '[0-9a-fA-F]{64}' | head -n1 | awk '{print $1}')"
    if [ -n "$EXPECTED_SHA" ]; then
        ACTUAL_SHA="$(shasum -a 256 "$TMP_BIN" | awk '{print $1}')"
        if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
            echo "Error: SHA-256 checksum mismatch!" >&2
            exit 1
        fi
        echo "SHA-256 verified."
    fi
fi

# 3. Install into /usr/local/bin if writable, otherwise ~/.local/bin (no sudo required)
if [ -d "/usr/local/bin" ] && [ -w "/usr/local/bin" ]; then
    TARGET_DIR="/usr/local/bin"
elif [ -w "/usr/local" ]; then
    mkdir -p "/usr/local/bin"
    TARGET_DIR="/usr/local/bin"
else
    TARGET_DIR="$HOME/.local/bin"
    mkdir -p "$TARGET_DIR"
fi

TARGET_PATH="$TARGET_DIR/$BIN_NAME"
mv -f "$TMP_BIN" "$TARGET_PATH"
chmod 755 "$TARGET_PATH"

echo ""
echo "Installed macCLIner to $TARGET_PATH"
"$TARGET_PATH" version

case ":$PATH:" in
    *":$TARGET_DIR:"*) ;;
    *)
        echo ""
        echo "Note: $TARGET_DIR is not in your PATH. Add this to ~/.zshrc:"
        echo "  export PATH=\"$TARGET_DIR:\$PATH\""
        ;;
esac
