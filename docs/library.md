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
- `VoiceModel`'s and `MyVoice`'s folders.

## The assistant
- `Assistant` (`BaruchNotes`) is what `CallNotes`, `Briefing` and `SpeakerNames` talk to: `account()`, `stream(_:)`, `run(_:)`, `prepare(_:)`, `stopWaiting()`. `ClaudeCLI` is one.
- `HostAssistant` is another, made from a closure the host gives. It is offered as `AssistantProvider.host` when `Brand.current.assistantName` is set, and is then the default.

## Calls
- `CallStore` (`BaruchKit`) loads, saves and deletes `SavedCall`s. `FolderStore`, one JSON file each, is Baruch's own.
- The host may give background text late: `CallSession.addBackground(_:)`. It may turn Baruch's own briefing off.

## Words
Every word shown is looked up in the main bundle's `Localizable` strings with the English as its key, so a host can translate them. The product's name is never part of a key: it is an argument.
