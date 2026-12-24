# Baruch as a library

Another Mac app can show Baruch's recorder as its own. SoulMigo is the first. The Baruch app is a host like any other.

## Targets
- `BaruchKit`: the call session, capture, call library and window model, moved out of the app. Static library product.
- `BaruchUI`: the views. Knows nothing about sound, files or models.
- `BaruchCore`, `BaruchNotes`, `BaruchScreen`, `BaruchVoices`: as before.
- `Baruch`: the app. Only its scenes, menu bar item, quitting and test runs.

macOS 26 is the oldest version supported.

## What the host sets, once, before any window or call
- `Brand.current` (`BaruchUI`): `name` ("Baruch"), `assistantName` (nil, or for example "SoulMigo's AI"), `accent` (light and dark hex), `mark` (an optional `NSImage` in place of Baruch's).
- `Engines.configure(modelFolder:whisperServer:)` (`BaruchCore`): where the Hebrew model is kept, and the `whisper-server` to run. The defaults are Baruch's folder and Homebrew's.
- `VoiceModel`'s folder.
- `HostSettings` (`BaruchKit`): `defaults` (where choices are remembered), `myVoiceFile`, `logSubsystem`, `languages` (what the form offers: "Automatic" tells English and Hebrew apart, the others are picked by hand and heard by Apple's engines), `offersHebrewAtFirst`, and `microphoneFile` for tests.
- `Brand.permissionName`: what System Settings lists, if a helper of the host records.

## The window and the call
- `AppModel(store:assistant:)` holds everything. `MainView(model:)` is the whole window; put it in an `NSHostingView`. Past calls are listed beside it: Baruch's from a `CallStore`, or a host's own, see `HostCalls` below. `isBusy` says whether letting go of it now would lose something.
- `AppModel.start(app:microphoneOnly:language:participants:background:userName:)` starts a call as if the user filled in the form, and `stop()` ends it. During `.preparing`, `stop()` gives the call up: nothing is recorded or saved, no event is sent, and `state` is `.idle` when it returns, which can take a few seconds. `setup` fills in the form without starting. Without an app, a start waits until some app is on a call (`isWaiting`).
- `start(microphoneOnly: true)` hears the microphone and no app. It never needs or asks for Screen & System Audio Recording. Without that permission no app can be found, so a host has to ask for this mode itself; a plain `start()` would wait. See below.
- `AppModel.events` tells when a call began, a line was finished, the call ended, and its final notes are saved (`notesReady`) or couldn't be written (`notesFailed`). A line's speaker can become known later: `CallSession.transcript` always has the latest.
- `AppModel.session` has the `state`, `callID`, `transcript` and `error`, and turns live answers (`answersAutomatically`) and Baruch's own briefing (`writesBriefing`) on or off.
- Before quitting: `CallSession.save()`, then `Recordings.stopAllForQuit()` if `Recordings.isActive`. macOS can keep recording for an app that skips this. `CallSession.secondsBehind` is how long the text still needs.

- `AppModel.setup.looksThingsUp` and `.searchesWeb` turn lookups during a call on or off, and those on the web. Both are on until the user or the host changes them, and are remembered. They only matter with a command that can look things up (`ClaudeCLI.Provider.lookups`). A `SavedCall` has what was found in `lookups`, which nobody said on the call. With a command that can read accounts, Baruch also looks up by itself what the call is about, in one run with the accounts, the notes of the last 20 saved calls but this one and, unless `searchesWeb` is off, the web. `looksThingsUp` turns that off too. A host that shows the interface needs a translation for its card, "About this call".

## With only the microphone
For people talking in one room, and for users who refuse the permission to record apps.
- `CallSession.microphoneOnly` is nil when an app is recorded, and otherwise says why not: `.chosen`, or `.noPermission` when macOS doesn't allow it. It stays after the call. The saved call has `SavedCall.microphoneOnly`.
- The call goes on until it is stopped. It follows the Mac's input device, and waits for one when there is none.
- Everyone is on one microphone, so sides are told by voice. A line is the user's (`side == .me`, `isMe`) only when its voice is like the stored one. Every other line is `.them` and has a name: "Speaker 2", a name that was said, or "Someone" when its voice isn't known. That can change later in the call, as names do.
- Without a stored voice (`HostSettings.myVoiceFile`) nobody is "Me", and the notes are told that any line may be the user's. Suggesting answers to the user's own questions would be worse than none, so answers come by themselves only for a voice that surely isn't the user's, after 20 seconds of it. `answerNow` always works.
- A voice is never learned for the first time in this mode, because the one heard most may be anyone. It is learned in a call with an app.

## The assistant
- `Assistant` (`BaruchNotes`) is what `CallNotes`, `Briefing` and `SpeakerNames` talk to: `account()`, `stream(_:)`, `run(_:)`, `prepare(_:)`, `stopWaiting()`, and `canLookUp` with `lookUpTools(timeout:)` for the briefing. `ClaudeCLI` is one.
- `Assistant.lookups` says what can be looked up during a call, and is empty unless an assistant says otherwise. One that returns a kind must hold a run to exactly the tools in `AssistantRequest.tools`, and refuse a run it can't hold to them. `tools` isn't public, so only the assistants in `BaruchNotes` can: one of a host's own must leave `lookups` empty. Add a check with the real program to `Tests/lookup-lock.sh` before turning a kind on.
- `HostAssistant` is another, made from a closure the host gives: an `AssistantRequest` in, pieces of text out. When the request has a `jsonSchema` the host has to pass it on to its model; Baruch finds the JSON in the text. It never looks things up, so there is no briefing and there are no lookups in accounts or on the web during a call. Files the user adds do work with it: their text comes in the prompt of a request like any other, again without tools. The prompt holds what others said on the call, so the host must give its model no tools.
- Give it to `AppModel`. It is the default then, until the user picks another ("provider" in the defaults, where it is "host"). It is offered as `AssistantProvider.host` when `Brand.current.assistantName` is set, so set both or neither.

## Calls
- `CallStore` (`BaruchKit`) loads, saves and deletes `SavedCall`s. `FolderStore`, one JSON file each, is Baruch's own. Deleting moves a call to the Trash, as the user was told. A save must be done when it returns, and calls that can't be read are reported and left alone.
- A host that knows the next meeting fills in the form with `AppModel.suggest(participants:background:)`, as often as that changes: each suggestion replaces the last one, and what the user typed stays. `suggest(moreBackground:)` adds what took longer to find, to the form or to the call that began.
- `AppModel.addFiles(_:)` adds files for the next call or the one going on, as if the user had picked them. A path in text doesn't: what a host passes to `suggest`, `start` or `addBackground`, or sets in `setup`, never opens a file. Only a path the user writes in the form does.
- `SavedCall.files` has the names of the files of a call. Nothing else of them is kept, and they are gone when the call ends.
- The host may give background text late: `CallSession.addBackground(_:)`. It is saved with the call.

## The window during a call
`WindowPlace.staysWithCalls = true` is for a host without a Dock icon, whose window would be lost under the meeting's. When a call begins, the window becomes the strip at the side of the screen and floats above other apps, full-screen ones too, without taking the keyboard from them. When it ends, the window is as it was. A pin in the toolbar turns the floating off; that choice and the side are remembered. A host that raises the window itself calls `WindowPlace.settle()` after, for its level. Baruch's own window doesn't do this.

## Screen sharing
The Baruch app keeps its windows out of screen sharing with `ScreenPrivacy.shared.start()`. That covers every window of the app, so a host's are never touched unless it calls this itself. A host that wants it for only one window sets that window's `sharingType` to `.none`.

## A host's own calls
For a host that keeps past calls in files of its own. Give `HostCalls` to `AppModel(store: nil, assistant:hostCalls:)`; nothing of a call is then kept by Baruch.
- `AppModel.show(_:)` takes the list, newest first and without the call going on, whenever it changed. A `HostCall` has only what a row shows, so hundreds are quick. Use the ID that `events` gave for a call recorded here, and it stays on screen from the live panel to its notes.
- `HostCalls.actions` are what the user asks for: `open` (send the text), `search` (titles are searched already), `ask`, `translate`, `writeNotes`, `showInFinder`, `openFolder`, `delete` (one or several at once, to the Trash, as the user was told). The host answers by setting `contents[id]` and `found`, as often as it likes: a half written answer or summary is shown as it is.
- After a `delete` the host takes the list again with `show(_:)`, which selects the next call, and says with `couldNotDelete(_:of:why:)` which ones are still there. A call whose notes are being written can be deleted too: the host stops the writing, and the notes must not come back. `HostCalls.deleteNote` adds a sentence to the question when deleting does more than move files to the Trash.
- `HostCallContent.notes` is Markdown in any shape (`NotesMarkdown` lists what is understood). Links in it are never clickable: the words may be a stranger's. A transcript line with the speaker "" is shown without a name.
- Emailing, copying, sharing and saving as a file are done here, with headings in the call's `language`.

## Words
Every word shown is looked up in the main bundle's `Localizable` strings with the English as its key, so a host can translate them. The product's name is never part of a key: it is an argument.
