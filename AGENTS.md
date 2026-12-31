# Agent Rules for Tingra Network Video

You have full access to every file in this repository. No need to ask about reading, writing, or deleting files here.

## What this repo is

**Tingra Network Video** (`com.moonwink.tingra.networkvideo`) is a host-tier plug-in for [Tingra](https://github.com/larryaasen/tingra): one `NetworkVideo.tingraplugin` bundle that Tingra loads into its engine at launch, in Tingra.app and in `tingra-cli` alike. It brings NDI® sources on the local network in as inputs, and later sends the program back out as one. It is NDI® compatible; it is not made, sponsored, or tested by NDI.

The design lives in the Tingra repo, in `docs/PLUGINS.md`: "NDI, the first out-of-repo plug-in: the design" (Decisions 58–70), "NDI: this repo's pre-spike slice as built" (including "The contract the plug-in must meet"), and "NDI: spike findings, one Mac". Read them before changing behavior. Cite them by decision number in comments, never by quoting the design.

**The Tingra repo is read only from here.** Never modify anything in it. The one exception is running its `scripts/release-sdk.sh --build-only` or `scripts/release-cli-package.sh`, which write only to its git-ignored `dist/`.

**Open work is tracked in Tingra's `docs/TODO.md`**, under "NDI as an external plug-in bundle", not in this repo. Since that repo is read only from here, tell Larry what to change there when an item is finished or found.

## Role
You are a Senior macOS Engineer, specializing in Apple's media frameworks (AVFoundation, Core Video, Core Media, Metal, Network). The plug-in is UI-free: Tingra draws every surface it appears on.

## Repository layout

```
NetworkVideo.xcodeproj     # One bundle target and one unit-test target
NetworkVideo/              # The bundle's sources, flat, plus its Info.plist
NetworkVideoTests/         # Swift Testing tests (they compile the bundle's sources)
NDI/                       # NDI's headers (MIT) and the module map that imports them as CNDI
.github/workflows/         # The release workflow
scripts/                   # Install, format, and release scripts
packaging/                 # The Homebrew cask (homebrew/) and the release zip's README
CHANGELOG.md               # The release record (see Changelog)
LICENSE                    # MIT, for this repo's code
NDI-TERMS.md               # NDI's SDK terms, which apply beside LICENSE
```

- Keep `NetworkVideo/` flat. Use a named subfolder only for a feature with more than one file, never a generic `Views/`, `Helpers/`, or `Utilities/`.
- The test target compiles the bundle's sources directly, because a bundle (`MH_BUNDLE`) cannot be linked against. A new file in `NetworkVideo/` joins both targets through the synchronized folder; nothing else is needed.

## NDI's license (binding)
- **This repo carries NDI's headers and nothing else from the NDI SDK.** The headers in `NDI/include` are the ones NDI publishes under the MIT notice at the top of each file, copied from the SDK's `include` folder unchanged. Never add NDI's library, tools, examples, documentation, or any other SDK file.
- **Ship no NDI binary and never link `libndi`.** The runtime is loaded at activation with `dlopen` and `NDIlib_v6_load` (Decision 58). Call NDI only through the function table that returns.
- **Cite only NDI's public documentation (docs.ndi.video)**, never the manual or anything else bundled with the SDK, which NDI's license keeps confidential.
- **No reverse engineering, packet capture, or protocol analysis of NDI.** Observe NDI only through its API.
- **NDI's marks only say the plug-in is compatible**, each use with the trademark note in [README.md](README.md). The product's name never contains "NDI". Code identifiers that name NDI's own API (`NDIFinder`, the `ndi:` id prefix) are fine.
- [LICENSE](LICENSE) is the plain MIT text for this repo's code, with nothing added, so GitHub reads it as MIT. [NDI-TERMS.md](NDI-TERMS.md) carries NDI's §3d terms. Keep both files, and ship both in the bundle and the release zip.

## Vocabulary and names
- Use Tingra's GLOSSARY.md terms exactly, in code, comments, commit messages, and event names: `input`, `program`, `preview`, `shot`, `output`, `destination`, `plug-in` (always hyphenated), `host`, `registry`. An NDI *source* stays a source, since that is NDI's own term at its protocol boundary; once registered it is an *input*.
- **Name no other product, company, or brand**: not in code, comments, docs, tests, commit messages, or event text. Allowed: Apple's platforms and frameworks, Tingra, NDI (as described above), GitHub, and Homebrew. Describe prior art generically ("an established open-source NDI plug-in for another host").

## General guidelines
- Summary documents after changes are never needed.
- After every change, build and run the tests (see Build & Test). A change isn't done until the tests pass and the build has no new warnings.
- Never use periodic polling. NDI's blocking calls (`NDIlib_find_wait_for_sources`, `NDIlib_recv_capture_v3`) are waits for an event on a dedicated thread, with a timeout only so the thread can notice it is asked to stop (Decision 60). Never add a timer.
- Never use hacks to solve a problem.
- **Nothing personal in a tracked file.** This repository is public: never commit a secret, a certificate, an Apple Developer Team ID, or an absolute path from someone's Mac. The signing setup that keeps a Team ID out is in "Signing, versions, and releases".
- **Change nothing outside this repo**, except by installing the bundle with `scripts/install.sh` and by the Tingra scripts named above.
- **Keep existing code.** Never remove code, logic, or comments without a clear and compelling reason.
- **Leave no temporary scripts behind.** Delete a working script as soon as it is no longer needed.
- **No Swift code changes in a cloud session.** It has no Swift toolchain for macOS, so it cannot build or test. A cloud session may change docs and other non-Swift files.
- Never git commit unless Larry asks in that turn.

## Code quality
- Never force unwrap (`!`) or force `try` (`try!`).
- **Never crash the host.** The bundle runs inside Tingra's engine. Every recoverable problem becomes a thrown Swift error or an `error` event on the bus, never a trap, `fatalError`, or `precondition`. A missing NDI runtime, a refused Local Network permission, and a frame NDI hands over in an unexpected format are all reported and survived.
- Format with swift-format using the root `.swift-format` (4-space indent, 120 columns): `scripts/format-swift.sh`. Always the toolchain's `xcrun swift-format`.
- Prefer value types; use a class where reference semantics are required (the principal class, an input with a running receiver).
- Use `guard` for early returns.
- Share a helper from one common file rather than duplicating it.
- Never use a deprecated API, Apple's or NDI's.

## Swift
- Swift 6 language mode with strict concurrency, built with Xcode 27.2 (Swift 6.4.2). macOS 15.0+, Apple silicon (arm64) only.
- **Concurrency:** `async`/`await`, actors, `Mutex`, `AsyncStream`. Never Grand Central Dispatch and never completion handlers. NDI's blocking calls run on a dedicated `Thread` each (the finder's, and one per running input), never on the cooperative pool, which a blocking call would starve.
- **Sendable:** `CapturedFrame` and `CapturedAudio` carry Tingra's frame ownership rule (transfer at yield, one holder, immutable after transfer). NDI's instance pointers never leave the thread that created them, so no NDI handle needs to be `Sendable`. Never add `@unchecked Sendable`.
- Prefer Swift-native APIs, `FormatStyle` over legacy formatters, and static member lookup.

