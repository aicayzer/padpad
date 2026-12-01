# Development

PadPad is a native SwiftUI/AppKit app with an offline InkKit editor for Markdown and RTF. RTF files convert through the `InkKitRTF` Swift package from the InkKit repository, at the same version as the bundled `@withmarfa/inkkit` package. Read [AGENTS.md](AGENTS.md) for architecture and contribution conventions, and [RELEASING.md](RELEASING.md) for distribution.

## Requirements

- macOS 27 and Xcode 27
- XcodeGen
- Node.js and pnpm

## Packages

- `InkKitRTF` converts RTF. Keep it at the same version as `@withmarfa/inkkit` in `editor/package.json`.
- `Marfa` is the `marfa-swift` package that saves notes to a Marfa and keeps drafts there. It is pinned to an exact version in `project.yml`, because the package speaks one Marfa contract, and PadPad and a server on another contract show a message asking for an update until one of them updates. Its core ships for Apple silicon only, so the app excludes `x86_64`.

To adopt a new version of either package, change its pin in `project.yml`, run `xcodegen generate`, and commit `project.yml`, the generated project and `Pad.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` together.

## Build

The committed Xcode project is generated from `project.yml`. After changing project configuration, regenerate it with:

```sh
xcodegen generate
```

Open `Pad.xcodeproj` and select the shared **Pad** scheme. Debug builds use **PadPad Dev**, with separate preferences and identity. The app build installs and bundles the editor through its build script.

Signing configuration is local and ignored, so a fresh clone or isolated source copy does not include it. Before running the app or native tests, use the repository's credential-manager mapping to run `scripts/render-local-signing.sh`. Use the existing Apple Development identity, rather than ad-hoc signing, for interactive development checks; changing an untrusted build can trigger another macOS approval prompt.

When the development identity lives in a dedicated signing keychain, unlock that existing keychain within the build/test session through the mapped credentials and explicitly select it with `OTHER_CODE_SIGN_FLAGS`. Follow the private keychain handling in `scripts/archive-testflight.sh`; never print the injected password or change the machine's security policy to make a test launch work.

Do not commit credentials, signing identities, or personal paths.

## Verification

Run editor checks in `editor/`:

```sh
pnpm install --frozen-lockfile
pnpm typecheck
pnpm test
pnpm build
```

Build and test natively through the shared schemes. Each scheme carries test plans in `TestPlans/`, generated into the project from `project.yml`, with a per-test time allowance so a hung test fails instead of stalling a run.

| Scheme | Plan | Covers |
| --- | --- | --- |
| Pad | Native | Unit suites, plus the suites that open windows when `PAD_WINDOW_TESTS=1` |
| Pad UI Tests | UIEditor | Editing, formatting, clipboard, tables, find and RTF files (`MarkdownUITests`) |
| Pad UI Tests | UIShell | Quick pad lifecycle, rename, save, Dock and menu bar access (`PadUITests`) |
| Pad UI Tests | UISettings | Onboarding, Settings, toolbar, the global shortcut over Finder and the test identity |

```sh
xcodebuild -project Pad.xcodeproj -scheme Pad -testPlan Native -destination 'platform=macOS' \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
```

The Marfa suites in `Tests/MarfaTests.swift`, `Tests/MarfaRecoveryTests.swift` and `Tests/MarfaInterleavingTests.swift` use the `marfa-swift` package's fake working copy and in-memory keychain, so they need no server and run in the Native plan. `MarfaServerTests` is the one exception, described below.

### Waiting in unit tests

A unit test never sleeps for a fixed time. To wait for something to happen, such as the editor becoming ready or a save finishing, call `waitUntil` from `Tests/Waiting.swift` with the condition. It returns as soon as the condition holds and fails the test at its deadline. To let AppKit and SwiftUI catch up with a change that has no observable result, call `settleRunLoop()`. To show that something did not happen, first wait for a signal that the work which could have caused it has finished, such as `!document.isBusy` or a script round trip through `finishPendingPageMessages()`, and then assert the absence.

### Marfa server test

`MarfaServerTests` runs the quick pad against a real Marfa server through the real working copy, with Save to set to Marfa and Drafts set to Feed: it creates a pad in the feed, updates it, saves it to the library, reads it back, then queues an edit while the server is out of reach and drains it when the server returns. It reports as skipped unless the test process has a server address and an API key:

- `TEST_RUNNER_MARFA_API_URL` is the server's address.
- `TEST_RUNNER_MARFA_API_KEY` is an API key for it that can write `core.note`.

The test writes items on that server, tagged `pad-test-` and a random suffix, and deletes them at the end. Point it only at a throwaway test server, never at a Marfa that holds anyone's work. It uses no keychain.

```sh
TEST_RUNNER_MARFA_API_URL=https://marfa.example.test TEST_RUNNER_MARFA_API_KEY=... \
  xcodebuild -project Pad.xcodeproj -scheme Pad -testPlan Native -destination 'platform=macOS' \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO -only-testing:PadTests/MarfaServerTests test
```

### Running against a test server

The app uses `MARFA_API_URL` and `MARFA_API_KEY` from its environment in place of a sign-in, and then never reads or writes the keychain. Launch a Debug build with both set, then choose Marfa in Files settings and enter the same address; Continue uses the key. Point it only at a throwaway test server.

