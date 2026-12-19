#!/bin/zsh
#
#  install.sh
#  NetworkVideo
#
#  Created by Larry Aasen on 2026-12-17.
#  Copyright © 2026 Larry Aasen.
#  SPDX-License-Identifier: MIT
#
#  Builds NetworkVideo.tingraplugin and copies it into the operator's Tingra
#  Plug-ins folder, replacing any copy already there. Tingra loads bundles at
#  launch, so quit and reopen Tingra (or restart `tingra-cli serve`) afterward.
#
#  Usage: scripts/install.sh [--release]
#

set -euo pipefail

repo_root="${0:A:h:h}"
configuration="Debug"

for argument in "$@"; do
    case "$argument" in
        --release) configuration="Release" ;;
        -h|--help)
            print "Usage: scripts/install.sh [--release]"
            exit 0
            ;;
        *)
            print -u2 "error: unknown option '$argument'. Usage: scripts/install.sh [--release]"
            exit 64
            ;;
    esac
done

if [[ ! -e "$repo_root/Dependencies/TingraPlugInSDK/Package.swift" ]]; then
    print -u2 "error: the TingraPlugInSDK package is not linked. Run scripts/use-local-sdk.sh first."
    exit 1
fi

derived_data="$repo_root/build/DerivedData"
plug_ins_folder="$HOME/Library/Application Support/Tingra/Plug-ins"
product="$derived_data/Build/Products/$configuration/NetworkVideo.tingraplugin"

xcodebuild build \
    -project "$repo_root/NetworkVideo.xcodeproj" \
    -scheme NetworkVideo \
    -configuration "$configuration" \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$derived_data" \
    -quiet

if [[ ! -d "$product" ]]; then
    print -u2 "error: the build produced no bundle at $product."
    exit 1
fi

codesign --verify --strict "$product"

mkdir -p "$plug_ins_folder"
rm -rf "$plug_ins_folder/NetworkVideo.tingraplugin"
ditto "$product" "$plug_ins_folder/NetworkVideo.tingraplugin"

print "Installed $configuration NetworkVideo.tingraplugin in $plug_ins_folder."
print "Quit and reopen Tingra (or restart tingra-cli serve) to load it."
