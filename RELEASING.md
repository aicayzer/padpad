# Releasing

PadPad starts at 1.0.0. Subsequent public releases increment the patch version unless a format or installation change has been agreed. TestFlight candidates for the same planned public release keep the same version and receive a new build number. `project.yml` owns product identity, icons, version, and build configuration. Regenerate and commit the Xcode project, shared scheme, generated plist, and entitlements whenever it changes.

## Versions, candidates, and publication

- **Version:** the planned App Store release, such as `1.1.8`. Keep it unchanged while testing candidates. It is normal for the App Store to remain on an earlier version, and not every TestFlight version needs to reach the App Store. Do not renumber or reuse an already published version to fill gaps.
- **Build:** Xcode Cloud assigns a strictly increasing number to every run. For example, `1.1.8 (24)`, `1.1.8 (25)`, and `1.1.8 (26)` are different candidates for one release. Failed runs may leave gaps. Never reset the Cloud counter or infer the next number from a Git tag.
- **Candidate tag:** use immutable `vMAJOR.MINOR.PATCH-beta.N` tags, starting at `1` and increasing for each candidate of that version. The suffix identifies the source candidate, not the Cloud build number, and does not enter the app's version string. Legacy `vMAJOR.MINOR.PATCH` tags remain supported. Never move an existing tag to a new commit.
- **Acceptance:** confirm the Cloud commit and build number, processing, internal group assignment, and TestFlight installation. The owner tests the candidate before authorizing App Store submission. Submit that exact accepted build; do not rebuild it merely to publish it. Apple describes this in [Distributing your app for beta testing and releases](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases).
- **GitHub Releases:** create a prerelease on the candidate tag with its version, actual build number, and testing notes. When that exact build is publicly available on the App Store, promote its GitHub release to a stable release titled `PadPad MAJOR.MINOR.PATCH` and mark it Latest. Keep its tag unchanged, including any beta suffix. Older candidates remain prereleases. Do not create a new distribution tag just to update GitHub metadata.

Xcode Cloud builds every tag that begins with `v`, so each candidate tag makes one archive for internal testing. Validate each tag before pushing it. Source changes require a reviewed, green pull request; a GitHub prerelease is not evidence of TestFlight availability or public App Store publication.

Xcode may rewrite shared schemes when opening the project. Keep the committed XcodeGen output as the source of truth. The ignored `Pad.xcodeproj/xcshareddata/xcodecloud/` directory contains local Cloud association identifiers; it is not unfinished app code or the server-side workflow configuration.

## Verification

Use a dedicated development Mac running macOS 27 and Xcode 27 for builds and interactive checks. Never replace or quit an installed app to test a development build. `scripts/build_and_run.sh` builds the isolated Debug product and refuses to replace it while running; `--build-only` skips opening it.

CI uses GitHub-hosted `xcode-27` runners, never persistent personal runners. It runs on pull requests, choosing its lanes by what changed, and when started by hand (`gh workflow run CI --ref main`), which runs every lane. Pushes to `main` run no CI, so a candidate's commit on `main` gets a manual run first. [DEVELOPMENT.md](DEVELOPMENT.md) lists the lanes and test plans. Window suites use `PAD_WINDOW_TESTS=1`; with xcodebuild, pass `TEST_RUNNER_PAD_WINDOW_TESTS=1`. Leave it unset on an occupied desktop.

The shared `Pad UI Tests` scheme exercises real keyboard and window interactions in an isolated desktop session. It uses launch-argument preferences to discard disposable scratch text, and keeps screenshots only from failing tests. Run it separately from all other GUI tests; it requires macOS UI testing permission. An in-process panel test does not establish that macOS accepted a foreground activation request.

## Signing

`scripts/render-local-signing.sh` writes the ignored `Config/Local.xcconfig` from variables that your credential manager supplies. Never edit or commit that file. Rerun the script, then `xcodegen generate`, whenever the signing setup changes.

| Variable | Use |
| --- | --- |
| `APPLE_DEVELOPMENT_TEAM` | Required. The signing team. |
| `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY` | The App Store Connect team API key, for provisioning and upload. Use the existing key; don't create another. |
| `PAD_SIGNING_KEYCHAIN`, `PAD_KEYCHAIN_PASSWORD` | Optional. A dedicated keychain for signing over SSH. |
| `APPLE_PROVISIONING_PROFILE`, `APPLE_DISTRIBUTION_IDENTITY`, `APPLE_INSTALLER_IDENTITY` | Archives only. The installed App Store profile, and certificate names if they differ from Apple Distribution and 3rd Party Mac Developer Installer. |

