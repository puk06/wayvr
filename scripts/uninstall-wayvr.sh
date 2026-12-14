#!/usr/bin/env bash
#
# Uninstall WayVR installed by packaging/arch-local/PKGBUILD.
#
# Configuration and user data are kept unless --purge is given.
#
# Usage:
#   ./scripts/uninstall-wayvr.sh              # remove, keep config/data
#   ./scripts/uninstall-wayvr.sh --dry-run    # show what would be done
#   ./scripts/uninstall-wayvr.sh --yes        # skip the confirmation prompt
#   ./scripts/uninstall-wayvr.sh --purge      # also remove config and data
#   ./scripts/uninstall-wayvr.sh --remove-deps
#                                             # also remove unneeded dependencies
#
# Environment:
#   WAYVR_CONFIG_DIR    config directory (default: $XDG_CONFIG_HOME/wayvr)
#   WAYVR_DATA_DIR      data directory (default: $XDG_DATA_HOME/wayvr)
#   WAYVR_STATE_DIR     state directory (default: $XDG_STATE_HOME/wayvr)

set -euo pipefail

config_dir="${WAYVR_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/wayvr}"
data_dir="${WAYVR_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/wayvr}"
state_dir="${WAYVR_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/wayvr}"

assume_yes=0
do_purge=0
remove_deps=0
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
    --remove-deps) remove_deps=1 ;;
    --dry-run) dry_run=1 ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "unknown option: $arg" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if ! command -v pacman >/dev/null 2>&1; then
  echo "error: pacman not found" >&2
  exit 1
fi

installed_packages="$(pacman -Qq)"
wayvr_packages=()
for p in wayvr-local wayvr wayvr-git wayvr-bin; do
  if grep -Fxq -- "$p" <<<"$installed_packages"; then
    wayvr_packages+=("$p")
  fi
done

legacy_files=(
  /usr/bin/wayvr
  /usr/bin/wayvrctl
  /usr/share/applications/wayvr.desktop
  # Removed by the old install script; clean it up if it is still around.
  /usr/share/applications/wayvr-session.desktop
  /usr/share/icons/hicolor/128x128/apps/wayvr.png
  /usr/share/icons/hicolor/scalable/apps/wayvr.svg
)

legacy_present=()
for file in "${legacy_files[@]}"; do
  [[ -e "$file" ]] || continue
  if pacman -Qqo -- "$file" >/dev/null 2>&1; then
    # Owned files are removed together with the package.
    continue
  fi
  legacy_present+=("$file")
done

if ((${#wayvr_packages[@]} == 0 && ${#legacy_present[@]} == 0)); then
  echo "==> WayVR is not installed (no package and no leftover files)."
else
  if ((!assume_yes && !dry_run)); then
    if ((${#wayvr_packages[@]})); then
      echo "The following pacman package(s) will be removed:"
      printf '  %s\n' "${wayvr_packages[@]}"
      if ((remove_deps)); then
        echo "  (unneeded dependencies will also be removed)"
      fi
    fi
    if ((${#legacy_present[@]})); then
      echo "The following leftover files from the old manual install will be removed:"
      printf '  %s\n' "${legacy_present[@]}"
    fi
    if ((do_purge)); then
      echo "  $config_dir (configuration)"
      echo "  $data_dir (user data, including downloaded models)"
      echo "  $state_dir (runtime state)"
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

  if ((${#wayvr_packages[@]})); then
    pacman_args=(-R)
    if ((remove_deps)); then
      pacman_args+=(-s)
    fi
    pacman_args+=(-n --noconfirm --)
    echo "==> Removing package(s): ${wayvr_packages[*]}"
    run sudo pacman "${pacman_args[@]}" "${wayvr_packages[@]}"
  fi

  # Clean up files left behind by scripts/update-wayvr.sh (pre-package era).
  if ((${#legacy_present[@]})); then
    if [[ "$(id -u)" -eq 0 ]]; then
      sudo_cmd=()
    else
      sudo_cmd=(sudo)
    fi
    for file in "${legacy_present[@]}"; do
      if [[ -e "$file" ]]; then
        echo "==> Removing leftover $file"
        run "${sudo_cmd[@]}" rm -f -- "$file"
      fi
    done
  fi

  if [[ -f /usr/share/icons/hicolor/index.theme ]] && command -v gtk-update-icon-cache >/dev/null 2>&1; then
    if [[ "$(id -u)" -eq 0 ]]; then
      sudo_cmd=()
    else
      sudo_cmd=(sudo)
    fi
    run "${sudo_cmd[@]}" gtk-update-icon-cache -f -t /usr/share/icons/hicolor
  fi
  if command -v update-desktop-database >/dev/null 2>&1; then
    if [[ "$(id -u)" -eq 0 ]]; then
      sudo_cmd=()
    else
      sudo_cmd=(sudo)
    fi
    run "${sudo_cmd[@]}" update-desktop-database /usr/share/applications
  fi
fi

safe_rm_rf() {
  local path="$1"
  if [[ -z "$path" || "$path" == "/" || "$(basename -- "$path")" != "wayvr" ]]; then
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
  safe_rm_rf "$state_dir"
else
  echo "==> Keeping configuration: $config_dir"
  echo "==> Keeping user data: $data_dir"
  echo "==> Keeping state: $state_dir"
fi

echo "==> Done."
