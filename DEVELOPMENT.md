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

Workflow `CI` runs on pull requests, not on pushes to `main`. A superseded run is cancelled, and a draft pull request runs the fast lanes only. The required check is **CI result**, which passes when every lane passed or was skipped by scope.

| Lane | Runs when | What it does |
| --- | --- | --- |
| Changes | Always | `scripts/ci-scope.mjs` lists the changed paths and picks the lanes below. A path no rule names runs every lane, and so does a change to the workflow or the script. |
| Editor | `editor/` changed | Typecheck, test and build the editor on Linux. |
| Scripts | `scripts/`, `ci_scripts/` or `project.yml` changed | Syntax of the release and signing scripts, and the release tag rules, on Linux. |
| App | Anything that can change the app or the unit tests | Generated-project check, and the Native plan with window suites. |
| Release | Anything that can change what the UI tests drive, and the pull request is not a draft | A Release build, beside the App lane, since optimizing the Marfa package's generated types alone takes over 12 minutes on the runner. |
| ui (UIEditor), ui (UIShell), ui (UISettings) | Anything that can change what the UI tests drive, and the pull request is not a draft | One job per plan, in parallel. |

What each kind of change runs:

| Change | Lanes |
| --- | --- |
| Prose, `Design/`, `marfa/`, repository metadata | None |
| `Tests/` (unit tests, helpers, fixtures), `TestPlans/Native.xctestplan` | App |
| A new or removed unit test file, with its lines in the generated project | App |
| `scripts/`, `ci_scripts/` | Scripts |
| `editor/` tests (`*.test.ts`, `editor/test/`, `vitest.config.ts`) | Editor |
| `UITests/`, the UI test plans, the app, the other editor files, `Config/`, `project.yml` | Every lane the change reaches, including Release and UI |

The UI lanes skip a change only when it cannot reach the app or the UI test bundle. The fixtures that `project.yml` lists for `PadUITests` count as UI files, a generated-project change counts as unit-test-only only when every changed line names a unit test file, and `project.yml` always runs the UI lanes. When a rule is in doubt, extend `scripts/ci-scope.test.mjs` and let the change run.

When the editor or the generated-project check fails on a pull request, it cancels the run, so the macOS lanes stop and **CI result** goes red.

#### Run times

Measured on the hosted `xcode-27` runners from the pull request runs between October 30 and November 29, 2026 (39 runs, jobs from the latest 30). Times are minutes.

| Lane | Median | p90 | Queue p90 |
| --- | --- | --- | --- |
| Changes, Editor | 0.1, 0.3 | 0.1, 0.3 | 0.0 |
| App | 5.2 | 6.4 | 1.9 |
| ui (UIEditor) | 14.2 | 16.7 | 1.9 |
| ui (UISettings) | 11.9 | 13.4 | 0.2 |
| ui (UIShell) | 11.3 | 13.2 | 6.0 |

A passing pull request that ran every lane took a median of 16.7 minutes and a p90 of 35.5, because the UI lanes run in parallel and a queued macOS runner adds to the slowest one.

| Change | Before | After |
| --- | --- | --- |
| Unit tests only (new test file and its project lines) | App and three UI lanes, about 16 minutes | App only, 6 minutes |
| `scripts/` and editor tests only | App and three UI lanes, about 16 minutes | Scripts and Editor, 29 seconds |
| A failed editor check | Red after every macOS lane finished | Red in about 26 seconds, macOS lanes not started |
| A stale generated project | Three UI lanes kept running for about 13 more minutes | Run stopped at about 5 minutes |

The "after" figures come from throwaway pull requests against the branch that introduced these rules. Pushes to `main` run no CI.

The three UI lanes are each close to the 10 minute guideline, so a change that reaches the UI waits about 14 minutes. A fourth shard, caches for build products and retries were considered and left out: the App lane is only about 5 minutes, the queue p90 is 2 minutes or less for most lanes, and no lane failed for a reason a retry would hide. Add package caching when a measured package resolve step costs more than a minute.

A failing lane uploads its logs and `.xcresult` bundles for seven days. Passing runs upload nothing.

Public pull requests use hosted CI. Do not attach personal persistent runners. Required CI must pass before merging; native interaction checks are also needed for changes to focus, save, rename, close, or window behavior.
