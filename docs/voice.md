# Voice

`wingsuit listen` turns speech into tasks on macOS, and [`wingsuit live`](#live-sessions) holds a realtime conversation. It starts work during your first short pause, before it is certain that you have finished.

> [!IMPORTANT]
> **The latency figures here come from an offline simulation.** The total stays under 300 ms only when speech recognition takes less than about 90 ms. We have not benchmarked a live microphone or a hosted speech service end to end. Spoken replies and `live` have been tested offline only.

## Use it

```sh
wingsuit doctor --request                 # opens the macOS permission prompts

wingsuit listen --app Safari              # hold Right Option while you speak
wingsuit listen --app Safari --hands-free # keep listening
wingsuit listen --hands-free --speak      # and say each outcome aloud
wingsuit listen --lang de                 # the language you speak, or auto
wingsuit transcribe recording.wav         # check your speech engine
```

`--hands-free` used to be called `--live`. `listen --live` still works as a deprecated alias and prints a note. Do not confuse it with the `wingsuit live` command.

`listen` needs macOS and Microphone permission. `transcribe` works on Linux too. Choose an engine with `--asr`; see [Speech engines](providers.md#speech-engines).

**Groq, OpenAI and Deepgram receive your audio.** To keep it on your machine, use `whisper-cpp` or `whisper-cli`.

## How a turn works

```mermaid
flowchart LR
    speech["Speech stops"] --> spec["180 ms<br/>recognise, read screen"]
    spec --> kind{"Instant command?"}
    spec -->|speech resumes| discard["Discard the work"]
    kind -->|yes| fast["240 ms<br/>act with no model"]
    kind -->|no| slow["520 ms<br/>warm the planner and send"]
```

| Point | After speech stops | What happens |
|---|---:|---|
| Speculate | 180 ms | Recognition and a screen read run in the background |
| Instant endpoint | 240 ms | The turn ends if the words are an instant command, such as "scroll down" |
| Full endpoint | 520 ms | The turn ends for everything else |

- **Dictation is never cut short.** "Type hello world" needs no model, but it waits for the full endpoint, because any pause may fall in the middle of the text.
- **Speculation never acts.** If you start talking again, its results are discarded.
- **Two endpoints** let short commands finish early without cutting off longer sentences.
- **Releasing Right Option** ends the turn at once.
- **Long dictation** is split at pauses. One utterance can last up to 30 s.
- **The safety gate is the same.** A spoken "delete it" asks, just like a typed one.
- **Recipes are not used** for voice turns.

## What it does with your words

| You say | What happens |
|---|---|
| "Um, scroll down" | Leading fillers such as "um", "uh" and "hmm" are dropped |
| "Open Safari, actually open Notes" | Only the correction runs: Notes opens |
| "Stop", "cancel" or "abort", alone or with "please", "now" or "that" | The run stops |
| "Type stop" | Types the word; it is not a stop command |

Wingsuit listens for a spoken stop between steps, once the words are recognised. **Esc twice is faster.** If the microphone or recognition fails while it listens for a stop, the run stops too.

## Spoken replies

With `--speak`, macOS reads each outcome aloud with its own voice (`AVSpeechSynthesizer`), so the text does not leave your computer.

- **Replies are short,** at most 240 characters. If one seems to hold a secret, Wingsuit says that the answer is on your screen instead.
- **It does not act on its own voice.** During a hands-free reply, only "stop", "yes" and "no" are heard. For 400 ms afterwards, words that repeat the reply are ignored.
- **You can interrupt.** Say one of those words, or press Right Option in push-to-talk, and the reply stops.
- **Questions work.** If Wingsuit asks you something, the model gets the question along with your answer.

## Screen vocabulary

`listen` gives the speech engine the app's name and the names of controls on screen, up to 256 bytes, so that it spells them correctly. Values, page text, and password or other secret fields are left out.

**With Groq or OpenAI, those names leave your computer.** Deepgram does not take them, and whisper.cpp keeps them local.

## Live sessions

`wingsuit live` streams your microphone and screen to one realtime model, which talks with you and acts through the same safety gate:

```sh
wingsuit live --cdp 9222 --provider openai --speak
```

| Option | Default | Meaning |
|---|---|---|
| `--provider` | `gemini` | `gemini` needs `GEMINI_API_KEY`; `openai` needs `OPENAI_API_KEY` |
| `--model NAME` | The provider's audio model | Just the name, without `provider:` |
| `--text-only` | off | Print replies |
| `--speak` | off | Print replies and say them with the macOS voice |
| `--idle-timeout` | 60 s | End after this long without speech |

- **The model acts through one tool, `act(lines)`.** Each call runs once, even if the provider reports it twice, and risky steps still ask you.
- **A screenshot is sent only when the screen has changed,** at most once a second.
- **When the provider reports an interruption,** waiting actions are cancelled and the spoken reply stops.

**Know its limits:**

- **It has not been tested against the live services.** Only its offline tests have run.
- **It does not play the model's own audio.** Without `--text-only` or `--speak`, actions work but you get no reply.
- **On Gemini, both options need another model.** The default is an audio model, which our code notes refuses text-only sessions. Choose one that supports text with `--model`.
- **With `--speak`, the microphone is not sent while the macOS voice is talking.** You cannot talk over it; press Esc twice to stop the session.
- **An open session may cost money** even when little happens. Close it when you are done.

## Latency

From [`speed.json`](../bench/results/v2-blood/speed.json), produced by `voice.simulate_voice_turn`. The utterance is "Scroll down." and time runs from the end of speech to the finished action.

| Speech recognition | Speculative | Wait for endpoint | Saved |
|---:|---:|---:|---:|
| 60 ms | **270 ms** | 355 ms | 85 ms |
| 80 ms | **290 ms** | 375 ms | 85 ms |
| 150 ms | 360 ms | 445 ms | 85 ms |
| 250 ms | 460 ms | 545 ms | 85 ms |

Each speculative result is 210 ms plus the recognition time:

| Part | Time |
|---|---:|
| Silence before speculation starts | 180 ms |
| Speech recognition | varies |
| Rest of the simulated turn | 30 ms |

At 90 ms of recognition the total reaches 300 ms.

### What the simulation leaves out

- microphone and audio driver delay
- network time to a hosted speech engine
- real screen reads and input; the simulated desktop takes 25 ms to read and 10 ms to act
- the model, for anything that is not an instant command

The "wait for endpoint" column uses a 240 ms endpoint, not the 520 ms that Wingsuit uses for longer requests.

Reproduce it with no microphone or key:

```sh
wingsuit bench --suite speed
```

## Get lower latency

1. Keep a whisper.cpp server running with a small model, instead of using `whisper-cli`.
2. Time your engine with `time wingsuit transcribe recording.wav`, which also counts start-up. Under about 90 ms is the target for instant commands.
3. Use short, direct phrases for scrolling, shortcuts and named clicks.
4. Use push-to-talk, which does not wait for silence.

## Limits

- `listen` and `live` are not available on Linux.
- There is no wake phrase.
- Recognition requests time out after 20 s.
- Background speech can start a turn in `--hands-free` mode. Use push-to-talk in shared rooms.
