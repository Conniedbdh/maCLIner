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

# 2. Resolve download URL and required SHA-256 checksum asset from latest GitHub Release
echo "Fetching latest release from github.com/$REPO..."
RELEASE_JSON="$(curl -fsSL -H "Accept: application/vnd.github+json" "https://api.github.com/repos/$REPO/releases/latest")"
DOWNLOAD_URL="$(printf '%s' "$RELEASE_JSON" | grep -oE '"browser_download_url":[[:space:]]*"[^"]*(mcl-arm64|mcl-macos-arm64|/mcl)"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/' || true)"

if [ -z "$DOWNLOAD_URL" ]; then
    echo "Error: Could not find an arm64 binary asset in the latest release." >&2
    exit 1
fi

case "$DOWNLOAD_URL" in
    https://github.com/*|https://*.githubusercontent.com/*) ;;
    *)
        echo "Error: Refusing untrusted binary download URL: $DOWNLOAD_URL" >&2
        exit 1
        ;;
esac

ASSET_NAME="$(basename "$DOWNLOAD_URL")"
ESCAPED_ASSET_NAME="$(printf '%s' "$ASSET_NAME" | sed -E 's/[][\.^$*+?(){}|\\/]/\\&/g')"

# Fail-closed: require a SHA-256 checksum asset in the release before installing
SHA_URL="$(printf '%s' "$RELEASE_JSON" | grep -oE "\"browser_download_url\":[[:space:]]*\"[^\"]*/${ESCAPED_ASSET_NAME}\\.sha256\"" | head -n1 | sed -E 's/.*"([^"]+)"$/\1/' || true)"
if [ -z "$SHA_URL" ]; then
    SHA_URL="$(printf '%s' "$RELEASE_JSON" | grep -oE '"browser_download_url":[[:space:]]*"[^"]*(\.sha256|checksums\.txt|sha256sums\.txt)"' | head -n1 | sed -E 's/.*"([^"]+)"$/\1/' || true)"
fi

if [ -z "$SHA_URL" ]; then
    echo "Error: Latest release is missing a required SHA-256 checksum asset. Aborting install." >&2
    exit 1
fi

case "$SHA_URL" in
    https://github.com/*|https://*.githubusercontent.com/*) ;;
    *)
        echo "Error: Refusing untrusted SHA-256 checksum URL: $SHA_URL" >&2
        exit 1
        ;;
esac

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
TMP_BIN="$TMP_DIR/$BIN_NAME"
TMP_SHA="$TMP_DIR/checksum.sha256"

echo "Downloading $DOWNLOAD_URL..."
if ! curl -fsSL "$DOWNLOAD_URL" -o "$TMP_BIN"; then
    echo "Error: Failed to download binary asset. Aborting install." >&2
    exit 1
fi

echo "Downloading SHA-256 checksum $SHA_URL..."
if ! curl -fsSL "$SHA_URL" -o "$TMP_SHA"; then
    echo "Error: Failed to download SHA-256 checksum file. Aborting install." >&2
    exit 1
fi

if [ ! -s "$TMP_SHA" ]; then
    echo "Error: Downloaded SHA-256 checksum file is empty. Aborting install." >&2
    exit 1
fi

EXPECTED_SHA="$(awk -v asset="$ASSET_NAME" '
    {
        gsub(/\r$/, "")
        if (NF == 0) next
        nonempty++
        if (NF == 1 && $1 ~ /^[0-9a-fA-F]{64}$/) {
            single = tolower($1)
        } else if (NF >= 2 && $1 ~ /^[0-9a-fA-F]{64}$/) {
            fname = $NF
            sub(/^\*/, "", fname)
            if (fname == asset || (length(fname) > length(asset) && substr(fname, length(fname) - length(asset)) == "/" asset)) {
                matched = tolower($1)
                exit
            }
        }
    }
    END {
        if (matched != "") {
            print matched
        } else if (nonempty == 1 && single != "") {
            print single
        }
    }
' "$TMP_SHA")"

case "$EXPECTED_SHA" in
    ""|*[!0-9a-f]*)
        echo "Error: Could not parse a valid 64-hex SHA-256 checksum for $ASSET_NAME. Aborting install." >&2
        exit 1
        ;;
esac
if [ "${#EXPECTED_SHA}" -ne 64 ]; then
    echo "Error: Malformed SHA-256 checksum (expected 64 hex characters). Aborting install." >&2
    exit 1
fi

if ! SHASUM_OUT="$(/usr/bin/shasum -a 256 "$TMP_BIN")"; then
    echo "Error: Failed to compute SHA-256 checksum of downloaded binary. Aborting install." >&2
    exit 1
fi
ACTUAL_SHA="$(printf '%s\n' "$SHASUM_OUT" | awk '{print tolower($1)}')"

case "$ACTUAL_SHA" in
    ""|*[!0-9a-f]*)
        echo "Error: Invalid SHA-256 output from shasum. Aborting install." >&2
        exit 1
        ;;
esac
if [ "${#ACTUAL_SHA}" -ne 64 ] || [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
    echo "Error: SHA-256 checksum mismatch! Expected $EXPECTED_SHA, got $ACTUAL_SHA. Aborting install." >&2
    exit 1
fi
echo "SHA-256 verified."

chmod 755 "$TMP_BIN"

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
