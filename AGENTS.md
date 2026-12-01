# PadPad

PadPad is a native macOS app for editing individual plain text, Markdown and RTF files. It keeps no note library of its own and has no CLI or updater. Its one link to another app is optional: a person can keep quick-pad drafts in their Marfa (see [Marfa](#marfa)). Two Shortcuts actions (`App/PadIntents.swift`) are its only automation: Show PadPad, and Add to PadPad, which appends text to the quick pad's draft and shows it.

Commands, tests and CI are in [DEVELOPMENT.md](DEVELOPMENT.md); distribution is in [RELEASING.md](RELEASING.md). This file holds the rules and product behavior those files do not.

## Product behavior

### Launch, windows and access

- Initial launch stays hidden, including login launch. The global shortcut always targets the quick pad.
- Opening a supported file creates an independent document window and leaves quick-pad text alone. Reopening the same file brings its window forward.
- Open file windows keep the app in the Dock, including while minimized. Closing the last one restores the saved access preference. Hidden access omits the Dock and menu bar icons; reopening the app or using the global shortcut still shows the quick pad.
- Defaults: quick pad 740 × 480 points, file windows 800 × 860 points, constrained to the screen. Defaults and the centered reading width are configurable. Initial placement and restoration use AppKit optical centering.
- Restore Default Size restores the dimensions for that window type. Only the quick pad uses optional center snapping.
- Both window types hide the standard window buttons. The header's left side has Close and Expand: Expand fills the screen, keeping a small margin, and switches to Restore Size. Double-clicking the header does nothing.

### Header and formatting

- The Aa control beside Share opens the formatting menu at every window width. It lists only the commands the loaded format supports, taken from InkKit command state: RTF shows alignment instead of headings, quotes and code blocks.
- The right header orders Aa, Share, History and Save. Window and file actions stay in the native menus.
- The Share menu starts with **Save As…** (left out for an empty draft, which has nothing to save), then the system's sharing services.
- **History** (`clock.arrow.circlepath`, quick pad only) lists the files the quick pad saved (saves, renames and Save As), newest first, up to 20, under Today, Yesterday and then each date, with the time before each name. The pad the quick pad shows now is ticked. Choosing another opens it in its own window and leaves the quick pad's text alone; choosing the ticked one changes nothing. The last item, **Open…**, shows the Open panel at the save folder. History works without any account. Each entry is an app-scoped bookmark (`PadRecentPads`); a file deleted from a connected volume drops out at launch and when chosen, a file on a volume that is not connected stays, and Reset App clears the list. Files opened, and files saved from file windows, are not recorded.
- The title of an unsaved draft is **Draft**, fainter than a saved file's name; its tooltip says when it clears. Renaming a draft starts from the name Save would give it.
- Share always works: an empty draft shares an empty file named as it would be saved, without saving it or using up its number.
- Save reads **Saved** when the file is up to date, and then only confirms. An empty draft has nothing to save, so Save is disabled and ⌘S does nothing.
- Formatting controls use neutral adaptive foreground colors, not the accent color.
- Formatting shortcuts work independently of the menu. The editor keymap is in `PadMarkdownEditorController.keymap`, and window shortcuts may not use its keys. Restore Default Size and Copy All Contents use configurable local shortcut recorders.

### Scratch text

Scratch text is intentionally temporary, because the quick pad is a scratch surface and not a library. This section describes the default, with Marfa off; [Marfa](#marfa) says what changes when drafts are kept there.

- Defaults: drafts kept until cleared (not saved to the folder), clearing 30 minutes after closing.
- Closing hides the quick pad. Reopening within the configured time away restores the text. Reopening after expiry starts a new empty draft, with no recovery archive or discard prompt. This applies to a saved file in the quick pad too: the file stays on disk, and the pad starts fresh. A saved file with unsaved edits never clears.
- The first time unsaved text would clear, PadPad keeps it and explains once, in an alert, how drafts clear, with Open Settings as the alternative to OK. Reset App shows the explanation again.
- Start the interval on dismissal and restart it after every reopen and dismiss cycle. Never expire active text. Settings and owned dialogs are not dismissal.
- Do not discard scratch text on close or focus loss. It lives in memory only, so quitting does not preserve it.
- The Drafts menu in Files settings chooses what happens to an unsaved draft: **Keep until cleared** (the default) or **Folder**, which saves it as a file when the quick pad closes, including when you switch apps. Explicit Save preserves work as a file too. Clear draft still applies with Folder: the saved file stays on disk and the quick pad starts a new draft after the time away. Generated names never replace a file: the number skips taken names, and restarts at 1 each day unless that setting is off. Expiry must never delete a saved file or silently discard edits to an opened file.
- Discarded-draft recovery is deferred. Do not add an archive or retention mechanism.

### Formats

- **Markdown** shows editable formatted content with no automatic fallback to source mode. Keep unsupported constructs as literal content and the exact source until edited. Show soft line breaks as line breaks without rewriting their source syntax. Keep authored empty paragraphs across saving and reopening. Images and wiki links display view-only; PadPad never adds, stores or manages images. YAML front matter shows as a card of its properties (InkKit's `frontMatter: 'properties'` display preference); clicking it shows the YAML to edit as written.
- **Plain text** is a separate supported format.
- **RTF** opens through `InkKitRTF` and edits in InkKit's formatted mode. `PadDocument.text` holds RTF as canonical `RichTextDocument` JSON (`PadRichText`). If the converter refuses a file (pictures, RTFD, merged cells and other content it cannot keep), leave it closed with an alert; never open it in a way a later save could overwrite. An unedited RTF file is never rewritten, and an unedited Save As copies its bytes. RTFD packages are an unsupported type.
- The footer format button cycles unsaved quick-pad drafts through the enabled formats in MD, TXT, RTF order. MD and TXT keep the exact source. A switch to or from RTF converts, and any conversion that loses something, including every RTF to TXT switch, needs confirmation first.
- File-backed windows respect their extension and omit the footer switch. Explicit Save As can convert a copy and keep the original.
- Settings: Editor holds Enabled formats, Default format and Show format switch under Formats. Enabled formats uses a native pop-up button with independently checked menu items.

### Images and wiki links

- Showing an image or following a link never changes the document. A paste or drop of an image stays refused with the "PadPad can’t add images." pill.
- InkKit's `files` adapter shows path images and `![[name]]` embeds. Never set its `images` adapter: it imports pasted and dropped images.
- Native code reads local images and fetches remote ones, then serves them to the page through the `padpad-image` scheme. Remote requests use an ephemeral session without cookies, a 15-second request timeout and a 20 MB limit. ImageIO must recognize the bytes as an image WebKit shows; SVG isn't shown. The page never reaches the network or the disk, and its Content Security Policy allows images only from that scheme and `blob:`.
- A path resolves against the document's folder, including percent-encoding, angle brackets, `file:` URLs and absolute paths. An embed is found by name, as a wiki link is. A draft has no folder: a relative image shows a quiet placeholder, and a remote image still shows.
- A file PadPad doesn't show, such as a PDF or a note, is a quiet placeholder without a button. A missing file shows InkKit's missing card.
- An image PadPad isn't allowed to read shows a placeholder with **Allow Access…**, which opens a folder panel on the document's folder. Grants are app-scoped bookmarks (`PadFolderAccess`) that last across launches and cover subfolders. A grant refreshes the references of every open document inside it. Reset App forgets the grants.
- A wiki link opens its note in an independent window, through the normal open path. The target matches a file name without its extension, ignoring case, in the document's folder and its subfolders, nearest first, Markdown before plain text and RTF. When nothing is nearer and a granted folder holds the document, the search widens up to that folder. The search skips hidden folders and packages and stops after 2,000 folders or 50,000 entries. A fragment opens the note without scrolling. A missing note, or a link in a draft, shows a pill. Without access to the folder, PadPad asks for it first.
- Copy, Copy All Contents and Print take image bytes from the editor's cache, which clears when the document reloads or closes. Images that copy and print can't carry, such as HEIC, are converted to PNG.

### Clipboard

- Ordinary Copy and Copy All Contents export readable text plus semantic HTML, never Markdown-escaped plain text. Copy as Markdown explicitly exports source.
- Copy All preserves the selection and respects existing shortcut bindings. If content retrieval fails, it leaves the clipboard untouched.
- Copy Path copies a file window's path. In a draft with text it saves first, then copies. Saving copies a new file's path only when "Copy path after saving" is on; it is off by default, so Save leaves the clipboard alone.

### Messages

`PadProblem` in `App/Document/PadMessages.swift` alone decides the tier.

- Confirmations and small problems with an obvious fix share one pill at the bottom left of the editor card. Confirmations clear themselves; a problem clears when clicked or when its cause goes away.
- Problems that need a decision or block work are an NSAlert, shown as a sheet on the document window and offering the next step through an existing command.
- A file that fails to open has no window, so its alert is a sheet on the window in use, or on the quick pad, which it shows. An unattached app-modal alert can open out of sight.
- Copy follows the Writing section of Apple's Human Interface Guidelines.

### Onboarding and reset

- Onboarding appears on the first intentional opening of an empty draft, never on background launch or file opening. Next opens shortcut practice. Done stays disabled until the configured global shortcut succeeds, Return performs the enabled primary action, and arrow keys move between the two pages without completing practice. Skip stays available without a configured shortcut. Replay preserves the current document.
- Reset App resets preferences, shortcuts, History and onboarding without deleting writing, saved files or recovered drafts. It signs out of Marfa first and restores the Marfa settings; if Marfa holds changes it hasn't sent, the person confirms, and canceling stops the reset. Capture every live editor before reset or termination.

### Settings

- Tabs, in order: General, Editor, Files, Shortcuts, About. Every footer is one line.
- **General:** Appearance (Appearance, Accent, Menu bar icon); PadPad (Open at login, Open PadPad from); Windows (Keep quick pad on top, Quick pad size, File window size, Snap quick pad to default position).
- **Editor:** Text (Limit text width, Column width); Formats (Enabled formats, Default format, Show format switch).
- **Files:** Saving (Save to, Folder, Copy path after saving); Drafts (Drafts, Clear draft); Names (Name pattern, Restart numbering each day). Save to offers `PadSaveDestination`; each case decides which rows follow it and whether rich text is converted on the way (`convertsRichText`).
- **Shortcuts** and **About** hold the shortcut recorders, diagnostics and Reset App.

### Marfa

PadPad can keep quick-pad drafts as items in a person's Marfa. It stays dark until Settings offers it: the destination defaults to Off, and no Settings control changes it yet. With Off, or while signed out, PadPad behaves as described everywhere else in this file.

**No write loses its text.** Every write PadPad queues ends one of two ways: Marfa takes it (accepted, merged, or kept in a conflict copy), or PadPad shows its text again, on the open pad or as a draft of its own. This holds whatever happened since, across clearing, New Draft, Off, signing in again and relaunching: `PadMarfaLibrary` looks through the queue by write after every answer, hydration and launch, and keeps across launches which writes' text is already shown.

- **Settings** (`PadMarfaSettings`, `pad.marfa.*` in preferences): destination Off, Feed or Library; the server address; the type of new pads (`core.note`); default tags; default properties as a JSON object; and PadPad's tag (`pad`, never empty).
- **What goes to Marfa:** only the quick pad's unsaved Markdown and plain-text drafts. File windows, a draft saved as a file, and RTF stay on the Mac. A pad is one item: its text is the type's body field and its title is the pad's name if renamed, else its first line without Markdown heading marks, up to 120 characters.
- **When it writes:** the first text that isn't blank creates the item, in the destination's tier, with PadPad's tag, the default tags and the default properties; later edits send only the title and text. Edits go after a pause in typing, after a rename, when the pad closes or hides with text or a name that isn't safe, on New Draft and before quitting. Save moves a feed item to the library, or sends a library pad at once, then confirms "Saved to Marfa". Save As and Copy Path still write a file, and the pad stops being kept in Marfa.
- **Nothing waits on the network.** Every write lands in the working copy's queue on this Mac, which sends it when the server answers. Being offline shows no problem. Typing, closing, clearing and quitting wait only for the queue.
- **When a pad's text is safe:** a linked pad's title and text are safe only when a write of its own still in the queue, unsettled and able to reach Marfa, carries exactly them, or Marfa took such a write: accepted, merged, or conflicted with a copy that holds them, or the pad took them from Marfa as another device's change. `PadDocument.marfaHoldsText(excluding:)` is the only answer, computed from the queue through the library. What the pad remembers sending and whether it looks unsaved never count; they only drive what the window shows. Clearing, New Draft, closing, hiding, Off, quitting, the failure handling and Save's confirmation all ask it, and the settle guard never lets go of the last unsettled write carrying a linked pad's current title or text unless another write carrying them is queued or was taken. Following a copy a conflict made changes none of this.
- **Clearing** is a way of letting writes go, under the one rule below. After its time away, a pad kept in Marfa clears only when its text is safe and no send is on its way; `PadDocument.marfaLetsClear` decides. Unanswered writes don't stop it, including those waiting offline or for a sign-in: the copy's queue on disk holds their text, and if Marfa doesn't take one, its text opens as a draft of its own, written to disk before the write leaves the queue. Writes Marfa didn't take keep any pad, with Marfa on or off, until a draft on disk holds their text or the person saves or discards it; only the person's own Discard or New Draft lets such text go. The item stays in Marfa. The one-time clearing alert says PadPad sends the last draft to Marfa and opens it again if Marfa doesn't take it.
- **Versions:** while PadPad is the only writer, an edit is a plain update on the version the copy holds, so PadPad never conflicts with itself. When another device changed the item's title or text, a pad with nothing unsent reloads both, and a pad with unsent text sends it as read on the version it showed, so the server merges. While the pad's own writes are unanswered, it keeps the version it typed on, because the copy's row then shows its own text over whatever the server took since. If the server keeps both versions, the pad follows the copy that holds its text and says so.
- **Answers:** the pad decides from the queue as it is when it acts, never from which notice arrived first. Before it reloads another device's text, it reads the queue for its own writes and acts on answers it hasn't handled: it follows a copy a conflict made, and a write Marfa didn't take keeps its text. It reloads only while none of its writes is unanswered or blocked. Answers from the copy's changes, a drain's report and the queue go through one handler that acts on each write once; the copy then forgets the writes Marfa took, so the store doesn't grow with every edit.
- **The one rule for letting a write go:** a write leaves PadPad's queue (settled, discarded, withdrawn or forgotten) only when Marfa took it or its text is on disk, in a recovered draft's file or a file the person saved, or the person discarded that text where PadPad showed it. Text shown only in memory, such as an open draft whose file couldn't be written, never counts. Every path goes through `PadMarfaLibrary.settle(_:because:)`, the look through the queue included, which never lets go of a write whose text a window shows only in memory; add no other way to settle a write.
- **Off** first queues what the pad shows if it isn't safe yet, such as text typed just before, then stops following and sends only what the store kept, then closes it; closing the copy cancels that drain. A pad kept in Marfa becomes a local draft, unsaved, that clears as a draft does. It keeps its item: if Marfa turns on again before the draft clears, the pad goes on in the same item, on the version it typed on, and sends as read on that version if the item changed meanwhile. If the item was deleted meanwhile, or the pad cleared or another replaced it, the pad starts a new item. Writes still unanswered when Marfa turned off keep their promise: if Marfa doesn't take one, its text opens as a draft of its own. Writes Marfa didn't take that the pad showed stay in the store too, and the drain opens their text as a draft of its own; until a draft on disk holds it, or the person saves or discards that draft, the pad doesn't clear. Once it does, the pad no longer says Marfa didn't take its change, and if Marfa turns on again before the pad clears, it goes on in the same item and sends all of its text; if Marfa refuses it again, the pad says so again.
- **Damaged store:** PadPad sets it aside and makes a new one with the writes it could read, and sends nothing until the new copy is hydrated, trying the hydration again until one succeeds. Writes held because the damaged store didn't say its instance are sent after any hydration that shows the instance is the one PadPad recorded, as long as the store never followed another; otherwise their text comes back, as does that of writes held for an unread record. Once PadPad has shown a held write as not taken, no later hydration sends it or any other write held for an instance, across launches, until the copy is removed. The recorded instance is kept across launches. The message says whether every unsent change was kept, and stays while the server answers, until the copy is replaced again.
- **Failures keep the text.** A pad deleted in Marfa stops sending and says so; Save sends it as a new item. When Marfa refuses a write, gives up on it, or blocks it for a reason that signing in again doesn't mend, the open pad keeps its text, says so and never clears, and Save sends all of it again, letting the writes Marfa didn't take go only once the write that carries all of the text is queued. A send never marks a refused pad saved: when a failure arrives while a send waits, the send still queues its write but leaves the pad unsaved, a failure on a pad already refused says so again and marks it unsaved, and Save confirms only if nothing was refused while it waited. The text of such a write for any other pad, from before a relaunch, or from while Marfa was off, opens as a draft of its own that says why. Once its text is shown, a write blocked or given up on, a spent key included, is withdrawn, so Marfa never receives it again; writes waiting on it are refused with it and their text is shown too. Until then it no longer counts as unanswered for reloading, for the version a pad types on, or for sign-out.
- **Recovered drafts** (`PadRecoveredDrafts`) are kept one JSON file each in Application Support, `Recovered Drafts`, written atomically before their writes leave the queue, so a crash or quit never loses the text. **A kept draft is deleted only once its text is safe elsewhere: the person saved it as a file or chose Discard.** Nothing else deletes it. Closing a draft asks first even when the person emptied it, then with Discard and Cancel only. Quitting writes the draft to disk with the text and name it shows then (an emptied draft keeps its last text), and the draft opens again at the next launch. When that write fails, quitting asks whenever going on would lose text: for a draft already on disk with edits, Save, Discard Changes (only the edits go; the file stays) or Cancel; for a draft not on disk, Save, Discard or Cancel, or Discard and Cancel if the person emptied it. A discarded draft shows none of its text or its name if a later window cancels the quit, and Discard Changes brings back the name the file holds. A quick pad emptied by Discard at a quit starts over, with no item, name or message, and nothing PadPad schedules during the quit sends the quick pad's text; a canceled quit sends what the pad shows then, so no blank the person didn't type replaces an item's text. Every kept draft opens again at launch, with its message, and showing the same writes again finds the same draft, never a second window. A later look that finds more writes for the same item leaves an open draft as it is and opens the rest in a draft of their own. When the folder can't be written, the draft still opens and says PadPad couldn't keep a copy, and nothing that holds the only other copy of its text lets it go: its writes stay in the queue and count at sign-out and Reset App, the quick pad keeps those that are its own and doesn't clear, and a later look keeps the draft once the folder can be written, with Marfa on or off, before the quick pad answers for the same writes. Reset App keeps them. This folder is not an archive or a retention mechanism: nothing else reads it, and nothing stays once the person has decided.
- **Waiting for a sign-in:** while the server refuses the sign-in, writes wait in the queue. A pad says "Not sent. PadPad sends it when you sign in to Marfa again.", never that it is kept, and a new or cleared pad shows the signed-out message again. Such a pad still clears, since the copy holds its text. A server on another contract shows "PadPad needs an update to work with this Marfa." A type the sign-in can't write says to choose another.
- **Tag:** PadPad lists, searches and reopens only items of its type that carry its tag, adds the tag to every pad it creates, and never removes it. Changing the tag affects new pads and listings, not existing items. The tag limits what PadPad shows, not what it reaches: the sign-in reaches every item of the type, and the copy on this Mac holds all of them.
- **Sign-in** takes the server's address, then signs in through the browser or with a code approved on any device. PadPad asks only to write its type (`<type>:write`). The sign-in is kept in the keychain under the bundle identifier, so PadPad Dev never reads PadPad's, and the browser returns to `<bundle identifier>:/signed-in`.
- **Sign-out** reads the writes the server hasn't taken and, if there are any, asks first with the number of pads they change. It doesn't count a write whose text PadPad already showed and that Marfa answered without taking. A closed store doesn't say what a write depends on, so a shown write still unanswered counts. It then ends the sign-in and removes the copy, losing exactly those writes. The open pad stays as a local draft.

## Document safety

- Obtain a current, document-scoped editor snapshot before saving, sharing, replacing, closing or quitting. Await it; a script failure must retain the document and the clipboard, and show an error.
- Keep file operations independent of UI presentation, so tests can reach them.

## Architecture

- `App/Document/` owns document state, persistence, naming, format conversion and the windows. `PadDocument` keeps its state in `PadDocument.swift`, with one extension file per concern: editor bridge, quick-pad lifecycle, format switching, and files. `PadDraftSettings` holds the Files settings and the formats Editor shares, for every document. `PadRecentPads` keeps the History list. `PadWindowInput` holds the keyboard and focus handling both window types share. `PadReferences` finds and reads the images and notes a document refers to, and `PadFolderAccess` keeps folder grants. `App/Editor/` owns the offline InkKit bridge (Markdown and RTF), the page's scheme handler and error rule (`PadEditorPage`), each editor's image cache and scheme handler (`PadEditorReferences`), and focus helpers.
- `editor/` is a thin host bootstrap for `@withmarfa/inkkit`, bundled offline. [editor/BRIDGE.md](editor/BRIDGE.md) defines the bridge protocol. InkKit owns Markdown preservation, tables, clipboard conversion and optional managed images, so a shared-engine fix and its regression test belong in the InkKit repository. Tests here check the package facade.
- The app delegate owns the lifecycle through `PadWorkspace`, which retains the quick pad and the independent file documents. Menus target the focused document; Settings configure the quick pad and shared preferences.
- `App/Marfa/` keeps drafts in Marfa through the `marfa-swift` package, pinned to an exact version because it speaks one Marfa contract: `PadMarfaSettings`, `PadMarfaSignIn` (sign-in over the package's `Authorization`), `PadRecoveredDrafts` (the drafts opened with text Marfa didn't take), and `PadMarfaLibrary`, which owns the one working copy in Application Support, hydrates the types the sign-in reaches in both tiers, and follows its changes. `PadDocument+Marfa.swift` links the quick pad to its item and decides what each send is. Tests use the package's `MarfaTesting` fake copy and in-memory keychain, and inject the typing pause, so nothing touches a server, the keychain or a clock. The package's core ships for Apple silicon only.
- `project.yml` is the source for identity and build configuration. The generated `Pad.xcodeproj` and shared schemes are committed for Xcode Cloud; regenerate and commit them together, because CI fails if they differ.
- Release is PadPad with the standard icon. Debug is PadPad Dev, with its own identity, preferences, shortcut and DEV icon. Test hosts use disposable storage, disable global shortcuts and never join the Dock: only the app's own `AppSettings` (`ownsActivationPolicy`) changes the activation policy.

## Verification

- Unit tests do not prove window behavior. For changes to focus, file dialogs, close and discard, naming collisions, external edits, save, rename or windows, run the native interaction checks in [DEVELOPMENT.md](DEVELOPMENT.md).
- Window and UI tests take over the keyboard, mouse and windows of their session. Run them only in an isolated GUI session on a machine nobody is using, never on an occupied workstation.
- Use disposable files, never personal documents.
- A running Debug preview may be in use. Check before quitting or replacing it; `scripts/build_and_run.sh` refuses to rebuild a running one.

## Conventions

- American English in repository content. Short, scoped Conventional Commits.
- Use feature branches and pull requests. Required CI must pass before a squash merge; delete the merged branch.
- Public pull requests use hosted CI only; never attach a persistent personal runner.
- Preserve unrelated changes and supplied artwork. Add no compatibility aliases, legacy code or preference migrations.
- Keep credentials, signing identities, personal paths and machine details out of the repository. Local signing is rendered into the ignored `Config/Local.xcconfig`; never hand-edit it.

## Delivery

PadPad ships through TestFlight and the App Store only. Treat a request for a "new release" or "new version" as a TestFlight candidate unless App Store submission is explicitly requested. Read [RELEASING.md](RELEASING.md) and the current App Store Connect state before choosing numbers.

- Keep the planned public version across successive candidates. Xcode Cloud increments the build number; each candidate gets a new immutable `vMAJOR.MINOR.PATCH-beta.N` tag.
- Start the next public version with a patch increment unless the change warrants an agreed larger one. Never bump the public version only to upload another candidate.
- After upload, verify processing and internal tester availability, then hand the exact version and build over for TestFlight acceptance. Submit that build to the App Store only after acceptance and explicit authorization.
- Keep GitHub candidates marked prerelease. Mark a release stable and Latest only when its exact build is public on the App Store.
