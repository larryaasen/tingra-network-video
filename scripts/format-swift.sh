#!/usr/bin/env bash
#
#  format-swift.sh
#  NetworkVideo
#
#  Created by Larry Aasen on 2026-12-17.
#  Copyright © 2026 Larry Aasen.
#  SPDX-License-Identifier: MIT
#
# Formats every Swift source file in place with the toolchain's swift-format
# and the root .swift-format configuration.

set -euo pipefail

cd "$(dirname "$0")/.."

find NetworkVideo NetworkVideoTests -name '*.swift' -print0 \
    | xargs -0 xcrun swift-format format --in-place --parallel --configuration .swift-format

echo "Formatted all Swift sources in NetworkVideo/ and NetworkVideoTests/."
