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

# 2. Resolve latest release tag via github.com redirect (avoids api.github.com 60 req/hr IP rate limits)
echo "Fetching latest release from github.com/$REPO..."
LATEST_URL="https://github.com/$REPO/releases/latest"
FINAL_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$LATEST_URL" || true)"

case "$FINAL_URL" in
    "https://github.com/$REPO/releases/tag/"*)
        TAG="${FINAL_URL##*/releases/tag/}"
        TAG="${TAG%%\?*}"
        TAG="${TAG%%#*}"
        ;;
    *)
        echo "Error: Could not resolve latest release tag from $LATEST_URL." >&2
        exit 1
        ;;
esac

if [ -z "$TAG" ]; then
    echo "Error: Resolved empty release tag from $FINAL_URL." >&2
    exit 1
fi

ASSET_NAME="$BIN_NAME"
DOWNLOAD_URL="https://github.com/$REPO/releases/download/$TAG/$ASSET_NAME"
SHA_URL="https://github.com/$REPO/releases/download/$TAG/$ASSET_NAME.sha256"

case "$DOWNLOAD_URL" in
    https://github.com/*) ;;
    *)
        echo "Error: Refusing untrusted binary download URL: $DOWNLOAD_URL" >&2
        exit 1
        ;;
esac

case "$SHA_URL" in
    https://github.com/*) ;;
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
