# Tingra Network Video

A plug-in for [Tingra](https://github.com/larryaasen/tingra) that brings video and sound from the local network in as Tingra inputs, and sends Tingra's program back out. It is **NDI® compatible**: every NDI source on your network appears in Tingra's sidebar under **Network**, ready to put on a shot, and your program can be an NDI source that any NDI receiver on the network picks up.

NDI® is a registered trademark of Vizrt NDI AB. Learn about NDI at [ndi.video](https://ndi.video). Tingra Network Video is not affiliated with, sponsored by, or tested by Vizrt NDI AB.

## What it does

- **Finds sources as they come and go.** Each NDI source on the network becomes a `network` input named for the source, with the source's own name first: `STUDIO-MAC (Camera 2)` in other NDI apps is `Camera 2 (STUDIO-MAC)` in Tingra. When a source leaves, its input goes away, and when it comes back, the input returns.
- **Picture and sound together.** Video arrives in the sender's best native format, including 16-bit and HDR, and is converted to Tingra's working format on the GPU. Sound is held back up to 100 ms to stay with its picture.
- **Sound at the right level.** NDI's reference level is 20 dB below full scale, and the plug-in follows it. A sender that sends at full scale instead can be corrected with the input's **Sender Uses Full-Scale Audio** setting, off by default.
- **Lights the source's tally.** While a source is on program in Tingra.app, its own tally light turns red. While it is only on preview, the light turns green. A source on neither has no light.
- **Sends the program.** Add a destination from the **NDI** template, or stream to an `ndi:` URL, and the program goes out as an NDI source with its sound. Tingra shows how many receivers are connected.

## Send the program

The destination's URL names the source. Everything after `ndi:` is the name receivers see, with your Mac's name in front: `ndi:Tingra%20Program` appears as `STUDIO-MAC (Tingra Program)`. Write a space as `%20`. There is no stream key.

From the command line:

```bash
tingra-cli stream --url "ndi:Tingra%20Program" --video-generator bars --audio-generator tone
```

- **Each name can be used once on a Mac.** If another destination or app is already sending under the name, the second one does not start, and its error says to change the name.
- **Tingra does not list its own output.** A source Tingra is sending is left out of that Tingra's Network section, so a shot cannot feed the program back into itself. Other computers, and other apps on the same Mac, still see it.
- **NDI reports no bitrate,** so Tingra shows receivers in its place.
- **`tingra-cli` sends the input's own size.** It does not scale the picture, so `--resolution` has no effect on an `ndi:` destination. Tingra.app sends the program at its program size.

## Send a test source

The plug-in can send a source of its own, so there is always something to test with. In Tingra.app, open Settings, choose **Tingra Network Video** under Plug-in Settings, and turn on **Send a Test Source**. It is off by default.

The source is named `Tingra Test Bars`: 1280x720 color bars at 30 frames per second with a stripe moving across them, so a frozen picture is easy to see, and a 1 kHz tone that reads -20 dBFS in Tingra. It appears in Tingra's own Network section, and every NDI receiver on your network can see it.

- **Tingra remembers the switch.** A test source left on starts again the next time Tingra opens, and stops when Tingra quits.
- **If it does not appear,** another app on your Mac may already be sending under the same name. Tingra's log says so. Quit that app, then turn the switch off and on again.
- **`tingra-cli` never sends it.** The switch belongs to Tingra.app.

## Requirements

- A Tingra newer than 0.2.0, on macOS 15 or later, on Apple silicon. The plug-in is built for Tingra's plug-in kit 0.2, and `tingra-cli plug-ins` shows which kit your Tingra carries.
- **NDI's runtime**, which this plug-in does not include. Install it with Homebrew:

  ```bash
  brew install --cask libndi
  ```

  or download it from [ndi.video](https://ndi.video). The plug-in looks for `libndi.dylib` in the folder named by `NDI_RUNTIME_DIR_V6`, then in `/usr/local/lib`. Without the runtime, it adds no inputs and no output, and reports an error in Tingra's log that says how to install it.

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

The plug-in's own code is MIT licensed: see [LICENSE](LICENSE). Using or redistributing the plug-in is also subject to the terms that NDI's SDK license requires every distribution to carry, which protect NDI's software: see [NDI-TERMS.md](NDI-TERMS.md). Both apply. NDI's runtime, which the plug-in needs and does not include, is NDI's own software under NDI's own license.
