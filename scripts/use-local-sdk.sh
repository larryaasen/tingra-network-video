#!/usr/bin/env bash
#
#  use-local-sdk.sh
#  NetworkVideo
#
#  Created by Larry Aasen on 2026-12-17.
#  Copyright © 2026 Larry Aasen.
#  SPDX-License-Identifier: MIT
#
# Gives the Xcode project a local development build of TingraPlugInSDK.
#
# The project references the SDK as the local package Dependencies/TingraPlugInSDK.
# This script copies the SDK there from wherever it was built, so the committed
# project never carries an absolute path. The copy is git-ignored. It is a copy,
# not a link, because Tingra's packaging scripts empty their dist folder, which
# would leave a link to the SDK there pointing at nothing.
#
# Build the SDK first, in a checkout of larryaasen/tingra:
#   scripts/release-sdk.sh --build-only
#
# Usage:
#   scripts/use-local-sdk.sh            # copies ../tingra/dist/sdk/TingraPlugInSDK
#   scripts/use-local-sdk.sh <path>     # copies the SDK package at <path>
#   TINGRA_SDK_DIR=<path> scripts/use-local-sdk.sh

set -euo pipefail

readonly ROOT="$(cd "$(dirname "$0")/.." && pwd)"
readonly DESTINATION="${ROOT}/Dependencies/TingraPlugInSDK"
readonly DEFAULT_SDK="${ROOT}/../tingra/dist/sdk/TingraPlugInSDK"

sdk="${1:-${TINGRA_SDK_DIR:-${DEFAULT_SDK}}}"

if [[ ! -f "${sdk}/Package.swift" ]]; then
    echo "use-local-sdk: ERROR: no TingraPlugInSDK package at ${sdk}." >&2
    echo "use-local-sdk: Build it in a checkout of larryaasen/tingra with" >&2
    echo "use-local-sdk:   scripts/release-sdk.sh --build-only" >&2
    echo "use-local-sdk: then run this script with the path to dist/sdk/TingraPlugInSDK." >&2
    exit 1
fi

sdk="$(cd "${sdk}" && pwd)"
mkdir -p "$(dirname "${DESTINATION}")"
rm -rf "${DESTINATION}"
ditto "${sdk}" "${DESTINATION}"
echo "use-local-sdk: copied ${sdk} to Dependencies/TingraPlugInSDK"
