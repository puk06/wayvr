#!/usr/bin/env bash
#
# Remove a locally installed WayVR (binaries, desktop entries and icons).
# Configuration and user data are kept unless --purge is given.
#
# Usage:
#   ./scripts/uninstall-wayvr.sh              # remove, keep config/data
#   ./scripts/uninstall-wayvr.sh --dry-run    # show what would be removed
#   ./scripts/uninstall-wayvr.sh --yes        # skip the confirmation prompt
#   ./scripts/uninstall-wayvr.sh --purge      # also remove config and data
#
# Environment:
#   WAYVR_INSTALL_DIR   binary directory (default: /usr/bin)
#   WAYVR_SHARE_DIR     desktop/icon prefix (default: <prefix>/share)
#   WAYVR_CONFIG_DIR    config directory (default: $XDG_CONFIG_HOME/wayvr)
#   WAYVR_DATA_DIR      data directory (default: $XDG_DATA_HOME/wayvr)

set -euo pipefail

install_dir="${WAYVR_INSTALL_DIR:-/usr/bin}"
share_dir="${WAYVR_SHARE_DIR:-$(dirname -- "$install_dir")/share}"
config_dir="${WAYVR_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/wayvr}"
data_dir="${WAYVR_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/wayvr}"

assume_yes=0
do_purge=0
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
    --yes|-y) assume_yes=1 ;;
    --purge) do_purge=1 ;;
    --dry-run) dry_run=1 ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "unknown option: $arg" >&2
      usage >&2
      exit 1
      ;;
  esac
done

system_files=(
  "$install_dir/wayvr"
  "$install_dir/wayvrctl"
  "$share_dir/applications/wayvr.desktop"
  # Remove the session entry if it was installed by an older version.
  "$share_dir/applications/wayvr-session.desktop"
  "$share_dir/icons/hicolor/128x128/apps/wayvr.png"
  "$share_dir/icons/hicolor/scalable/apps/wayvr.svg"
)

# Never delete files that belong to a package manager install.
if command -v pacman >/dev/null 2>&1; then
  for file in "${system_files[@]}"; do
    [[ -e "$file" ]] || continue
    if owner="$(pacman -Qqo -- "$file" 2>/dev/null)"; then
      echo "error: $file is owned by the package '$owner'." >&2
      echo "       Remove it with your package manager instead." >&2
      exit 1
    fi
  done
fi

if ((!assume_yes && !dry_run)); then
  echo "The following local WayVR files will be removed:"
  for file in "${system_files[@]}"; do
    [[ -e "$file" ]] && echo "  $file"
  done
  if ((do_purge)); then
    echo "  $config_dir (configuration)"
    echo "  $data_dir (user data, including downloaded models)"
  else
    echo "Configuration and user data will be kept."
  fi

  if { exec 3< /dev/tty; } 2>/dev/null; then
    read -r -p "Continue? [y/N] " answer <&3 || answer=N
    exec 3<&-
  else
    answer=N
  fi

  [[ "$answer" == [Yy]* ]] || { echo "Cancelled"; exit 0; }
fi

path_writable() {
  local path="$1"
  while [[ ! -e "$path" && "$path" != "/" ]]; do
    path="$(dirname -- "$path")"
  done
  [[ -w "$path" ]]
}

sudo_cmd=()
for file in "${system_files[@]}"; do
  [[ -e "$file" ]] || continue
  if ! path_writable "$(dirname -- "$file")"; then
    if [[ "$(id -u)" -eq 0 ]]; then
      :
    elif command -v sudo >/dev/null 2>&1; then
      sudo_cmd=(sudo)
    else
      echo "error: cannot write to $(dirname -- "$file") and sudo is not available" >&2
      exit 1
    fi
    break
  fi
done

for file in "${system_files[@]}"; do
  if [[ ! -e "$file" ]]; then
    echo "==> $file (not found)"
    continue
  fi
  echo "==> Removing $file"
  run "${sudo_cmd[@]}" rm -f -- "$file"
done

if [[ -f "$share_dir/icons/hicolor/index.theme" ]] && command -v gtk-update-icon-cache >/dev/null 2>&1; then
  run "${sudo_cmd[@]}" gtk-update-icon-cache -f -t "$share_dir/icons/hicolor"
fi
if command -v update-desktop-database >/dev/null 2>&1; then
  run "${sudo_cmd[@]}" update-desktop-database "$share_dir/applications"
fi

safe_rm_rf() {
  local path="$1"
  if [[ -z "$path" || "$path" == "/" ]]; then
    echo "error: refusing to remove '$path'" >&2
    exit 1
  fi
  if [[ ! -e "$path" ]]; then
    echo "==> $path (not found)"
    return
  fi
  echo "==> Removing $path"
  run rm -rf -- "$path"
}

if ((do_purge)); then
  safe_rm_rf "$config_dir"
  safe_rm_rf "$data_dir"
else
  echo "==> Keeping configuration: $config_dir"
  echo "==> Keeping user data: $data_dir"
fi

echo "==> Done."
