# Providers

Wingsuit uses up to three kinds of model: a **planner** that decides what to do, an optional **decision model** that judges unclear actions, and a **speech engine** for voice.

- [Planners](#planners)
- [Custom addresses](#custom-addresses)
- [Decision models](#decision-models)
- [Speech engines](#speech-engines)
- [Saved defaults](#saved-defaults)
- [Token prices](#token-prices)
- [What leaves your machine](#what-leaves-your-machine)
- [Troubleshooting](#troubleshooting)

## Planners

Name a planner as `provider:model`, with `--model` or an environment variable:

```sh
export WINGSUIT_MODEL=claude-cli:haiku
wingsuit run "find the cheapest plan" --cdp 9222

wingsuit run "find the cheapest plan" --cdp 9222 --model ollama:MODEL_NAME
```

| Provider | Needs | Notes |
|---|---|---|
| `claude-cli` | Claude Code, signed in | One warm process per run |
| `codex-cli` | Codex, signed in | New process each turn |
| `opencode-cli` | OpenCode, signed in | Uses the models set up in OpenCode |
| `agy-cli` | Google Antigravity CLI, signed in | Text only: never receives screenshots |
| `anthropic` | `ANTHROPIC_API_KEY` | Uses prompt caching |
| `openai` | `OPENAI_API_KEY` | |
| `xai` | `XAI_API_KEY` | |
| `gemini` | `GEMINI_API_KEY` | |
| `groq` | `GROQ_API_KEY` | |
| `cerebras` | `CEREBRAS_API_KEY` | |
| `deepseek` | `DEEPSEEK_API_KEY` | |
| `openrouter` | `OPENROUTER_API_KEY` | |
| `ollama` | Server at `http://localhost:11434/v1` | No key |
| `lmstudio` | Server at `http://localhost:1234/v1` | No key |
| `llamacpp` | Server at `http://localhost:8080/v1` | No key |

**Only `claude-cli:haiku` has full v2 benchmark receipts.** `codex-cli:gpt-6-luna` has a small set of [head-to-head runs](../BENCHMARKS.md#track-5-real-models-on-real-pages). The other clients have offline tests, but we have no published results for them.

### Default planner

Without `--model`, `WINGSUIT_MODEL` or a [saved model](#saved-defaults), Wingsuit takes the first of these it finds:

1. `claude` on your `PATH`: `claude-cli:haiku`
2. `codex` on your `PATH`: `codex-cli:o4-mini`
3. `ANTHROPIC_API_KEY`: `anthropic:claude-haiku-4-5`

If none is available, `run` stops with an error. `wingsuit doctor` shows what it found.

### Reasoning effort

Set `WINGSUIT_REASONING_EFFORT` to pass a reasoning level to OpenAI-compatible providers. Use a value your model accepts.

### Choosing a model

- For canvases, images and Linux X11 desktops, choose a model that accepts images. `agy-cli` cannot help there.
- Fast models suit this design, because most screens arrive as short text.
- Use `--image never` to keep screenshots from being sent at all.

## Custom addresses

Use `--base-url` for any server that speaks the same API as the provider:

```sh
# A server on this computer, which needs no key
wingsuit run "summarise this page" --cdp 9222 \
  --model openai:MODEL_NAME --base-url http://127.0.0.1:8000/v1

# Another host, with its own key
wingsuit run "summarise this page" --cdp 9222 \
  --model openai:MODEL_NAME --base-url https://models.example.com/v1 --api-key-env MY_SERVER_KEY
```

| Setting | Applies to |
|---|---|
| `--base-url URL` | The planner in that command |
| `OPENAI_BASE_URL` | The `openai` provider |
| `wingsuit config set base_url URL` | The provider of the model saved beside it |

They win in that order.

- **Your saved keys stay put.** A key such as `OPENAI_API_KEY` goes only to that provider's own host over HTTPS, or to this computer. For any other host, name the variable that holds its key with `--api-key-env`. Pass the variable's name, never the key.
- **Plain HTTP works only on this computer,** at `localhost`, `127.0.0.0/8` or `::1`. Anywhere else needs HTTPS.
- **The signed-in CLIs take neither option,** because they connect by themselves.

### Local servers

`wingsuit doctor` looks for these and lists the models it finds:

| Server | Address it checks | Use it as |
|---|---|---|
| Ollama | `127.0.0.1:11434` | `ollama:MODEL_NAME` |
| LM Studio | `127.0.0.1:1234` | `lmstudio:MODEL_NAME` |
| llama.cpp | `127.0.0.1:8080` | `llamacpp:MODEL_NAME` |

## Decision models

The local safety rules always run first. A decision model only judges actions those rules find unclear. It cannot allow a blocked action or skip the prompt for a risky one.

```sh
wingsuit run "tidy the downloads list" --cdp 9222 --decider heuristic
```

| `--decider` | Needs | Behaviour |
|---|---|---|
| `none` | Nothing | Most unclear actions ask you |
| `heuristic` | Nothing | Offline rules that ask when unsure |
| `gemini` | `GEMINI_API_KEY` | Uses `gemini-decision-2` |
| `jev` | `TYPESAFE_API_KEY` | Uses `jev-latest` |
| `openai:MODEL` and other OpenAI-compatible providers | That provider's key | General model answering fixed questions |

You can also set `WINGSUIT_DECIDER`, or save a default with `wingsuit config set decider SPEC`. If you set none of these, Wingsuit uses `gemini` when `GEMINI_API_KEY` exists, then `jev` when `TYPESAFE_API_KEY` exists, and otherwise `none`. `anthropic` and the signed-in CLIs cannot be decision models.

`--base-url` does not apply here, and neither does the plain-HTTP exception, so a model server on this computer cannot be the decision model. Use `heuristic` to keep these checks local.

With `--strict-safety`, the decision model also judges steps that look safe. If there is none, Wingsuit asks you.

Calls time out after 5 seconds. A timeout, an error or an incomplete answer means Wingsuit asks you.

## Speech engines

Used by `listen` and `transcribe`:

```sh
wingsuit transcribe note.wav --asr groq
wingsuit listen --asr whisper-cpp --asr-url http://127.0.0.1:8080
```

| `--asr` | Runs | Needs | Default model |
|---|---|---|---|
| `groq` | Hosted | `GROQ_API_KEY` | `whisper-large-v3-turbo` |
| `openai` | Hosted | `OPENAI_API_KEY` | `whisper-1` |
| `deepgram` | Hosted | `DEEPGRAM_API_KEY` | `nova-3` |
| `whisper-cpp` | Local server | whisper.cpp server; default `http://127.0.0.1:8080` | The server's |
| `whisper-cli` | Local program | `whisper-cli`, and `--asr-model` set to a ggml model file | None |

**`--lang CODE`** sets the language you speak, such as `en` or `de`, and `auto` detects it. Save a default with `wingsuit config set lang CODE`.

**`--asr-url` never leaks a saved key.** With `groq`, `openai` or `deepgram`, the address must be that provider's own host over HTTPS, or this computer. `whisper-cpp` sends no key. Plain HTTP works only on this computer.

Without `--asr`, Wingsuit uses `whisper-cpp` if you gave `--asr-url`. Otherwise it takes the first key it finds, in the order Groq, OpenAI, Deepgram.

`whisper-cli` loads its model on every call, so a running whisper.cpp server answers sooner. The llama.cpp and whisper.cpp servers both default to port 8080; move one if you run both. More in [voice.md](voice.md).

`wingsuit live` does not use these engines. It sends audio to the realtime model; see [Live sessions](voice.md#live-sessions).

## Saved defaults

`wingsuit config` keeps your defaults in `~/.wingsuit/config.json`, with mode `0600`:

```sh
wingsuit config set model claude-cli:haiku
wingsuit config set lang en
wingsuit config note Mail "Sign emails with: Best, Sam"
wingsuit config list
```

- **Keys you can set:** `model`, `decider`, `base_url`, `lang` and `strict_safety`.
- **Command options win,** then environment variables, then this file.
- **Tips** go to the planner when that app is in use, never to the decision model. You can keep 5 tips of 200 characters for each of 10 apps.
- **It never stores a key.** Anything that looks like one is refused, also if you edit the file by hand.
- **A file it cannot read stops the command,** because it may hold safety rules. `wingsuit config reset` starts over.

[Safety rules](safety-and-verification.md#your-own-rules) live in the same file.

## Token prices

The browser benchmark `hangar` uses a price table to work out costs. To use your own, create `~/.wingsuit/prices.json`, in US dollars per million tokens:

```json
{
  "my-model": { "input": 1, "cached_input": 0.1, "cache_write": 1.25, "output": 5 }
}
```

`--prices FILE` wins over it. Without either, Wingsuit uses [`bench/prices.json`](../bench/prices.json) or its built-in copy. A table it cannot use is ignored with a warning.

## What leaves your machine

Run `wingsuit privacy` to see this for your own settings, with the files kept on this computer.

| Data | Goes to |
|---|---|
| Your task, the screen as text, any screenshots, your tips, and text attached with `--context` | The planner's provider |
| Unclear actions, with their context and sometimes a screenshot | The decision model's provider, if you use one |
| Speech | The hosted speech engine, if you use one |
| Names of controls on screen, to help spelling | Groq or OpenAI, when `listen` uses them. Never values, page text or secret fields |
| Speech and changed screenshots | Google or OpenAI, during `wingsuit live` |

Fields detected as secret are masked first. That detection [has limits](../SECURITY.md#secrets).

To keep everything local, use `ollama`, `lmstudio` or `llamacpp` as the planner, `heuristic` or `none` as the decider, and whisper.cpp for speech.

> [!WARNING]
> Hosted API calls use Blood's unaudited, pre-alpha TLS. `claude-cli` and `codex-cli` make their own connections. Use low-limit keys, and see [SECURITY.md](../SECURITY.md#pre-alpha-tls-and-toolchain).

## Troubleshooting

| Problem | Try |
|---|---|
| A saved key is refused for your address | Name that server's key with `--api-key-env VAR` |
| No model found | Run `wingsuit doctor`, or `wingsuit doctor --json` for a fix per check, then set `WINGSUIT_MODEL` |
| The model says it cannot see an image | Choose a model that accepts images, or use `--image never` |
| Too many approval prompts | Try `--decider heuristic`; risky actions still ask |
| A local model gives no answer | Check that its server is running on the port above and the model is loaded |
