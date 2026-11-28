#!/usr/bin/env bash
set -euo pipefail

GHOSTTY_REPO="https://github.com/ghostty-org/ghostty.git"
GHOSTTY_REF="${GHOSTTY_REF:-vt-1.0.2}"
OPTIMIZE="${OPTIMIZE:-ReleaseFast}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
GHOSTTY_SRC="${PROJECT_ROOT}/.build/ghostty"
XCFRAMEWORK="${PROJECT_ROOT}/vendor/ghostty-vt.xcframework"
PREBUILT=false
CLEAN=false

usage() {
  cat <<HELP
Usage: $(basename "$0") [--ref REF] [--optimize OPT] [--clean] [--prebuilt]
Build libghostty-vt (default vt-1.0.2) and regenerate bundled resources.
All Zig commands run via mise exec --. No Metal toolchain is required.
--prebuilt uses the checksum-pinned official xcframework (vt-1.0.0 or vt-1.0.2) instead of compiling it.
The stable 1.0.x sources require Zig 0.17.x (pinned in mise.toml).
HELP
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ref) GHOSTTY_REF="$2"; shift 2 ;;
    --optimize) OPTIMIZE="$2"; shift 2 ;;
    --clean) CLEAN=true; shift ;;
    --prebuilt) PREBUILT=true; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 1 ;;
  esac
done
# Pinned, verified release artifacts. Add a row per supported release.
case "$GHOSTTY_REF" in
  vt-1.0.0)
    VT_VERSION=1.0.0
    EXPECTED_REV=0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec
    XCFRAMEWORK_SHA256=2c32b7409b2b6c2ef6cfd606526de357762ad458bdc27134ad074e86506a8bc2
    THEMES_SHA256=38bb80d98456677bad9a78a76e83a1e4851e88900aec93af74c6251ca32b78a0
    LICENSE_COMMIT=27cbbb5 ;;
  vt-1.0.2)
    VT_VERSION=1.0.2
    EXPECTED_REV=573c4a21e02311ae87844af26b6a7a179f82858e
    XCFRAMEWORK_SHA256=15477209ce86ad1c944f217e925c84acf796ecc51aba7a935aaa1a7769890bd6
    THEMES_SHA256=b9efec975b065de7db27bd34d7a056f491a3726ce14a4a41c53ccdcf2a9a285d
    LICENSE_COMMIT=494b809 ;;
  *)
    VT_VERSION=""; EXPECTED_REV=""; XCFRAMEWORK_SHA256=""; THEMES_SHA256=""; LICENSE_COMMIT=27cbbb5 ;;
esac
for tool in mise git curl unzip tic; do
  command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
if [[ "$PREBUILT" == true && -z "$XCFRAMEWORK_SHA256" ]]; then
  echo "--prebuilt only supports checksum-pinned releases (vt-1.0.0, vt-1.0.2)" >&2
  exit 1
fi
mkdir -p "${PROJECT_ROOT}/.build" "${PROJECT_ROOT}/vendor"
if [[ "$CLEAN" == true ]]; then rm -rf "$GHOSTTY_SRC"; fi
if [[ -d "${GHOSTTY_SRC}/.git" ]]; then
  git -C "$GHOSTTY_SRC" fetch --depth 1 origin "$GHOSTTY_REF"
  git -C "$GHOSTTY_SRC" checkout --detach FETCH_HEAD
else
  git clone --depth 1 --branch "$GHOSTTY_REF" "$GHOSTTY_REPO" "$GHOSTTY_SRC"
fi
if [[ -n "$EXPECTED_REV" && "$(git -C "$GHOSTTY_SRC" rev-parse HEAD)" != "$EXPECTED_REV" ]]; then
  echo "Unexpected ${GHOSTTY_REF} revision" >&2; exit 1
