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
- `HostSettings` (`BaruchKit`): `defaults` (where choices are remembered), `myVoiceFile` and `logSubsystem`.

## The window and the call
- `AppModel(store:assistant:)` holds everything. `MainView(model:)` is the whole window; put it in an `NSHostingView`.
- `AppModel.start(app:language:participants:background:userName:)` starts a call as if the user filled in the form, and `stop()` ends it. `setup` fills in the form without starting. Without an app, a start waits until some app is on a call (`isWaiting`).
- `AppModel.events` tells when a call began, a line was finished, the call ended and its final notes are saved. A line's speaker can become known later: `CallSession.transcript` always has the latest.
- `AppModel.session` has the `state`, `callID`, `transcript` and `error`, and turns live answers (`answersAutomatically`) and Baruch's own briefing (`writesBriefing`) on or off.
- Before quitting: `CallSession.save()`, then `Recordings.stopAllForQuit()` if `Recordings.isActive`. macOS can keep recording for an app that skips this. `CallSession.secondsBehind` is how long the text still needs.

## The assistant
- `Assistant` (`BaruchNotes`) is what `CallNotes`, `Briefing` and `SpeakerNames` talk to: `account()`, `stream(_:)`, `run(_:)`, `prepare(_:)`, `stopWaiting()`, and `canLookUp` with `lookUpTools(timeout:)` for the briefing. `ClaudeCLI` is one.
- `HostAssistant` is another, made from a closure the host gives: an `AssistantRequest` in, pieces of text out. When the request has a `jsonSchema` the host has to pass it on to its model; Baruch finds the JSON in the text. It never looks things up, so there is no briefing. The prompt holds what others said on the call, so the host must give its model no tools.
- Give it to `AppModel`. It is the default then, until the user picks another ("provider" in the defaults, where it is "host"). It is offered as `AssistantProvider.host` when `Brand.current.assistantName` is set, so set both or neither.

## Calls
- `CallStore` (`BaruchKit`) loads, saves and deletes `SavedCall`s. `FolderStore`, one JSON file each, is Baruch's own. A save must be done when it returns, and calls that can't be read are reported and left alone.
- The host may give background text late: `CallSession.addBackground(_:)`. It is saved with the call.

## Words
Every word shown is looked up in the main bundle's `Localizable` strings with the English as its key, so a host can translate them. The product's name is never part of a key: it is an argument.
