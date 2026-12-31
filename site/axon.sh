#!/bin/sh
# Installs Axon, the engine of Nekox, for this user, and starts it as a service:
#   curl -fsSL https://fingergohappy.github.io/nekox-macos/axon.sh | sh
# Run it again to update. Source and other packages: https://github.com/fingergohappy/axon
set -eu

fail() { echo "axon: $*" >&2; exit 1; }

main() {
  repo=https://github.com/fingergohappy/axon
  bin=$HOME/.local/bin

  case $(uname -s) in
    Darwin) system=apple-darwin ;;
    Linux) system=unknown-linux-musl ;;
    *) fail "there is no package for $(uname -s). On Windows, use WSL2." ;;
  esac
  case $(uname -m) in
    arm64 | aarch64) cpu=aarch64 ;;
    x86_64 | amd64) cpu=x86_64 ;;
    *) fail "there is no package for $(uname -m)." ;;
  esac
  # A second copy beside one from a package would be the older one some day.
  other=$(command -v axon || true)
  case $other in
    "" | "$bin/axon") ;;
    *) fail "already installed at $other. Update it the way it was installed." ;;
  esac

  latest=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$repo/releases/latest")
  version=${latest##*/}
  name=axon-$version-$cpu-$system
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  echo "Downloading Axon $version"
  curl -fsSL -o "$work/$name.tar.gz" "$repo/releases/download/$version/$name.tar.gz"
  curl -fsSL -o "$work/sums" "$repo/releases/download/$version/SHA256SUMS.txt"
  want=$(awk -v f="$name.tar.gz" '{ sub(/^.*[\/*]/, "", $2) } $2 == f { print $1 }' "$work/sums")
  if command -v sha256sum >/dev/null; then have=$(sha256sum "$work/$name.tar.gz"); else have=$(shasum -a 256 "$work/$name.tar.gz"); fi
  [ -n "$want" ] && [ "$want" = "${have%% *}" ] || fail "the download is damaged. Try again."

  tar -xzf "$work/$name.tar.gz" -C "$work"
  mkdir -p "$bin"
  install -m 755 "$work/$name/axon" "$bin/.axon.new"
  mv -f "$bin/.axon.new" "$bin/axon"
  "$bin/axon" service install

  if [ "$system" = apple-darwin ]; then
    echo "Axon $version is running. Open Nekox."
  else
    echo "Axon $version is running. To see its terminals:"
    echo "  on your Mac: install Nekox and Axon there, then connect the machines, $repo#4-connect-several-machines"
    echo "  on your iPhone: run $bin/axon pair"
  fi
  case :$PATH: in
    *:"$bin":*) ;;
    *) echo "To use the axon command in a terminal, add $bin to your PATH." ;;
  esac
}

main
