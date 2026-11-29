#!/bin/bash
# macOS binary installer. Keep the whole program in a function for curl | bash.
set -euo pipefail

fail() { echo "agent-hub installer: $*" >&2; exit 1; }
valid_version() { [[ "$1" =~ ^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$ ]]; }
newer() {
  local lhs rhs i
  IFS=. read -r -a lhs <<< "$1"
  IFS=. read -r -a rhs <<< "$2"
  for i in 0 1 2; do
    [ "${lhs[$i]}" -le "${rhs[$i]}" ] || return 0
    [ "${lhs[$i]}" -ge "${rhs[$i]}" ] || return 1
  done
  return 1
}
download() {
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --connect-timeout 15 --max-time 300 --retry 2 "$1" -o "$2" || fail "Download failed: $1 (no installed files changed)."
}

main() {
  mode=--ensure
  requested=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --ensure|--check|--version) mode=$1 ;;
      --release) [ "$#" -ge 2 ] || fail '--release requires X.Y.Z'; requested=$2; shift; valid_version "$requested" || fail 'Expected a stable version X.Y.Z.' ;;
      --help) echo 'Usage: install-cli.sh [--ensure|--check|--version] [--release X.Y.Z]'; echo 'Default: install/update latest stable Release. --check: 0 current, 10 update needed.'; return ;;
      *) fail "Unknown option: $1" ;;
    esac
    shift
  done
  [ "$(uname -s)" = Darwin ] || fail 'Only macOS is supported; Windows and Linux builds are not available.'
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail 'Requires macOS 14 or newer.'
  arch=$(uname -m)
  # Prefer the native Apple Silicon binary even when invoked from a Rosetta shell.
  if [ "$arch" = x86_64 ] && [ "$(sysctl -in sysctl.proc_translated 2>/dev/null || true)" = 1 ]; then arch=arm64; fi
  case "$arch" in arm64|x86_64) ;; *) fail "Unsupported architecture: $arch" ;; esac
  bin_dir=${AGENT_HUB_CLI_BIN_DIR:-"$HOME/.local/bin"}
  state_dir=${AGENT_HUB_CLI_STATE_DIR:-"$HOME/.local/share/agent-hub/cli"}
  case "$bin_dir:$state_dir" in /*:/*) ;; *) fail 'Install directories must be absolute paths.' ;; esac
  binary="$bin_dir/agent-hub"
  installed=missing
  installed_arch=''
  target=''
  if [ -e "$binary" ] || [ -L "$binary" ]; then
    [ -L "$binary" ] || fail "$binary is not managed by this installer. Move it manually first."
    target=$(readlink "$binary")
    case "$target" in "$state_dir"/build.*/agent-hub) ;; *) fail "$binary is an unmanaged symlink. Move it manually first." ;; esac
    if [ -f "${target%/*}/version" ]; then
      installed=$(cat "${target%/*}/version")
      valid_version "$installed" || fail 'Invalid installed version metadata.'
      installed_arch=$(cat "${target%/*}/architecture")
    elif [ -f "${target%/*}/revision" ]; then
      installed=source # Migrate installations made by the old source installer.
    else
      fail 'Managed installation has no version metadata.'
    fi
    [ -x "$binary" ] || installed=missing
  fi
  if [ "$mode" = --version ]; then
    echo "installed=$installed architecture=$installed_arch"
    [ "$installed" != missing ]
    return
  fi
  command -v curl >/dev/null || fail 'curl is required.'
  work=$(mktemp -d "${TMPDIR:-/tmp}/agent-hub-cli.XXXXXX")
  build_dir=''
  staged_link=''
  lock=''
  cleanup() {
    rm -rf "$work"
    [ -z "$build_dir" ] || rm -rf "$build_dir"
    [ -z "$staged_link" ] || rm -f "$staged_link"
    [ -z "$lock" ] || rmdir "$lock"
    return 0
  }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  releases=https://github.com/ximing/agent-hub/releases
  if [ -n "$requested" ]; then
    latest=$requested
  else
    download "$releases/latest/download/cli-version.txt" "$work/version"
    latest=$(cat "$work/version")
    valid_version "$latest" || fail 'Invalid latest CLI release version.'
  fi
  echo "installed=$installed latest=$latest architecture=$arch"
  if valid_version "$installed" && [ "$installed_arch" = "$arch" ]; then
    if [ "$installed" = "$latest" ] || { [ -z "$requested" ] && newer "$installed" "$latest"; }; then
      echo "Already up to date: $binary"
      return 0
    fi
  fi
  [ "$mode" != --check ] || return 10
  mkdir -p "$bin_dir" "$state_dir"
  mkdir "$state_dir/install.lock" 2>/dev/null || fail "Another installer is running, or a stale lock exists: $state_dir/install.lock"
  lock="$state_dir/install.lock"
  if [ -L "$binary" ]; then
    [ "$(readlink "$binary")" = "$target" ] || fail 'Installation changed; rerun the installer.'
  elif [ -e "$binary" ] || [ -n "$target" ]; then
    fail 'Installation changed; rerun the installer.'
  fi
  asset="agent-hub-${latest}-macos-${arch}.tar.gz"
  release="$releases/download/cli-v$latest"
  download "$release/SHA256SUMS" "$work/SHA256SUMS"
  download "$release/$asset" "$work/$asset"
  expected=$(awk -v name="$asset" '$2 == name { print $1 }' "$work/SHA256SUMS")
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || fail 'Missing or ambiguous SHA-256 checksum.'
  actual=$(shasum -a 256 "$work/$asset" | awk '{print $1}')
  [ "$actual" = "$expected" ] || fail 'SHA-256 mismatch; installed CLI was not changed.'
  [ "$(tar -tzf "$work/$asset")" = agent-hub ] || fail 'Unexpected release archive contents.'
  mkdir "$work/unpack"
  tar -xzf "$work/$asset" -C "$work/unpack" agent-hub
  candidate="$work/unpack/agent-hub"
  [ -f "$candidate" ] && [ ! -L "$candidate" ] || fail 'Release binary must be a regular file.'
  chmod 755 "$candidate"
  [ "$("$candidate" --version)" = "agent-hub $latest" ] || fail 'Release binary version does not match the requested version.'
  "$candidate" --help >/dev/null
  build_dir=$(mktemp -d "$state_dir/build.XXXXXX")
  install -m 755 "$candidate" "$build_dir/agent-hub"
  printf '%s\n' "$latest" > "$build_dir/version"
  printf '%s\n' "$arch" > "$build_dir/architecture"
  staged_link="$bin_dir/.agent-hub-install.$$"
  ln -s "$build_dir/agent-hub" "$staged_link"
  mv -fh "$staged_link" "$binary"
  staged_link=''
  build_dir=''
  echo "Installed agent-hub $latest ($arch): $binary"
  echo "Run: $binary --help"
  echo "Add $bin_dir to PATH if needed. Previous builds are retained in $state_dir."
}
main "$@" </dev/null
