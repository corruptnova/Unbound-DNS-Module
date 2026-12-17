#!/usr/bin/env bash
# The sha256 of everything that goes into the built binaries: versions.env
# (not MODULE_REVISION, which only names the module's release, nor its
# comments), the build scripts, dropexec's source and the pinned release
# keys. CI reuses binaries built before from the same inputs (build.yml);
# releases always build from source.
#
#   scripts/build-inputs.sh [ROOT]     ROOT: a checkout (default: this one)
set -euo pipefail

cd "${1:-$(dirname "$0")/..}"
{
    grep -v -e '^MODULE_REVISION=' -e '^#' -e '^$' versions.env
    for f in scripts/build.sh scripts/lib.sh src/dropexec.c keys/*.asc; do
        printf '== %s\n' "$f"
        cat "$f"
    done
} | sha256sum | cut -d' ' -f1
