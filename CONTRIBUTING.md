# Contributing

Bug reports, ideas and pull requests are welcome. For anything big, open an issue first so we can agree on the approach.

## Building your own copy
The project is set up for the Rosser Labs developer team, so to run it on your devices, change `DEVELOPMENT_TEAM` and the `com.rosserlabs.pilotlight` identifiers in `project.yml`, then run `xcodegen generate`. Leave those changes out of your pull request. To build and test on a Mac without a developer account, use the ad-hoc commands in the [README](README.md#build).

## Before you send a pull request
- Edit `project.yml`, not the generated Xcode project, and commit both.
- Run the tests: `xcodebuild -scheme Pilotlight -derivedDataPath .build/dd CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual test`. Changes to the Windows agent are also tested on GitHub.
- Keep versions compatible. Machines update at different times: only add optional fields to what's sent, and expect other versions to skip messages they don't know.
- Watch the app's own CPU use. It's open all day. See `LiveView`.
- Keep the look flat and native, without gradients.
- Leave network keys, real host names and addresses out of issues, screenshots and tests.

Contributions are released under the [MIT license](LICENSE).