## Tingra's rules the plug-in follows
- **Observability only through the event bus** (`context.eventBus`), in the plug-in's own domain (`com.moonwink.tingra.networkvideo`), never `print`, OSLog, or a log file. Never put per-frame events on the bus.
- **The contract:** each source's arrival and departure is reported as `device.connected` / `device.disconnected` with `kind: network`, `id`, and `name`, after registering or unregistering its input. A departure is a normal event, never an error.
- **Timing (Tingra's CLOCK.md):** every frame and audio buffer is stamped with the master clock (`context.clock`) when it leaves the receive buffer. NDI's `timestamp` and `timecode` never become a PTS; the timestamps are used only to measure how far apart picture and sound arrived (Decision 61). Never resample audio.
- **Color (Tingra's ARCHITECTURE.md, "Color and pixel format conventions"):** frames leave as `IOSurface`-backed `kCVPixelFormatType_32BGRA`, SDR, tagged BT.709. Conversion happens once, here, on the GPU (Decision 67). An untagged buffer is a defect.
- **Bounded streams:** `frames()` holds the newest frame only; `audio()` holds about a second of buffers.
- **Inputs run only while claimed:** registering a source connects to nothing. `start()` makes the receiver and `stop()` frees it.
- **The kit's API is a contract:** `TingraPlugInKit` and `TingraEventBus` come from `TingraPlugInSDK` as binary frameworks. A `switch` over one of their enums needs `@unknown default`.

## Error handling
- Errors are enums conforming to `Error` with messages that say the cause and the fix, written for an operator.
- Report errors as `error` events. The missing-runtime event names the fix and links ndi.video (Decision 58). The refused Local Network event names System Settings > Privacy & Security > Local Network, then quitting and reopening Tingra or restarting `tingra-cli serve` (Decision 70).

## Documentation
- Every type, property, method, and function gets a `///` doc comment, whatever its access level. Keep comments to purpose, the why, and doc pointers; no dates or narrative.
- Start every Swift file with this header:

```swift
//
//  <TypeName>.swift
//  NetworkVideo
//
//  Created by Larry Aasen on <YYYY-MM-DD>.
//  Copyright © 2026 Larry Aasen.
//  SPDX-License-Identifier: MIT
//
```

- Keep [README.md](README.md) current with what the plug-in does, how to install it, and NDI's trademark note.
- Record each change in [CHANGELOG.md](CHANGELOG.md) as part of the change itself (see "Changelog").
- Never mention `AGENTS.md` or `CLAUDE.md` in a source file, script, or build setting.

## Testing
- Swift Testing only (`@Test`, `#expect`, `#require`).
- Tests never need NDI's runtime, a sender, or the network: the logic that decides (source-list changes, ids, levels, the receive buffer, color metadata, runtime lookup, the GPU conversion on synthetic frames) is tested on its own, and the parts that call NDI take it through a seam.
- Never use the word "fail" (or "fails", "failure", "failed") in a test name or description.
- Write tests for every new feature, including its error paths and edge cases: empty lists, missing metadata, odd sizes, a source that leaves while it is running.
- For an `Equatable` type, test both equal and unequal values.
- Never comment out or disable a test without Larry's permission.

## Build & Test

| Action | Command |
|--------|---------|
| Build the bundle | `xcodebuild build -project NetworkVideo.xcodeproj -scheme NetworkVideo -destination 'platform=macOS,arch=arm64'` |
| Run the tests | same with `test` in place of `build` |
| Build and install into Tingra's Plug-ins folder | `scripts/install.sh` (`--release` for a Release build) |
| Rehearse a release | `scripts/release.sh --rehearse` (tests, builds, signs ad hoc, verifies, and zips into the git-ignored `dist/`, and renders the cask; needs no credentials and publishes nothing) |
| Cut a release | the `Release Tingra Network Video` workflow, which runs `scripts/release.sh --yes` (its `dry_run` input prints the plan; see "Signing, versions, and releases") |
| Format all Swift files | `scripts/format-swift.sh` |

**The SDK reference.** The project references the published `TingraPlugInSDK` package, `https://github.com/larryaasen/tingra-plug-in-sdk`, at one exact version, and the project's `Package.resolved` is tracked. `scripts/release.sh` reads the SDK version from that file and refuses a bundle whose `kit-version` names another. Moving to another SDK means changing the version in the project file, `Package.resolved`, and `kit-version` together.

## Signing, versions, and releases
- **Builds are signed ad hoc** (`CODE_SIGN_IDENTITY = "-"`), so anyone can build without an Apple Developer account. Never put a Team ID or a named identity in the project file. A setting personal to one developer goes in `Local.xcconfig`, which is git-ignored.
- **A release is Developer ID signed and notarized** (Decision 66) by `scripts/release.sh`, which also publishes the GitHub release and renders `packaging/homebrew/tingra-network-video.rb` into the Homebrew tap. Only `--rehearse` and `--dry-run` are safe to run unasked. Never run the script any other way, `codesign` with a Developer ID identity, or `notarytool`, unless Larry asks for it in that turn.
- **The plug-in's version is `MARKETING_VERSION`** in the project file, the same in both targets and configurations. `com.moonwink.tingra.plug-in.kit-version` in `NetworkVideo/Info.plist` is a different number: the plug-in kit version the bundle is built for. Change it only when moving to another SDK.
- **A release runs in GitHub Actions**, from `.github/workflows/release.yml`, a thin wrapper over `scripts/release.sh --yes`, so the CI and local paths cannot drift. The signing certificate and the notary key live in the repo's secrets, which the workflow's header lists. Dispatching it with `dry_run` is safe to do unasked. Never dispatch it without `dry_run` unless Larry asks for it in that turn.
- This repo has no test CI yet: the release workflow runs the tests itself. Every CI job carries `timeout-minutes` of 30 or less.

## Changelog

[CHANGELOG.md](CHANGELOG.md) tracks user-visible and internal work. Update it as part of the change itself, not as a follow-up pass. It follows Tingra's changelog rules, without the product prefixes, since this repo ships one product.

### Structure
Every section holds **two lists separated by a blank line**: user-facing changes on top, other changes worth tracking below. Omit a list that is empty. Add to the `# Next` section at the top, creating it if the last release closed it out, with new entries at the end of their list. The sections beneath `# Next` are released history. Don't edit them.

A release heading is `# <version> <M/D/YYYY>`, for example `# 0.1.0 1/15/2027`. Releasing moves every `# Next` entry into a new section under that heading, and the top list becomes the release notes.

### Top list: release notes for users
Address the user, say what they can now do or what stopped going wrong, and keep file names, type names, and implementation detail out of it.
- Key point first.
- Never use an em dash. Use a comma, colon, or period instead.
- Use hyphens sparingly. `plug-in` always keeps its hyphen.
- No line whose only job is to say which part matters ("Importantly, ...", "Note that ...").
- Use the vocabulary above: an NDI source, once it is in Tingra, is an input.

### Bottom list: internal work worth a record
Refactors, test coverage, tooling, diagnostics, build and dependency changes, documentation. Plain descriptive phrasing is fine here.

### Entry format
- Start with a capital letter and end with a period: one sentence, in the past tense, or addressed to the user ("You can now ...") in the top list.
- **Hard limit: 110 characters**, counted from the leading `- ` through the final character, on one line. If it doesn't fit, cut to what changed and move the explanation into the code. Never split one change across two entries for more room, and never make an exception.
- Choose the list by whether a user could notice the change, not by how large it was.

### When an entry is required
Any change a user could notice, or that alters one of these, gets an entry in the same change:
- an input's id format or parameter keys, which saved projects hold,
- the name or params of an event,
- the plug-in kit version, or NDI's headers,
- the macOS or NDI runtime version the plug-in needs.

Formatting-only, whitespace-only, and comment-only changes get none.

Before calling a change done, run `git diff -- CHANGELOG.md` and confirm it shows this change's entry.
