#!/usr/bin/env bash
# Build the pacutils repair package (PKGBUILD, patches and Dockerfile of this directory) in an
# isolated Arch container through an existing BuildKit daemon, and keep the evidence beside it.
#
# Environment:
#   BUILDKIT_ADDR        required. The BuildKit daemon, by address (not by name, so a host's stale
#                        resolver cannot interfere), e.g. tcp://192.0.2.10:1234.
#   SOURCE_COMMIT        required. The exact 40-hex commit of this recipe; the evidence names it.
#   SOURCE_SHA256        required. The sha256 of the source archive of that commit; the evidence
#                        names it.
#   OUTPUT_ROOT          where the evidence directory is created (default: $TMPDIR, else /tmp).
#   BUILD_TIMEOUT        limit of the BuildKit request, as `timeout` reads it (default: 20m).
#   PACUTILS_RECIPE_DIR  the recipe directory (default: the directory of this script).
#
# It never pushes an image and never installs anything on a host.
set -euo pipefail

: "${BUILDKIT_ADDR:?BUILDKIT_ADDR must name the BuildKit daemon, e.g. tcp://192.0.2.10:1234}"
case ${SOURCE_COMMIT:-} in
  '' | *[!0-9a-f]*)
    echo 'SOURCE_COMMIT must be the exact 40-hex commit of this recipe' >&2
    exit 2
    ;;
esac
test "${#SOURCE_COMMIT}" -eq 40
: "${SOURCE_SHA256:?SOURCE_SHA256 must be the sha256 of the source archive of SOURCE_COMMIT}"

recipe=${PACUTILS_RECIPE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}
root=${OUTPUT_ROOT:-${TMPDIR:-/tmp}}
test -d "$root"
output=$(mktemp -d "$root/pacutils-repair-${SOURCE_COMMIT}.XXXXXX")

printf 'source_commit=%s\nsource_archive_sha256=%s\n' "$SOURCE_COMMIT" "$SOURCE_SHA256" >"$output/source.txt"
(cd "$recipe" && sha256sum Dockerfile PKGBUILD ./*.patch test-sandbox.sh build.sh) >"$output/context.sha256"
buildctl --version >"$output/buildctl-version.txt"
timeout --signal=TERM --kill-after=30s "${BUILD_TIMEOUT:-20m}" buildctl \
  --addr "$BUILDKIT_ADDR" build \
  --frontend dockerfile.v0 --opt platform=linux/amd64 \
  --local context="$recipe" --local dockerfile="$recipe" \
  --output "type=local,dest=$output/package" --progress plain \
  2>&1 | tee "$output/build.log"
(cd "$output/package" && sha256sum --check --strict SHA256SUMS)
printf 'PACUTILS_ARTIFACTS=%s\n' "$output"
