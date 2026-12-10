# SPDX-License-Identifier: MIT OR Apache-2.0
# checks/pacutils-recipe.nix
#
# The pacutils repair recipe (pkgs/pacutils) is only exercised by a container build that needs a
# BuildKit daemon. What this check can prove without one: every file of the recipe the PKGBUILD
# names with a checksum IS that file (a patch edited without its checksum fails `makepkg` in the
# container, minutes in), and the build script is shellcheck-clean. test-sandbox.sh is not linted:
# its checksum is pinned in the PKGBUILD and verified below, so it is not edited to please the
# linter, and shellcheck's SC2154 on its exit trap (`result` is assigned inside the trap string)
# is a false positive.
{ pkgs }:
pkgs.runCommand "pacutils-recipe"
  {
    nativeBuildInputs = [
      pkgs.bash
      pkgs.coreutils
      pkgs.shellcheck
    ];
    recipe = ../pkgs/pacutils;
  }
  ''
    set -eu
    cd "$recipe"
    shellcheck build.sh

    # PKGBUILD only assigns variables and defines functions; sourcing it runs none of them.
    . ./PKGBUILD
    checked=0
    for i in "''${!source[@]}"; do
      s=''${source[$i]}
      case $s in
        *://* | git+*) continue ;; # fetched by makepkg, not part of the recipe
      esac
      want=''${sha256sums[$i]}
      got=$(sha256sum "$s" | cut -d' ' -f1)
      if [ "$got" != "$want" ]; then
        echo "PKGBUILD pins $s at $want, but the file is $got" >&2
        exit 1
      fi
      checked=$((checked + 1))
    done
    # the two patches and the sandbox test; fewer means the loop skipped something it should not
    [ "$checked" -eq 3 ]
    echo "pacutils recipe: $checked checksums match" > "$out"
  ''
