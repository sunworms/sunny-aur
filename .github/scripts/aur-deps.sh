#!/bin/bash
# Build and install the dependencies pacman cannot provide.
# Usage (as root): aur-deps.sh <dir containing a PKGBUILD>
# A dependency comes from pkgs/<name> if it exists there, otherwise from the AUR.
# AUR builds go to /tmp/out so that they are published with the package.
set -euo pipefail

declare -A seen

die() { echo "::error::$*" >&2; exit 1; }

install_deps() {
  local info dep
  local -a deps
  info=$(cd "$1" && sudo -u builder makepkg --printsrcinfo)
  mapfile -t deps < <(sed -nE 's/^\t(make|check)?depends(_x86_64)? = //p' <<<"$info")
  for dep in "${deps[@]}"; do
    pacman -T "$dep" >/dev/null && continue        # already installed
    pacman -Sp "$dep" >/dev/null 2>&1 && continue  # makepkg -s will get it
    build_dep "${dep%%[<>=]*}"
    pacman -T "$dep" >/dev/null || die "$dep is still unsatisfied after building it"
  done
}

build_dep() {
  local name=$1 dir out url
  [[ -z ${seen[$name]:-} ]] || die "dependency cycle at $name"
  seen[$name]=1
  dir=$(mktemp -d /tmp/dep.XXXXXX)

  if [ -f "$GITHUB_WORKSPACE/pkgs/$name/PKGBUILD" ]; then
    cp -r "$GITHUB_WORKSPACE/pkgs/$name" "$dir/src"
    out=$dir/out    # published by its own matrix job
  else
    git clone --depth 1 "https://aur.archlinux.org/$name.git" "$dir/src" || true
    if [ ! -f "$dir/src/PKGBUILD" ]; then
      rm -rf "$dir/src"    # AUR unreachable: try the official GitHub mirror
      git clone --depth 1 --single-branch --branch "$name" \
        https://github.com/archlinux/aur.git "$dir/src" || true
    fi
    [ -f "$dir/src/PKGBUILD" ] || die "no AUR package called $name"
    out=/tmp/out
  fi
  mkdir -p "$out"
  chown -R builder "$dir" "$out"

  install_deps "$dir/src"
  (
    cd "$dir/src"
    sudo -u builder makepkg -od --noconfirm    # fetch sources, set pkgver
    sed -i "s/^pkgrel=.*/&.$GITHUB_RUN_NUMBER/" PKGBUILD
    sudo -u builder env LC_CTYPE=C.UTF-8 PKGDEST="$out" \
      makepkg -sief --holdver --noconfirm
  )
  unset "seen[$name]"
}

install_deps "$1"