fi
echo "ghostty revision: $(git -C "$GHOSTTY_SRC" rev-parse HEAD)"
if [[ "$PREBUILT" == true ]]; then
  archive="${PROJECT_ROOT}/.build/ghostty-vt-${VT_VERSION}.xcframework.zip"
  curl -fL "https://release.files.ghostty.org/libghostty-vt/${VT_VERSION}/ghostty-vt-${VT_VERSION}.xcframework.zip" -o "$archive"
  echo "${XCFRAMEWORK_SHA256}  $archive" | shasum -a 256 -c -
  staged="${PROJECT_ROOT}/.build/vt-prebuilt"
  rm -rf "$staged"
  mkdir -p "$staged"
  unzip -q "$archive" -d "$staged"
  built="${staged}/ghostty-vt.xcframework"
else
  required=$(sed -n 's/.*\.minimum_zig_version = "\([^"]*\)".*/\1/p' "${GHOSTTY_SRC}/build.zig.zon")
  current=$(mise exec -- zig version)
  if [[ "${current%.*}" != "${required%.*}" ]]; then
    echo "Error: ${GHOSTTY_REF} requires Zig ${required%.*}.x; mise provides ${current}." >&2
    echo "Use --prebuilt, or install a compatible Zig via mise." >&2
    exit 1
  fi
  (cd "$GHOSTTY_SRC" && mise exec -- zig build -Demit-lib-vt=true -Demit-xcframework=true -Doptimize="$OPTIMIZE")
  built="${GHOSTTY_SRC}/zig-out/lib/ghostty-vt.xcframework"
fi
[[ -d "$built" ]] || { echo 'Missing xcframework' >&2; exit 1; }
rm -rf "$XCFRAMEWORK"
cp -R "$built" "$XCFRAMEWORK"

# Only generate resources here. These are upstream definitions, never edited output.
# Generate terminfo from the pinned upstream definition.
terminfo="${PROJECT_ROOT}/.build/ghostty.terminfo"
mise exec -- zig run --dep ghostty-terminfo \
  -Mroot="${SCRIPT_DIR}/generate-terminfo.zig" \
  -Mghostty-terminfo="${GHOSTTY_SRC}/src/terminfo/ghostty.zig" > "$terminfo"
res_dir="${PROJECT_ROOT}/Sources/Terminal/Resources/ghostty-resources"
rm -rf "$res_dir"
mkdir -p "${res_dir}/terminfo" "${res_dir}/ghostty"
tic -x -o "${res_dir}/terminfo" "$terminfo"
cp -R "${GHOSTTY_SRC}/src/shell-integration" "${res_dir}/ghostty/"
cp "${GHOSTTY_SRC}/LICENSE" "${res_dir}/ghostty/LICENSE"
# Themes are the same pinned dependency used by this Ghostty source revision.
themes_url=$(sed -n 's/.*\.url = "\(https:.*ghostty-themes.*\)".*/\1/p' "${GHOSTTY_SRC}/build.zig.zon")
if [[ -n "$themes_url" ]]; then
  curl -fL "$themes_url" -o "${PROJECT_ROOT}/.build/ghostty-themes.tgz"
  if [[ -n "$THEMES_SHA256" ]]; then
    echo "${THEMES_SHA256}  ${PROJECT_ROOT}/.build/ghostty-themes.tgz" | shasum -a 256 -c -
  fi
  mkdir -p "${PROJECT_ROOT}/.build/ghostty-themes"
  tar -xzf "${PROJECT_ROOT}/.build/ghostty-themes.tgz" -C "${PROJECT_ROOT}/.build/ghostty-themes"
  themes_dir="${PROJECT_ROOT}/.build/ghostty-themes/ghostty"
  if [[ -d "$themes_dir" ]]; then
    cp -R "$themes_dir" "${res_dir}/ghostty/themes"
    curl -fL https://raw.githubusercontent.com/mbadolato/iTerm2-Color-Schemes/${LICENSE_COMMIT}/LICENSE \
      -o "${res_dir}/ghostty/themes/LICENSE"
  fi
fi
echo "Installed ${XCFRAMEWORK}; regenerated resources. Swift module: GhosttyVt"
