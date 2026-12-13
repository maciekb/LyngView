# Contributing to LyngView

For security concerns, follow [SECURITY.md](SECURITY.md) instead of filing a bug report.

## Report a bug

Include the LyngView commit or version, tvOS version, playback source, language, and whether you used a simulator or physical Apple TV. For hardware observations, include the amplifier model and firmware. Describe the starting state, exact Siri Remote actions, expected result and actual result.

Use synthetic examples. Remove personal data, device identifiers, local paths, network addresses and listening history from screenshots and logs. A screenshot of the loopback fixture is preferable to a photo of a live system.

## Prepare a change

1. Start a focused branch from `main`. For a feature that changes what the app can do to hardware, discuss its scope before implementing it.
2. Follow the [development guide](docs/development.md). Keep your Apple team ID in `Signing.local.xcconfig`. Simulator builds do not need signing credentials.
3. Keep network and decoding work outside SwiftUI views. Update observable playback state on the main actor. Add new app source files to the LyngView target in Xcode.
4. Update English and Polish resources together, including format arguments. For user-facing changes, update both [English](README.md) and [Polish](README.pl.md) instructions.
5. Cover behavior changes with deterministic regressions where possible. Prefer synthetic fixtures over recordings from a real amplifier.

## Verify before opening a pull request

On macOS with Xcode, the tvOS SDK and Python 3, run from the project root:

```sh
python3 Tests/run.py
scripts/build.sh
```

Install Node.js for the simulator probe checks. The regression servers need free loopback ports 8080 and 18484. These checks do not need an amplifier. For automatic verification of the committed tree before pushing, run `scripts/install-hooks.sh` once per clone.

For focus or display changes, use the [isolated simulator entrypoint](Tests/README.md#safe-qa-entrypoint). Check both languages, long titles, missing artwork and navigation back to the original control. A normal app launch may contact a saved amplifier. Only use real hardware with its owner’s explicit agreement on the actions and restoration steps. See [acceptance criteria](docs/testing.md).

## Submit for review

Open a pull request against `main`. Explain the user-visible change, how to reproduce it, the checks you ran and what remains unverified. Separate simulator results from physical TV or amplifier observations. Use English for the description and any shared screenshots. Do not attach raw diagnostic bundles or signing material.

Review the [MIT license](LICENSE) and only submit work you have the right to contribute under those terms.