```sh
MARFA_API_URL=https://marfa.example.test MARFA_API_KEY=... \
  "<derived data>/Build/Products/Debug/PadPad Dev.app/Contents/MacOS/PadPad Dev"
```

### Window and UI tests

Window tests and UI tests take over the keyboard, mouse and windows of the session they run in, so run them only in an isolated GUI session on a machine you are not using. Each refuses to run unless the session declares itself isolated:

- `TEST_RUNNER_PAD_WINDOW_TESTS=1` enables the unit suites that open windows. Without it they report as skipped.
- `TEST_RUNNER_PAD_UI_TESTS=1` is required by every UI test. Without it they fail at once with an explanation.

```sh
TEST_RUNNER_PAD_UI_TESTS=1 xcodebuild -project Pad.xcodeproj -scheme 'Pad UI Tests' -testPlan UIEditor \
  -destination 'platform=macOS' -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- test
```

UI tests launch the Debug build, `PadPad Dev` (`me.cyzr.pad.dev`), with its own preferences, shortcut and icon, and a test confirms this identity. UI tests launch the app with macOS inline predictions off (`UITests/UITestSupport.swift`), because the prediction panel consumes synthesized key events and can duplicate a typed character. Use disposable files, never personal documents.

XCTest waits about ten seconds for an application it did not launch, such as Finder, each time a test sends it a key that the application does not receive; the first event after a SwiftUI menu opens costs about the same. A global shortcut is consumed by the hotkey system, and a plain key goes to the quick pad's key panel while it is visible, so XCTest waits for Finder to idle after each. No setting removes the wait, so keep global-shortcut presses to the ones a test must prove. Sending a key to PadPad instead activates it, which breaks tests that check Finder stays in front. Posting `CGEvent` keys would avoid the wait, but needs Accessibility access that the test runner lacks.

Screenshots attach with `deleteOnSuccess`, so a passing run keeps no images.

### Continuous integration

Workflow `CI` runs on pull requests, on every push to `main`, and when started by hand (`gh workflow run CI --ref main`). On a pull request it picks its lanes by what changed, a superseded run is cancelled, and a draft runs the fast lanes only. A push to `main` and a manual run keep every lane, add the Release build, and are never cancelled. The required check is **CI result**, which passes when every lane passed or was skipped.

A ready pull request that reaches the app uses three macOS runners (App and the two UI jobs), because the account runs at most five macOS jobs at once across all pull requests.

| Lane | Runs when | What it does |
| --- | --- | --- |
| Changes | Always | `scripts/ci-scope.mjs` lists the changed paths and picks the lanes below. A path no rule names runs every lane, and so does a change to the workflow or the script. |
| Editor | `editor/` changed | Typecheck, test and build the editor on Linux. |
| Scripts | `scripts/`, `ci_scripts/` or `project.yml` changed | Syntax of the release and signing scripts, and the release tag rules, on Linux. |
| App | Anything that can change the app or the unit tests | Generated-project check, and the Native plan with window suites. |
| ui (UIEditor), ui (UISettings UIShell) | Anything that can change what the UI tests drive, and the pull request is not a draft | Two jobs in parallel. Each builds once, then runs its plans in turn. |
| Release | Pushes to `main` and manual runs | A Release build. Optimizing the Marfa package's generated types makes it the slowest lane, so pull requests leave it out. |

What each kind of change runs:

| Change | Lanes |
| --- | --- |
| Prose, `Design/`, `marfa/`, repository metadata | None |
| `Tests/` (unit tests, helpers, fixtures), `TestPlans/Native.xctestplan` | App |
| A new or removed unit test file, with its lines in the generated project | App |
| `scripts/`, `ci_scripts/` | Scripts |
| `editor/` tests (`*.test.ts`, `editor/test/`, `vitest.config.ts`) | Editor |
| `UITests/`, the UI test plans, the app, the other editor files, `Config/`, `project.yml` | Every lane the change reaches, including UI |

The UI lanes skip a change only when it cannot reach the app or the UI test bundle. The fixtures that `project.yml` lists for `PadUITests` count as UI files, a generated-project change counts as unit-test-only only when every changed line names a unit test file, and `project.yml` always runs the UI lanes. When a rule is in doubt, extend `scripts/ci-scope.test.mjs` and let the change run.

When the editor or the generated-project check fails on a pull request, it cancels the run, so the macOS lanes stop and **CI result** goes red.

#### Run times

Measured on the hosted `xcode-27` runners from the green pull request run of December 1, 2026, before the UI plans were paired. Times are minutes.

| Lane | Build | Tests | Job |
| --- | --- | --- | --- |
| App | 14.0 | 1.7 | 16 |
| ui (UIEditor) | 10.6 | 13.0 | 24 |
| ui (UISettings) | 12.3 | 10.9 | 23 |
| ui (UIShell) | 10.0 | 10.5 | 21 |
| Release | 21.5 to 27.4 | | 24 to 31 |

Pairing UISettings and UIShell behind one build gives a job of about 33 minutes, inside its 45-minute limit, and saves two runners on every pull request. A Release build was cancelled at its old 30-minute limit on a busy runner, so it has 45. Add package caching when a measured package resolve step costs more than a minute.

A failing lane uploads its logs and `.xcresult` bundles for seven days. Passing runs upload nothing.

Public pull requests use hosted CI. Do not attach personal persistent runners. Required CI must pass before merging; native interaction checks are also needed for changes to focus, save, rename, close, or window behavior.
