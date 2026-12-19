# Tingra Network Video

A plug-in for [Tingra](https://github.com/larryaasen/tingra) that brings video and sound from the local network in as Tingra inputs. It is **NDI® compatible**: every NDI source on your network appears in Tingra's sidebar under **Network**, ready to put on a shot.

NDI® is a registered trademark of Vizrt NDI AB. Learn about NDI at [ndi.video](https://ndi.video). Tingra Network Video is not affiliated with, sponsored by, or tested by Vizrt NDI AB.

## What it does

- **Finds sources as they come and go.** Each NDI source on the network becomes a `network` input named for the source. When a source leaves, its input goes away, and when it comes back, the input returns.
- **Picture and sound together.** Video arrives in the sender's best native format, including 16-bit and HDR, and is converted to Tingra's working format on the GPU. Sound is held back up to 100 ms to stay with its picture.
- **Sound at the right level.** NDI's reference level is 20 dB below full scale, and the plug-in follows it. A sender that sends at full scale instead can be corrected with the input's **Sender Uses Full-Scale Audio** setting, off by default.

This release receives only. Sending Tingra's program as an NDI source, and tally, come later.

## Requirements

- Tingra on macOS 15 or later, on Apple silicon.
- **NDI's runtime**, which this plug-in does not include. Install it with Homebrew:

  ```bash
  brew install --cask libndi
  ```

  or download it from [ndi.video](https://ndi.video). The plug-in looks for `libndi.dylib` in the folder named by `NDI_RUNTIME_DIR_V6`, then in `/usr/local/lib`. Without the runtime, it adds no inputs and reports an error in Tingra's log that says how to install it.

## Install

Copy `NetworkVideo.tingraplugin` into `~/Library/Application Support/Tingra/Plug-ins/`, then quit and reopen Tingra, or restart `tingra-cli serve`. Tingra loads plug-ins at launch.

To check that it loaded:

```bash
tingra-cli plug-ins
```

```bash
tingra-cli devices --type network
```

## Tips

- **Allow Local Network access.** The first time Tingra looks for sources, macOS asks whether Tingra may find devices on your local network. If that was refused, Tingra's log says so. Turn Tingra on in System Settings > Privacy & Security > Local Network, then quit and reopen Tingra (or restart `tingra-cli serve`). macOS does not apply the change to a running app.
- **Give sending Macs a fixed host name.** An NDI source's name starts with the host name of the computer that sends it, and a Mac with no fixed host name may take one from whatever network it joins. When the name changes, Tingra sees a new source, and a layer that showed the old one waits until you pick the source again in the layer's Input popup. To fix a Mac's host name, run this on the sending Mac, with the name you want:

  ```bash
  sudo scutil --set HostName STUDIO-MAC
  ```

## Build from source

You need Xcode 27.2 or later and Tingra's plug-in SDK.

1. Until the SDK is published, build a development copy in a Tingra checkout beside this one:

   ```bash
   ../tingra/scripts/release-sdk.sh --build-only
   ```

2. Copy it into this repo (the copy is git-ignored):

   ```bash
   scripts/use-local-sdk.sh
   ```

3. Build, test, and install:

   ```bash
   xcodebuild test -project NetworkVideo.xcodeproj -scheme NetworkVideo -destination 'platform=macOS,arch=arm64'
   ```

   ```bash
   scripts/install.sh
   ```

The repo carries NDI's public headers in `NDI/include` under the MIT license stated in each, and nothing else from NDI's SDK. NDI's documentation is at [docs.ndi.video](https://docs.ndi.video).

## License

MIT for this repo's code, plus the terms of NDI's SDK license that apply to any distribution. See [LICENSE](LICENSE).