- **On a Mac that you're signed in to,** builds sign from the login keychain. Pass the API key to `xcodebuild` with `-allowProvisioningUpdates`, `-authenticationKeyPath`, `-authenticationKeyID`, and `-authenticationKeyIssuerID`, so that Xcode creates or renews the certificate there.
- **Over SSH,** the login keychain is locked, so name a dedicated keychain. The script unlocks the keychain and selects it with `OTHER_CODE_SIGN_FLAGS`. The keychain locks again in each new session, so build in the same credential-manager session. Keep the keychain in the user keychain search list, so that export finds its certificates. If the named keychain doesn't exist on the Mac, builds use the login keychain.

## Candidate steps

1. Open a pull request that sets `MARKETING_VERSION` in `project.yml` to the planned version, regenerates the project with `xcodegen generate`, and changes nothing else in the generated files. Merge it once CI passes.
2. Run CI on `main` by hand (`gh workflow run CI --ref main`) and wait until it passes on the merged commit.
3. Validate the tag with `scripts/validate-release.sh vX.Y.Z-beta.N`, then push it on that commit. Xcode Cloud archives it and sends the build to TestFlight.
4. In App Store Connect, confirm that the build of that version and number finished processing (`VALID`), is in the internal group, and is ready for internal testing, then hand the version and build number over for TestFlight acceptance.
5. Create the GitHub prerelease on the tag, as described above.

## Manual archive and upload

Use this only when Xcode Cloud can't build a candidate. Cloud owns the build counter, so a manual build needs a number above every build Cloud has made, and Cloud's **Next Build Number** must then be set above it.

1. Archive with an unused build number:

   ```sh
   scripts/archive-testflight.sh BUILD_NUMBER
   ```

   The script renders distribution signing, archives, and exports a package to `build/TestFlight-BUILD_NUMBER/Export`. It refuses an existing output directory, checks that every file in the app is readable by all users, and keeps logs and signing options private. It never uploads. Afterward, rerun `scripts/render-local-signing.sh` without `--distribution` to return to development signing.
2. Upload the package, as described in the next section.
3. Wait for App Store Connect to process the build, answer any compliance questions, and add the build to the internal group.

An uploaded build isn't done until the internal tester can install it. App Store publication and external beta review are separate steps.

## Upload with the API key

Upload only after the final commit, verification, and archive, because this command uploads immediately:

```sh
python3 scripts/upload-testflight.py build/TestFlight-BUILD_NUMBER/Export/PadPad.pkg --wait
```

Use the exported package's actual filename. The script uses the `altool` that comes with Xcode, writes the key to a private temporary file that it removes, never prints the key or token, and strips `PAD_`, `ASC_`, `APPLE_`, and `INFISICAL_` variables from the uploader's environment. If the command fails or disconnects, check App Store Connect and the delivery log before you retry: an unclear response doesn't mean that the upload failed.

After processing, confirm the app, version, build number, internal group, invitation, and TestFlight installation. Keep the key's source and account identifiers in private notes, not in this repository.

## Xcode Cloud

The Cloud product builds the committed project with one workflow, **Release**:

- **Start conditions:** a tag change, or a manual start, for tags that begin with `v`. It has no branch, pull request, or scheduled start, so only a pushed candidate tag makes a build.
- **Environment:** the workflow sets `APPLE_DEVELOPMENT_TEAM`; the value stays in the workflow, not in this repository. Use **Latest Release** for Xcode and macOS, because a pinned version stops working when Apple retires its image.
- **Action:** a clean **macOS Archive** of the shared **Pad** scheme, distributed as eligible for TestFlight and the App Store. Its builds go to the internal TestFlight group. Nothing is submitted for App Store review.
- **Build numbers:** Cloud's counter (**Xcode Cloud → Settings → Build Number**) numbers every run. It must stay above every build ever uploaded, manual ones included. Never reset it.

If a run fails within seconds and shows no actions, the run page in App Store Connect names the cause, which the API doesn't report. Changing the workflow is done in App Store Connect; [Apple's workflow reference](https://developer.apple.com/documentation/xcode/xcode-cloud-workflow-reference) describes each setting.

`ci_scripts/ci_post_clone.sh` uses Cloud's `CI_BUILD_NUMBER` with `agvtool`. Its ignored `Config/Cloud.xcconfig` explicitly enables automatic signing, sets the team from the workflow's `APPLE_DEVELOPMENT_TEAM`, and clears the app-only manual provisioning profile. The app's Release `CODE_SIGN_STYLE` references `PAD_DISTRIBUTION_SIGNING_STYLE`, which the hook also sets to Automatic. No private local keychain, certificate export, provisioning profile, or credential-manager environment is needed in Cloud. Apple documents predefined and custom workflow variables in its [environment reference](https://developer.apple.com/documentation/xcode/environment-variable-reference).

The committed project and shared scheme need no XcodeGen installation in Cloud.

For later public releases, update the patch version, regenerate and commit the project, and merge a green PR. For each TestFlight candidate, keep that planned version, merge any fixes through a green PR, and push a new matching candidate tag.

Do not configure Sparkle, notarized direct downloads, a CLI, or a second update pipeline.
