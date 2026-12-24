# Next

- You can now use NDI sources on your local network as Tingra inputs, with live picture and sound.
- NDI sources appear and disappear in Tingra's Network section as they come and go on your network.
- HDR sources are converted to Tingra's standard range picture, so they look right beside other inputs.
- You can now correct a sender that is too loud by turning on its Sender Uses Full-Scale Audio setting.
- If NDI's runtime is not installed, Tingra's log now says so and tells you how to install it.
- If Local Network access is refused, Tingra's log now says so and tells you how to turn it on.
- You can now send Tingra's program, with sound, as an NDI source by adding an NDI destination.
- You can see how many receivers are connected to your NDI output while it streams.
- Tingra leaves its own NDI output out of its Network section, so a shot can't feed the program back.
- An NDI source's own tally light now turns red when it is on program, and green when it is on preview.
- Tingra now shows an NDI source's own name first, then its computer's, so a cut off name still reads.
- You can now send test bars and a tone by turning on Send a Test Source in Tingra's Plug-in Settings.
- The plug-in now needs Tingra's plug-in kit 0.2.0, and an older Tingra now says why it won't load it.
- The license is now plain MIT, and a separate NDI terms file carries every term NDI's SDK license asks for.

- Added the Xcode project, with the plug-in bundle, its unit tests, and NDI's MIT licensed headers.
- Added scripts to copy in the local plug-in SDK, install the bundle into Tingra, and format the code.
- Added README.md, LICENSE, AGENTS.md, and this changelog.
- Added output.started, output.stopped, output.unavailable, and output unsupportedFormat events.
- Added tests for the NDI output, with NDI's sender behind a seam so they need no runtime or network.
- Added tests for tally while an input runs, while it is stopped, when repeated, and after a restart.
- The plug-in now needs a Tingra build whose plug-in kit lets a plug-in declare settings of its own.
- Added testSource.unavailable, and output.tally for when receivers change a sent source's tally.
- Added tests for the test source's picture, tone, and switch, and for a name already in use.
- Added tests for overlapping output starts and stops, sound queue length, and receiver counts.
- The plug-in bundle now carries its license.
- Added a release script, with a rehearsal that needs no credentials and publishes nothing.
- Added a Homebrew cask that installs the plug-in and NDI's runtime together.
