# Baruch

A live notetaker for calls on your Mac. Baruch listens to the meeting app you're using and your microphone, and writes down who said what. It works with Zoom, Google Meet, Teams, Slack or anything else, because it uses the Mac's sound instead of joining the call as a bot.

> **Early days.** Baruch transcribes a call live, sums it up every couple of minutes, suggests answers and questions, and writes final notes with decisions and action items. A quick question gets a line to say; a big one, such as a system design question, gets hints that follow what you say. The window can sit in a strip at the left or right of the screen. The summaries and suggestions come from the `claude` CLI you're already logged in to.

## Why "Baruch"?

Baruch ben Neriah (ברוך בן נריה) was the scribe of the prophet Jeremiah. In chapter 36 of the Book of Jeremiah, the prophet dictates and Baruch writes every word on a scroll. The king burns the scroll, so Baruch takes a new one and writes it all down again, with more added.

That's the job here: listen, write it down faithfully, and don't lose it.

## Requirements

- A Mac with macOS 27 or later
- Xcode 27 or later, to build it

## Build and run

```sh
./build.sh
open build/Baruch.app
```

The first time, macOS asks for permission to use the microphone and to record the screen and system audio. Pick your meeting app and language, then click **Start listening**.

The build uses your Apple Development certificate if you have one, so macOS remembers those permissions between builds. Set `SIGN_IDENTITY` to choose another.

## Languages

English and Hebrew, both transcribed on your Mac. Apple's built-in engine is the default. After installing, Baruch asks whether you want a better Hebrew model:

```sh
brew install whisper-cpp   # then click "Download Hebrew model" (1.6 GB)
```

Words wrong, on 20 recordings per language of people reading aloud ([FLEURS](https://huggingface.co/datasets/google/fleurs)). It's a small test, and real calls are harder:

| Engine | English | Hebrew |
|---|---|---|
| Apple (default) | 9% | 41% |
| Whisper tuned for Hebrew by [ivrit.ai](https://huggingface.co/ivrit-ai) | – | 17% |

## Privacy

Audio is transcribed on your Mac. The audio isn't uploaded or saved to disk. Transcripts and notes are saved in `~/Library/Application Support/Baruch/Calls` until you delete them. The text of the transcript is sent to Claude, through your own `claude` login, to write the summaries. Tell people when you're taking notes of a call; in some places the law requires it.

## Testing without a call

`Tests/fake-call.sh` starts a stand-in meeting app that plays one side of a conversation, feeds the other side from a file, and prints the transcript:

```sh
./build.sh
Tests/fake-call.sh english them.wav me.wav 30
```

## Practice call

```sh
practice/start.sh
```

Opens a call with an AI companion in Chrome: an architect for a house renovation, a system design interviewer or a recruiter. You talk, it talks back, and Baruch takes notes as on any call. Your speech is turned into text on your Mac and answered through your own `claude` login. Wear headphones.

## License

[MIT](LICENSE)
