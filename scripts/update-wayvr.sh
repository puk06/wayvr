#!/usr/bin/env bash
#
# Build WayVR from this checkout as a pacman package and install it.
#
# Usage:
#   ./scripts/update-wayvr.sh                  # build + install (default: no whisper)
#   ./scripts/update-wayvr.sh --with-whisper   # build with whisper support
#   ./scripts/update-wayvr.sh --pull           # git pull --ff-only, then build + install
#   ./scripts/update-wayvr.sh --build-only     # build the package only, do not install
#   ./scripts/update-wayvr.sh --clean          # remove build/package dirs first
#   ./scripts/update-wayvr.sh --install-deps   # install missing deps without asking
#   ./scripts/update-wayvr.sh --dry-run        # show what would be done
#   ./scripts/update-wayvr.sh -y, --yes        # do not ask before replacing conflicts
#
# The package is built from packaging/arch-local/PKGBUILD (package name:
# wayvr-local) and installed with pacman -U, so its dependencies
# (openvr, openxr, xwayland-satellite, ...) are tracked by pacman.
#
# Configuration and user data (~/.config/wayvr, ~/.local/share/wayvr,
# ~/.local/state/wayvr) are never touched by this script.

set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
pkgbuild_dir="$repo_root/packaging/arch-local"
build_dir="$repo_root/build-local-makepkg"
pkgdest="$repo_root/build-local-pkg"
pkgname="wayvr-local"

do_pull=0
build_only=0
with_whisper=0
install_deps=0
do_clean=0
dry_run=0
assume_yes=0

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
    --build-only|--no-install) build_only=1 ;;
    --with-whisper) with_whisper=1 ;;
    --no-whisper) with_whisper=0 ;;
    --install-deps) install_deps=1 ;;
    --clean) do_clean=1 ;;
    --dry-run) dry_run=1 ;;
    -y|--yes) assume_yes=1 ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "unknown option: $arg" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! -f "$pkgbuild_dir/PKGBUILD" ]]; then
  echo "error: PKGBUILD not found: $pkgbuild_dir/PKGBUILD" >&2
  exit 1
fi

if ((do_pull)); then
  branch="$(git -C "$repo_root" rev-parse --abbrev-ref HEAD)"
  upstream="$(git -C "$repo_root" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"

  if [[ -z "$upstream" ]]; then
    echo "error: branch '$branch' has no upstream; set one with: git branch --set-upstream-to=<remote>/<branch>" >&2
    exit 1
  fi

  echo "==> Updating $branch from $upstream"
  run git -C "$repo_root" pull --ff-only
fi

if ((do_clean)); then
  echo "==> Removing build directories"
  if ((dry_run)); then
    printf '+ rm -rf -- %q %q %q\n' "$build_dir" "$pkgdest" "$pkgbuild_dir/src"
  else
    rm -rf -- "$build_dir" "$pkgdest" "$pkgbuild_dir/src"
  fi
fi

for cmd in git cargo makepkg pacman; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "error: required command not found: $cmd" >&2
    exit 1
  fi
done

# Read the dependency lists from PKGBUILD so they stay in sync.
mapfile -t required_deps < <(
  set +u
  startdir="$pkgbuild_dir"
  # shellcheck disable=SC1091
  source "$pkgbuild_dir/PKGBUILD"
  printf '%s\n' "${depends[@]}" "${makedepends[@]}"
)

mapfile -t missing_deps < <(pacman -T "${required_deps[@]}" 2>/dev/null || true)

