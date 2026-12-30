# Providers

Wingsuit uses up to three kinds of model: a **planner** that decides what to do, an optional **decision model** that judges unclear actions, and a **speech engine** for voice.

- [Planners](#planners)
- [Decision models](#decision-models)
- [Speech engines](#speech-engines)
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

**Only `claude-cli:haiku` has full v2 benchmark receipts.** `codex-cli:gpt-6-luna` has a small set of [head-to-head runs](../BENCHMARKS.md#track-5-real-models-on-real-pages). The other clients have offline tests, but we have no published results for them. There is no option for a custom server address.

### Default planner

Without `--model` or `WINGSUIT_MODEL`, Wingsuit takes the first of these it finds:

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

You can also set `WINGSUIT_DECIDER`. If you set neither and `GEMINI_API_KEY` exists, Wingsuit uses `gemini`; otherwise it uses `none`. `anthropic`, `claude-cli` and `codex-cli` cannot be decision models.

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

Without `--asr`, Wingsuit uses `whisper-cpp` if you gave `--asr-url`. Otherwise it takes the first key it finds, in the order Groq, OpenAI, Deepgram.

`whisper-cli` loads its model on every call, so a running whisper.cpp server answers sooner. The llama.cpp and whisper.cpp servers both default to port 8080; move one if you run both. More in [voice.md](voice.md).

## What leaves your machine

| Data | Goes to |
|---|---|
| Your task, the screen as text, and any screenshots | The planner's provider |
| Unclear actions, with their context and sometimes a screenshot | The decision model's provider, if you use one |
| Speech | The hosted speech engine, if you use one |

Fields detected as secret are masked first. That detection [has limits](../SECURITY.md#secrets).

To keep everything local, use `ollama`, `lmstudio` or `llamacpp` as the planner, `heuristic` or `none` as the decider, and whisper.cpp for speech.

> [!WARNING]
> Hosted API calls use Blood's unaudited, pre-alpha TLS. `claude-cli` and `codex-cli` make their own connections. Use low-limit keys, and see [SECURITY.md](../SECURITY.md#pre-alpha-tls-and-toolchain).

## Troubleshooting

| Problem | Try |
|---|---|
| No model found | Run `wingsuit doctor`, or `wingsuit doctor --json` for a fix per check, then set `WINGSUIT_MODEL` |
| The model says it cannot see an image | Choose a model that accepts images, or use `--image never` |
| Too many approval prompts | Try `--decider heuristic`; risky actions still ask |
| A local model gives no answer | Check that its server is running on the port above and the model is loaded |
