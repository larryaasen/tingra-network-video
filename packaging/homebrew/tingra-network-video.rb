# typed: false
# frozen_string_literal: true

# Homebrew cask for Tingra Network Video. The source of truth lives here:
# scripts/release.sh renders it into the tap repo `larryaasen/homebrew-tingra`
# as `Casks/tingra-network-video.rb`, with the release's version and sha256
# (Tingra's docs/PLUGINS.md, Decision 66).
#
# The cask downloads the signed, notarized, stapled bundle from this repo's own
# GitHub release and puts it in the operator's Plug-ins folder. NDI's runtime is
# a separate cask, NDI's own package from NDI's site, so nothing of NDI's is
# shipped here and one `brew install` still brings both.
#
# There is no `zap`: the bundle keeps no files of its own. Its one setting is in
# Tingra's preferences, and NDI's settings are shared by every NDI app.
cask "tingra-network-video" do
  version "0.1.0"
  sha256 "REPLACE_WITH_ZIP_SHA256_FROM_release.sh"

  url "https://github.com/larryaasen/tingra-network-video/releases/download/v#{version}/Tingra-Network-Video-#{version}-arm64.zip"
  name "Tingra Network Video"
  desc "NDI-compatible network video plug-in for Tingra"
  homepage "https://github.com/larryaasen/tingra-network-video"

  depends_on arch: :arm64
  depends_on cask: "libndi"
  # A bare symbol is a minimum version.
  depends_on macos: :sequoia

  artifact "NetworkVideo.tingraplugin",
           target: "#{Dir.home}/Library/Application Support/Tingra/Plug-ins/NetworkVideo.tingraplugin"

  caveats <<~EOS
    Tingra loads plug-ins when it opens. Quit and reopen Tingra, or restart
    `tingra-cli serve`, to load this one.

    If you already copied NetworkVideo.tingraplugin into Tingra's Plug-ins
    folder by hand, remove that copy before installing this cask.

    NDI is a registered trademark of Vizrt NDI AB. This plug-in is not
    affiliated with, sponsored by, or tested by Vizrt NDI AB.
  EOS
end
