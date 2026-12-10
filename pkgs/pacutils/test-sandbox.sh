#!/usr/bin/env bash
set -euo pipefail

pacconf=${1:?usage: test-sandbox.sh /path/to/pacconf}
pacconf=$(realpath "$pacconf")
work=$(mktemp -d)
trap 'result=$?; if ((result)); then printf "sandbox regression failed (exit %s)\n" "$result" >&2; if test -f "$work/stderr"; then cat "$work/stderr" >&2; fi; fi; rm -rf -- "$work"' EXIT

assert_config() {
  local name=$1 directives=$2 expected=$3 selector actual reference
  printf '[options]\nArchitecture = x86_64\nDownloadUser = alpm\n%b' "$directives" > "$work/config"
  for selector in DisableSandbox DisableSandboxFilesystem DisableSandboxSyscalls DisableSandboxNetwork; do
    actual=$("$pacconf" --config="$work/config" "$selector" 2> "$work/stderr")
    test ! -s "$work/stderr"
    reference=$(pacman-conf --config="$work/config" "$selector")
    test "$actual" = "$reference" || {
      printf '%s: %s differs from pacman-conf\n' "$name" "$selector" >&2
      exit 1
    }
  done
  actual=$("$pacconf" --config="$work/config" DisableSandbox 2> "$work/stderr")
  test ! -s "$work/stderr"
  test "$actual" = "$expected"
  test "$("$pacconf" --config="$work/config" DownloadUser)" = alpm
  printf 'PASS %s\n' "$name"
}

all=$'DisableSandboxFilesystem\nDisableSandboxSyscalls\nDisableSandboxNetwork'
assert_config default '' ''
assert_config alias 'DisableSandbox\n' "$all"
assert_config filesystem 'DisableSandboxFilesystem\n' DisableSandboxFilesystem
assert_config syscalls 'DisableSandboxSyscalls\n' DisableSandboxSyscalls
assert_config network 'DisableSandboxNetwork\n' DisableSandboxNetwork
assert_config granular-all 'DisableSandboxFilesystem\nDisableSandboxSyscalls\nDisableSandboxNetwork\n' "$all"
printf 'DisableSandboxNetwork\n' > "$work/included"
assert_config include "DisableSandboxFilesystem\nInclude = $work/included\n" $'DisableSandboxFilesystem\nDisableSandboxNetwork'
