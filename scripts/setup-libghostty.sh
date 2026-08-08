#!/usr/bin/env bash
set -euo pipefail

GHOSTTY_REPO="https://github.com/ghostty-org/ghostty.git"
GHOSTTY_REF="${GHOSTTY_REF:-main}"
OPTIMIZE="${OPTIMIZE:-ReleaseFast}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
GHOSTTY_SRC="${PROJECT_ROOT}/.build/ghostty"
OUTPUT_DIR="${PROJECT_ROOT}/vendor"
XCFRAMEWORK="${OUTPUT_DIR}/GhosttyKit.xcframework"

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Ghostty のソースから GhosttyKit.xcframework をビルドして vendor/ に配置します。

Options:
  --ref REF        Ghostty の git ref (default: main)
  --optimize OPT   最適化レベル: Debug, ReleaseSafe, ReleaseFast (default: ReleaseFast)
  --clean          ビルドキャッシュを削除して再ビルド
  -h, --help       このヘルプを表示

Environment:
  GHOSTTY_REF      --ref と同等
  OPTIMIZE         --optimize と同等
EOF
    exit 0
}

CLEAN=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --ref) GHOSTTY_REF="$2"; shift 2 ;;
        --optimize) OPTIMIZE="$2"; shift 2 ;;
        --clean) CLEAN=true; shift ;;
        -h|--help) usage ;;
        *) echo "Unknown option: $1"; usage ;;
    esac
done

check_prerequisites() {
    local missing=()
    command -v zig &>/dev/null || missing+=("zig")
    command -v git &>/dev/null || missing+=("git")

    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "Error: missing required tools: ${missing[*]}"
        exit 1
    fi

    echo "zig version: $(zig version)"
}

# ghostty が要求する Zig のバージョンを満たしているか確認する。
# PATH 上の zig が古いまま気づかずビルドして失敗するのを防ぐ。
check_zig_version() {
    local zon="${GHOSTTY_SRC}/build.zig.zon"
    [[ -f "$zon" ]] || return 0

    local required current
    required=$(sed -n 's/.*\.minimum_zig_version = "\([^"]*\)".*/\1/p' "$zon" | head -1)
    [[ -n "$required" ]] || return 0

    current=$(zig version)
    if [[ "$(printf '%s\n%s\n' "$required" "$current" | sort -V | head -1)" != "$required" ]]; then
        echo "Error: ghostty requires zig ${required} or newer, but found ${current}"
        echo "  zig path: $(command -v zig)"
        echo "  hint: run via 'mise exec --' or update PATH"
        exit 1
    fi
}

# Xcode 27 以降、Metal Toolchain は別ダウンロードのコンポーネントになった。
# 未取得の Xcode がアクティブだとシェーダーのコンパイルで失敗するため、
# metal が使える Xcode を探して DEVELOPER_DIR に設定する。
setup_metal_toolchain() {
    if /usr/bin/xcrun -sdk macosx metal --version &>/dev/null; then
        return
    fi

    # バージョン降順で走査し、metal が使える最も新しい Xcode を選ぶ。
    local candidate
    while IFS= read -r candidate; do
        [[ -d "$candidate" ]] || continue
        if DEVELOPER_DIR="${candidate}/Contents/Developer" \
            /usr/bin/xcrun -sdk macosx metal --version &>/dev/null; then
            export DEVELOPER_DIR="${candidate}/Contents/Developer"
            echo "Metal Toolchain: using $(basename "$candidate")"
            return
        fi
    done < <(find /Applications -maxdepth 1 -name 'Xcode*.app' | sort -Vr)

    echo "Warning: no Xcode with the Metal Toolchain was found."
    echo "  Install it with: xcodebuild -downloadComponent MetalToolchain"
}

# macOS 26+ では Zig の内蔵リンカーが SDK の tbd ファイルを正しく解析できない。
# xcrun ラッパーで macOS 15 SDK を返すことで回避する。
# Zig 0.15.x 向けの回避策だが 0.16.0 でも有効のままビルドが通っている
# （0.16.0 で不要になったかは未検証）。
setup_sdk_workaround() {
    local macos_major
    macos_major=$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)

    if [[ "${macos_major:-0}" -lt 26 ]]; then
        return
    fi

    local sdk15=""
    for candidate in \
        /Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk \
        /Library/Developer/CommandLineTools/SDKs/MacOSX15.sdk; do
        if [[ -d "$candidate" ]]; then
            sdk15="$candidate"
            break
        fi
    done

    if [[ -z "$sdk15" ]]; then
        echo "Warning: macOS 26+ detected but no macOS 15 SDK found."
        echo "  Zig may fail to link. Install Xcode Command Line Tools with macOS 15 SDK."
        return
    fi

    local wrapper_dir="${GHOSTTY_SRC}/.xcrun-wrapper"
    mkdir -p "$wrapper_dir"
    cat > "${wrapper_dir}/xcrun" << WRAPPER
