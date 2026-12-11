#!/usr/bin/env bash
#
# Build WayVR from this checkout and overwrite the existing system install.
#
# Usage:
#   ./scripts/update-wayvr.sh               # build + install over /usr/bin
#   ./scripts/update-wayvr.sh --pull        # git pull --ff-only, then build + install
#   ./scripts/update-wayvr.sh --build-only  # build only, do not install
#   ./scripts/update-wayvr.sh --no-whisper  # build without the whisper feature
#   ./scripts/update-wayvr.sh --dry-run     # show what would be done
#
# Environment:
#   WAYVR_INSTALL_DIR   destination directory for binaries (default: /usr/bin)
#   WAYVR_SHARE_DIR     destination for desktop files/icons
#                       (default: <prefix>/share, e.g. /usr/share)
#   WAYVR_PROFILE       cargo profile (default: release)

set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

install_dir="${WAYVR_INSTALL_DIR:-/usr/bin}"
share_dir="${WAYVR_SHARE_DIR:-$(dirname -- "$install_dir")/share}"
profile="${WAYVR_PROFILE:-release}"

do_pull=0
build_only=0
no_whisper=0
dry_run=0

usage() {
  sed -n '3,/^$/p' "${BASH_SOURCE[0]}" | sed -e 's/^# \{0,1\}//'
}

run() {
  if ((dry_run)); then
    printf '+ '
    printf '%q ' "$@"
    printf '\n'
  else
    "$@"
  fi
}

for arg in "$@"; do
  case "$arg" in
    --pull) do_pull=1 ;;
    --build-only) build_only=1 ;;
    --no-whisper) no_whisper=1 ;;
    --dry-run) dry_run=1 ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "unknown option: $arg" >&2
      usage >&2
      exit 1
      ;;
  esac
done

case "$profile" in
  dev) bin_dir="target/debug" ;;
  release) bin_dir="target/release" ;;
  *) bin_dir="target/$profile" ;;
esac

has_vulkan_headers() {
  printf '#include <vulkan/vulkan.h>\n' | "${CC:-cc}" -E -x c - >/dev/null 2>&1
}

if ((do_pull)); then
  branch="$(git rev-parse --abbrev-ref HEAD)"
  upstream="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"

  if [[ -z "$upstream" ]]; then
    echo "error: branch '$branch' has no upstream; set one with: git branch --set-upstream-to=<remote>/<branch>" >&2
    exit 1
  fi

  echo "==> Updating $branch from $upstream"
  run git pull --ff-only
fi

if ! command -v cargo >/dev/null 2>&1; then
  echo "error: cargo not found in PATH" >&2
  exit 1
fi

build_args=()
if ((no_whisper)); then
  build_args+=(--no-default-features --features openvr,openxr,osc,wayland,x11)
elif ((!dry_run)) && ! has_vulkan_headers; then
  echo "error: Vulkan headers not found (the whisper feature needs them)." >&2
  echo "       Install them (e.g. sudo pacman -S vulkan-headers)," >&2
  echo "       or rerun with --no-whisper to build without voice recognition." >&2
  exit 1
fi

echo "==> Building WayVR ($profile)"
run cargo build --profile "$profile" -p wayvr "${build_args[@]}"
run cargo build --profile "$profile" -p wayvrctl

if ((!dry_run)); then
  echo "==> Built: $("$bin_dir/wayvr" --version 2>/dev/null || echo "$bin_dir/wayvr")"
fi

if ((build_only)); then
  echo "==> Build complete (not installed)"
  exit 0
fi

if [[ ! -d "$install_dir" ]]; then
  echo "error: install directory does not exist: $install_dir" >&2
  exit 1
fi

path_writable() {
  local path="$1"
  while [[ ! -e "$path" && "$path" != "/" ]]; do
    path="$(dirname -- "$path")"
  done
  [[ -w "$path" ]]
}

sudo_cmd=()
if ! path_writable "$install_dir" || ! path_writable "$share_dir"; then
  if [[ "$(id -u)" -eq 0 ]]; then
    :
  elif command -v sudo >/dev/null 2>&1; then
    sudo_cmd=(sudo)
  else
    echo "error: $install_dir or $share_dir is not writable and sudo is not available" >&2
    exit 1
  fi
fi

install_one() {
  local src="$1"
  local dest="$2"
  local mode="$3"

  if ((!dry_run)) && [[ ! -f "$src" ]]; then
    echo "error: build output not found: $src" >&2
    exit 1
  fi

  if ((!dry_run)) && [[ -f "$dest" ]] && cmp -s "$src" "$dest"; then
    echo "==> $dest is already up to date"
    return
  fi

  echo "==> Installing $dest"
  run "${sudo_cmd[@]}" install -Dm"$mode" "$src" "$dest"
}

for bin in wayvr wayvrctl; do
  install_one "$bin_dir/$bin" "$install_dir/$bin" 755
done

install_one wayvr/wayvr.desktop "$share_dir/applications/wayvr.desktop" 644
install_one wayvr/wayvr-session.desktop "$share_dir/applications/wayvr-session.desktop" 644
install_one wayvr/wayvr.png "$share_dir/icons/hicolor/128x128/apps/wayvr.png" 644
install_one wayvr/wayvr.svg "$share_dir/icons/hicolor/scalable/apps/wayvr.svg" 644

if [[ -f "$share_dir/icons/hicolor/index.theme" ]] && command -v gtk-update-icon-cache >/dev/null 2>&1; then
  run "${sudo_cmd[@]}" gtk-update-icon-cache -f -t "$share_dir/icons/hicolor"
fi
if command -v update-desktop-database >/dev/null 2>&1; then
  run "${sudo_cmd[@]}" update-desktop-database "$share_dir/applications"
fi

echo "==> Done. Restart WayVR to use the new build."
