Tingra Network Video
====================

A plug-in for Tingra that brings video and sound from your local network in as
Tingra inputs, and sends Tingra's program back out. It is NDI(R) compatible.

You need
--------
- A Mac with Apple silicon, macOS 15 or later, and a current version of Tingra.
- NDI's runtime, which this download does not include. Install it with Homebrew
  (brew install --cask libndi) or download it from https://ndi.video.

Install
-------
1. Copy NetworkVideo.tingraplugin into this folder in your home folder, making
   the folder if it is not there:
   Library/Application Support/Tingra/Plug-ins
   (In the Finder, hold Option and open the Go menu to find Library.)
2. Quit and reopen Tingra, or restart tingra-cli serve.
3. If macOS asks whether Tingra may find devices on your local network, choose
   Allow.

NDI sources on your network then appear in Tingra's sidebar, under Network.

More: https://github.com/larryaasen/tingra-network-video

Tingra Network Video is MIT licensed: see LICENSE. Using or sharing it is also
subject to NDI's SDK terms: see NDI-TERMS.md.

NDI(R) is a registered trademark of Vizrt NDI AB. Tingra Network Video is not
affiliated with, sponsored by, or tested by Vizrt NDI AB.