if ((${#missing_deps[@]})); then
  echo "==> Missing dependencies:"
  printf '    %s\n' "${missing_deps[@]}"

  if ((install_deps == 0)); then
    if ((dry_run)); then
      printf '+ sudo pacman -S --needed --asdeps --noconfirm -- '
      printf '%q ' "${missing_deps[@]}"
      printf '\n'
    elif [[ -t 0 ]]; then
      read -r -p "Install them with pacman now? [Y/n] " answer || answer=""
      case "${answer:-Y}" in
        [Yy]*) install_deps=1 ;;
        *)
          echo "Install them manually:" >&2
          echo "  sudo pacman -S --needed --asdeps ${missing_deps[*]}" >&2
          exit 1
          ;;
      esac
    else
      echo "Install them manually:" >&2
      echo "  sudo pacman -S --needed --asdeps ${missing_deps[*]}" >&2
      exit 1
    fi
  fi
fi

if ((install_deps)) && ((${#missing_deps[@]})); then
  echo "==> Installing missing dependencies"
  run sudo pacman -S --needed --asdeps --noconfirm -- "${missing_deps[@]}"
fi

echo "==> Building package ($pkgname)"
run mkdir -p -- "$pkgdest"
if ((dry_run)); then
  printf '+ (cd %q && WAYVR_WHISPER=%q BUILDDIR=%q PKGDEST=%q makepkg --force --noconfirm)\n' \
    "$pkgbuild_dir" "$with_whisper" "$build_dir" "$pkgdest"
else
  (
    cd -- "$pkgbuild_dir"
    WAYVR_WHISPER="$with_whisper" \
      BUILDDIR="$build_dir" \
      PKGDEST="$pkgdest" \
      makepkg --force --noconfirm
  )
fi

if ((build_only)); then
  if ((dry_run)); then
    echo "==> Dry run complete (nothing was built)"
  else
    echo "==> Package built (not installed):"
    find "$pkgdest" -maxdepth 1 -type f -name "${pkgname}-*.pkg.tar.*" -printf '    %p\n' | sort
  fi
  exit 0
fi

if ((dry_run)); then
  echo "==> Dry run complete (nothing was built or installed)"
  exit 0
fi

mapfile -t built_packages < <(
  find "$pkgdest" -maxdepth 1 -type f -name "${pkgname}-*.pkg.tar.*" -printf '%T@ %p\n' \
    | sort -n \
    | cut -d' ' -f2-
)

if ((${#built_packages[@]} == 0)); then
  echo "error: no package was produced in $pkgdest" >&2
  exit 1
fi

pkgfile="${built_packages[-1]}"
echo "==> Built: $pkgfile"

# Refuse to silently replace a foreign WayVR package. wayvr-local itself is
# upgraded normally by pacman -U.
installed_packages="$(pacman -Qq)"
conflicting=()
for p in wayvr wayvr-git wayvr-bin; do
  if grep -Fxq -- "$p" <<<"$installed_packages"; then
    conflicting+=("$p")
  fi
done

if ((${#conflicting[@]})); then
  echo "==> Conflicting packages are installed: ${conflicting[*]}"
  if ((assume_yes == 0)); then
    if [[ -t 0 ]]; then
      read -r -p "Remove them and replace with $pkgname? [Y/n] " answer || answer=""
      case "${answer:-Y}" in
        [Yy]*) ;;
        *) echo "Aborted."; exit 1 ;;
      esac
    else
      echo "Remove them manually, then run this script again:" >&2
      echo "  sudo pacman -Rns ${conflicting[*]}" >&2
      exit 1
    fi
  fi
  sudo pacman -Rns --noconfirm -- "${conflicting[@]}"
fi

# The old scripts installed files directly, so /usr/bin/wayvr etc. may exist
# without an owner. Allow pacman to replace exactly those files.
overwrite_args=()
for file in \
  /usr/bin/wayvr \
  /usr/bin/wayvrctl \
  /usr/share/applications/wayvr.desktop \
  /usr/share/icons/hicolor/128x128/apps/wayvr.png \
  /usr/share/icons/hicolor/scalable/apps/wayvr.svg
do
  [[ -e "$file" ]] || continue
  if ! pacman -Qqo -- "$file" >/dev/null 2>&1; then
    overwrite_args+=(--overwrite "$file")
  fi
done

if ((${#overwrite_args[@]})); then
  echo "==> Replacing files from the previous manual install"
fi

echo "==> Installing $pkgname"
sudo pacman -U --noconfirm "${overwrite_args[@]}" -- "$pkgfile"

if command -v systemctl >/dev/null 2>&1; then
  systemctl --user daemon-reload >/dev/null 2>&1 || true
fi

echo
echo "Installed: $(pacman -Q "$pkgname" 2>/dev/null || true)"
echo "Configuration and user data were left untouched:"
echo "  ~/.config/wayvr"
echo "  ~/.local/share/wayvr"
echo "  ~/.local/state/wayvr"
echo
echo "Restart WayVR (and WiVRn) to use the new build."
