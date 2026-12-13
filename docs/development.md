# Development guide

The [README](../README.md) is the end-user guide. This document covers building and installing from source. The [testing guide](testing.md) defines application acceptance.

## Environment

Use macOS with Xcode 27.2 and the tvOS SDK. Regression checks also require Python 3 and the Swift tools. Run the commands below from the repository root.

Open `LyngView.xcodeproj` and select the **LyngView** scheme. The target supports tvOS 17.0 and later. The [Checks workflow](../.github/workflows/checks.yml) selects Xcode 27.2 on GitHub’s `xcode-27` runner. Xcode 26.2 cannot resolve the SwiftUI `ScrollView` initializer in the Information panel.

## Simulator build

```sh
scripts/build.sh
```

The script builds Debug for a generic tvOS Simulator destination, without signing, booting a simulator, or selecting a device UUID. Output is written to `.build/`.

For isolated UI QA, use the [safe simulator entrypoint](../Tests/README.md#safe-qa-entrypoint) after building:

```sh
python3 -B Tests/simulator_qa.py --simulator '<UUID of the selected tvOS simulator>'
```

It owns the loopback fixture, forces the process-only host override and cleans up the app on exit. Pass `--probe information`, `--probe focus`, or `--probe seek` for native checks; see the linked guide for counts, layouts and no-seek coverage. The manual installation/launch below instead uses the app's configured host and is not the isolated QA path.

## Simulator installation

After building, select an available tvOS simulator:

```sh
xcrun simctl list devices available
export SIMULATOR_ID='<UUID of the selected tvOS simulator>'
```

If the selected simulator is shut down, boot it:

```sh
xcrun simctl boot "$SIMULATOR_ID"
```

Then wait for startup, install the app, and launch it:

```sh
xcrun simctl bootstatus "$SIMULATOR_ID" -b
xcrun simctl install "$SIMULATOR_ID" \
  .build/Build/Products/Debug-appletvsimulator/LyngView.app
xcrun simctl launch "$SIMULATOR_ID" com.lyngview.app
```

For native simulator interaction use the safe QA entrypoint and `agent-device` as described above.

## Apple TV installation

For an authorized physical installation use `scripts/install-device.sh --device '<exact Apple TV name>'`. Add `--dry-run` to check selection without installing. The Release installer uses the configured Xcode team and reports provisioning expiry. If the device is missing, pair it in Xcode first. AirPlay discovery alone is not sufficient.

1. Ensure the Mac and Apple TV can access the same local network. Pair Apple TV with Xcode and select it as the destination for the **LyngView** scheme.
2. Sign in to Xcode with your Apple Developer account. In the repository root, create `Signing.local.xcconfig` with one line: `DEVELOPMENT_TEAM = YOUR_TEAM_ID`, substituting your team ID. Both Debug and Release load this ignored file through `Signing.xcconfig`. Check **Signing & Capabilities** before installing. Simulator builds do not need a team.
3. Use **Run** in Xcode to launch the app. `scripts/build.sh` builds only the simulator version.
4. Follow the [first-connection instructions](../README.md#first-connection). Unlike iOS, tvOS does not implement [Local Network Privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).

Local installation does not verify App Store distribution.

## Regressions and CI

```sh
python3 Tests/run.py
```

[Tests/README.md](../Tests/README.md) describes coverage, fixtures, and limitations. The runner uses local servers and compiles the actual model, client, and store sources; it does not test SwiftUI. The project has no Xcode test target or scheme TestAction: `swift test` and `xcodebuild test` are not configured.

### Local push checks

Run `scripts/install-hooks.sh` once per clone. The installer refuses to replace an existing hook or custom hooks directory. For each distinct branch tip being pushed, the hook runs whitespace checks, regressions and the simulator build against the exact Git tree in temporary storage, then removes that copy. Branch deletions and tag updates do not trigger builds. A failed check blocks the push; the success line identifies the verified commit. To uninstall, remove only the symlink created by the installer.

### GitHub checks and branch protection

The [Checks workflow](../.github/workflows/checks.yml) runs on pushes to `main`, pull requests targeting `main`, and manual dispatch. The local hook cannot enforce checks on other clones or GitHub merges.

The [main ruleset](../.github/main-ruleset.json) is an import file, not active protection. After **Regressions and tvOS build** has passed and the repository plan supports rulesets, open **Settings → Rules → Rulesets → New ruleset → Import a ruleset**. Import the JSON once, confirm the target is `main` and the check provider is GitHub Actions, then save it as **Active**. Verify the rule under **Branches**. It requires an up-to-date pull request, resolved conversations and a passing check, but no second reviewer. It also blocks force pushes and deletion.

## Local network

- The TDAI-2210 player uses HTTP on port 8080. `setData` is a GET write with side effects and requires `roles=activate`. TCP status on port 84 is read-only.
- `Info.plist` permits LAN HTTP through `NSAllowsLocalNetworking`, without globally disabling ATS.

The confirmed control protocol uses GET even for non-idempotent operations. The app rejects redirects and never schedules a second write after a lost response. This is not an exactly-once guarantee: [Apple QA1941](https://developer.apple.com/library/archive/qa/qa1941/_index.html) describes transport retries of GET. Check the reported playback state before manually repeating a command.