#!/bin/bash
if [[ "\$*" == *"--show-sdk-path"* ]]; then
    echo "${sdk15}"
else
    /usr/bin/xcrun "\$@"
fi
WRAPPER
    chmod +x "${wrapper_dir}/xcrun"

    export PATH="${wrapper_dir}:${PATH}"
    echo "macOS 26+ workaround: using ${sdk15}"
}

# ブランチ名を ref に指定した場合、checkout だけでは既にそのブランチに
# いるときに古いコミットのままになる。リモートの最新へ fast-forward する。
# タグ・コミットハッシュ指定時は該当ブランチが無いので何もしない。
fast_forward_branch() {
    git -C "$GHOSTTY_SRC" show-ref --verify --quiet "refs/heads/${GHOSTTY_REF}" || return 0
    git -C "$GHOSTTY_SRC" show-ref --verify --quiet "refs/remotes/origin/${GHOSTTY_REF}" || return 0
    git -C "$GHOSTTY_SRC" merge --ff-only "origin/${GHOSTTY_REF}"
}

fetch_source() {
    if [[ "$CLEAN" == true && -d "$GHOSTTY_SRC" ]]; then
        echo "Cleaning ghostty source..."
        rm -rf "$GHOSTTY_SRC"
    fi

    if [[ -d "${GHOSTTY_SRC}/.git" ]]; then
        echo "Updating ghostty source (ref: ${GHOSTTY_REF})..."
        git -C "$GHOSTTY_SRC" fetch --tags --force origin
        git -C "$GHOSTTY_SRC" checkout "$GHOSTTY_REF"
        fast_forward_branch
        git -C "$GHOSTTY_SRC" submodule update --init --recursive
    else
        echo "Cloning ghostty (ref: ${GHOSTTY_REF})..."
        mkdir -p "$(dirname "$GHOSTTY_SRC")"
        git clone --recursive "$GHOSTTY_REPO" "$GHOSTTY_SRC"
        git -C "$GHOSTTY_SRC" checkout "$GHOSTTY_REF"
        git -C "$GHOSTTY_SRC" submodule update --init --recursive
    fi

    echo "ghostty revision: $(git -C "$GHOSTTY_SRC" rev-parse --short HEAD)"
}

build_xcframework() {
    echo "Building GhosttyKit.xcframework (optimize: ${OPTIMIZE})..."

    cd "$GHOSTTY_SRC"
    zig build \
        -Doptimize="$OPTIMIZE" \
        -Dapp-runtime=none \
        -Demit-xcframework=true \
        -Demit-macos-app=false \
        -Dxcframework-target=native

    local built="${GHOSTTY_SRC}/macos/GhosttyKit.xcframework"
    if [[ ! -d "$built" ]]; then
        echo "Error: GhosttyKit.xcframework was not generated"
        exit 1
    fi

    rm -rf "$XCFRAMEWORK"
    mkdir -p "$OUTPUT_DIR"
    cp -R "$built" "$XCFRAMEWORK"

    local zig_out_share="${GHOSTTY_SRC}/zig-out/share"
    local res_dir="${PROJECT_ROOT}/Sources/Terminal/Resources/ghostty-resources"

    rm -rf "$res_dir"
    mkdir -p "${res_dir}/terminfo"
    cp -R "${zig_out_share}/terminfo/78" "${res_dir}/terminfo/"

    mkdir -p "${res_dir}/ghostty"
    cp -R "${zig_out_share}/ghostty/shell-integration" "${res_dir}/ghostty/"

    echo ""
    echo "GhosttyKit.xcframework installed:"
    echo "  ${XCFRAMEWORK}"
    echo ""
    echo "Ghostty resources installed:"
    echo "  ${res_dir}/"
    find "$res_dir" -type f
}

main() {
    echo "=== setup-libghostty ==="
    echo ""

    check_prerequisites
    fetch_source
    check_zig_version
    setup_metal_toolchain
    setup_sdk_workaround
    build_xcframework

    echo ""
    echo "Done! import GhosttyKit for use in Swift."
}

main
