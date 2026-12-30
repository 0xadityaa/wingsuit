# Security

> [!WARNING]
> **Wingsuit is experimental and has not been independently audited or red-teamed.** It is built with Blood v0.0.27, an early pre-alpha toolchain with unaudited TLS. Run it under supervision, on accounts and data you can afford to lose.

- [Report a vulnerability](#report-a-vulnerability)
- [Threat model](#threat-model)
- [Safety gate](#safety-gate)
- [Approvals and stopping](#approvals-and-stopping)
- [Secrets](#secrets)
- [Body server](#body-server)
- [Daemon](#daemon)
- [Linux](#linux)
- [Audit log](#audit-log)
- [Pre-alpha TLS and toolchain](#pre-alpha-tls-and-toolchain)
- [Known limits](#known-limits)

## Report a vulnerability

**Please do not post exploit details in a public issue.** Report privately through [GitHub Security Advisories](https://github.com/0xadityaa/wingsuit/security/advisories/new). If that page is not available to you, open an issue that asks for a private contact and leaves out the details.

Include:

- the version (`wingsuit --version`) or commit
- your operating system, and whether you used the desktop, `--cdp` or `--remote-body`
- the smallest steps that reproduce the problem
- what an attacker could do with it

Remove keys, tokens and personal data from any log or screenshot. Only `main` receives fixes; the archived [`v1-swift`](https://github.com/0xadityaa/wingsuit/tree/v1-swift) tag does not. For a flaw in Blood itself, follow [Blood's security policy](https://github.com/anomalyco/blood/security).

## Threat model

| Wingsuit tries to defend against | How |
|---|---|
| Text on screen that redirects the model | Every action is judged on what it does, whatever the model says |
| A model mistake that sends, deletes or pays | Risky actions always ask |
| The screen changing between review and action | The target is checked again after approval |
| Secrets reaching a model or a log | Masked in text and pixels before they leave the machine |
| A web page calling a local body server | `Origin`, `Host` and content-type checks |
| Accidental or partial edits to the audit log | Hash chain |

| Outside the threat model | Why |
|---|---|
| Malware or another user already on your machine | It can act without Wingsuit |
| A malicious model provider or speech service | It receives your task, screen and audio by design |
| Someone holding the body-server token | The token grants full control of that browser |
| Attacks on Blood's TLS or cryptography | It is unaudited |

## Safety gate

Every action passes through one gate in [`pkg/core/gate.blood`](pkg/core/gate.blood), whether it came from a recipe, the instant grammar, a model or MCP.

| Tier | How it works |
|---|---|
| **1. Local rules** | Deny known-dangerous actions, always ask about risky ones, and mark the rest safe or unsure |
| **2. Decision model** (optional) | Judge the unsure ones. An error, an incomplete answer or a high risk score means ask |

A decision model can never overrule a block or remove the prompt from a risky action. Without one, most unsure actions ask, and a few low-risk ones, such as Return on a web page, are allowed.

**Always blocked:** destructive shell commands in terminal apps, URL schemes other than `http` and `https`, and opening files by path.

**Blocked unless your task names it, and even then asks:** controls that restart, shut down, lock or log out of the computer, and approving a system permission dialog. The keyboard shortcuts for locking or logging out always ask.

**Always asks:** send, delete, pay and similar labels; Return in mail, chat and terminal apps; private, loopback and cloud-metadata addresses; and URLs with a query longer than 512 bytes.

**Wave 9 policy controls:**

- **Custom safety rules** (`~/.wingsuit/config.json` `rules`): `block` and `confirm` rules tighten any verdict; `allow` requires an exact label match and only relaxes `.Unsure` to `.Allow`, never `.Risky` or `.Deny`.
- **`--strict-safety`:** escalates mutating `.Safe` actions to the decision model and asks even when no decider is configured.
- **MCP scoping:** `--read-only` exposes only the 7 read-only tools and rejects mutating calls; `--allow-app` restricts actions to listed apps.
- **Zero-input previews:** `--dry-run` and `--guide` enforce no input in `step_line` (covering `hover`, `wait`, instant commands, and saved recipes) and never invoke `Environment.perform` or save recipes.

### Unicode folding

Labels are normalised before matching, so accents, full-width letters, zero-width characters, direction marks and punctuation do not hide a risky word. Where a zero-width character could join or split words, both readings are checked. Chinese, Japanese and Korean terms are matched as substrings.

Common Cyrillic and Greek lookalike letters (homoglyphs drawn like Latin letters) are mapped to Latin during safety checks, while distinct lowercase letters (such as Cyrillic `в`, `н`, `т`) stay intact so ordinary Russian and Greek text is preserved.

### Newline normalisation

Carriage returns and the Unicode line separators (`\r\n`, `\r`, U+0085, U+2028, U+2029) become `\n` before review. The gate therefore judges the exact text that will be typed, and a hidden line break cannot submit a command unseen.

### Coordinate hit-testing

A click at a screen position is checked against every control under that point, and the strictest result wins. If nothing there has a label, the action asks. On macOS, a click is refused when another app's window covers the point.

## Approvals and stopping

After you approve, Wingsuit checks everything again before it acts:

1. It waits for you to release the mouse and keyboard.
2. It reads the screen again.
3. It confirms that the app, window, dialog and target still match.
4. It checks the kill switch.

If anything changed, the approval is not used. No answer within 60 seconds on macOS means no. Terminal approvals need an interactive terminal and an explicit `y` or `yes`.

How to stop a run on each platform is covered in [docs/safety-and-verification.md](docs/safety-and-verification.md#stopping-a-run).

## Secrets

- **Text.** Fields detected as secret never leave the screen reader with their value. Overlays, the audit log and recipes show `•••`.
- **Pixels.** Their rectangles are blacked out before a screenshot is encoded, and edges round outward.
- **Unknown focus.** Text typed when the focused field is unknown is treated as secret in logs.
- **Browsers.** Detection uses the input type, `autocomplete`, and names or labels such as PIN, CVV, OTP, token and API key.
- **Config and custom URLs.** `~/.wingsuit/config.json` (`0600`) rejects unknown keys and refuses API-key-like field names or values. `--base-url` and `--asr-url` refuse sending saved provider keys to non-matching hosts or plain-HTTP non-loopback URLs unless you explicitly pass `--api-key-env`.
- **Diagnostics and privacy purges.** `wingsuit doctor --report` strips API keys, `$HOME`, `$USER`, and `/Users/<name>` / `/home/<name>` prefixes even under a custom `HOME`. `wingsuit privacy purge --audit --yes` replaces the log with a fresh hash-chain genesis entry recording `"audit_purged"` so `wingsuit audit verify` stays valid.

Detection depends on how an app describes its fields. A secret shown as ordinary text, or a password box that identifies itself as plain text, can be missed.

## Body server

`wingsuit body-server` lets a remote controller drive a browser. **Treat its token like a password.** The `/eval` endpoint runs arbitrary JavaScript, and the safety gate runs on the controller rather than the server.

| Protection | Behaviour |
|---|---|
| No token | Listens on loopback only and checks `Host` |
| Token set | Listens on every interface; a wrong token gets 401 |
| Any `Origin` header | Rejected with 403, which stops requests from web pages |
| `POST` without `application/json` | Rejected with 415 |
| No `Content-Length` | Rejected with 411; `Transfer-Encoding` is not accepted |
| Size and time | 16 KiB of headers, 4 MiB of body (413 above that), 10 s deadline |

Before you expose it, know that:

- **It speaks plain HTTP.** Put a TLS proxy in front, such as Daytona's preview URL.
- **The token comparison iterates over `max(len(a), len(b))` with length mismatch folded into the accumulator** (no early return on length mismatch). Still use a long random token.
- **Without a token, any local process can use it.**

The DevTools connection itself is limited to loopback addresses.

## Daemon

`wingsuit daemon` serves the local HTTP + SSE control API for desktop shells and uses stricter defaults than `body-server`:

| Protection | Behaviour |
|---|---|
| Bind address | Always `127.0.0.1` (`SocketAddr.localhost`), never `0.0.0.0` |
| Auth token | Always required; when `--token` is omitted, generates 32 random hex bytes stored mode `0600` in `~/.wingsuit/daemon.token` (never logged) |
| Cross-origin & Host | Always rejects any `Origin` header (`403`) and enforces loopback `Host` (`127.0.0.1`, `localhost`, `[::1]`) even when the token is valid (`403`) |
| Request limits | `POST` bodies require `application/json` (`415`) and are capped at `1 MiB` (`413`); `Cache-Control: no-store` |
| Concurrency | Per-connection handling so an open `/v1/events` SSE stream never blocks `/v1/runs/<id>/stop` or `/v1/approvals/<id>` |

## Linux

- **The stop file fails closed.** If `~/.wingsuit/stop` exists, is a link or directory, or cannot be checked, the run stops. The exception is an empty `HOME`: the file then has no location and does not stop anything.
- **Password managers are masked.** Wingsuit finds their windows by name (KeePassXC, 1Password, Bitwarden and others), blacks them out, hides their titles and refuses to type into them. If it cannot work out where a vault window is, the capture fails.
- **There is no accessibility tree.** Clicks are by coordinate, without labels, so they ask.

A password manager that is not on the list is not masked.

## Audit log

Actions, verdicts and approvals go to `~/.wingsuit/audit.jsonl`. The file has mode `0600` in a `0700` directory, and each entry includes the BLAKE3 hash of the one before it.

```sh
wingsuit audit show
wingsuit audit verify
```

- A run does not start if the log cannot be opened. If a write fails during a run, Wingsuit warns and continues.
- Verification finds edited, removed or reordered entries in the middle of the chain.
- **The chain has no key.** Someone who can write the file can rebuild the whole chain, or cut entries from the end, without being detected.
- Tasks and ordinary typed text are recorded, so the log itself is sensitive.

## Pre-alpha TLS and toolchain

Wingsuit's HTTPS calls to model, speech, decision and Daytona APIs use Blood's own TLS through a layer named **`tls.Unaudited`**. Blood's maintainers describe it as early pre-alpha and say not to use it in production.

- **Assume an attacker on your network might read or change this traffic**, including API keys.
- Use separate keys with low spending limits, and rotate them.
- To avoid this TLS stack for model calls, use `claude-cli` or `codex-cli`, which make their own connections, or a model server on your own machine.
- `--remote-body` over HTTPS uses this TLS stack too.
- Blood's ownership checker has known gaps, so "it compiled" is not proof of memory safety. The native macOS and Linux shims are outside its checks altogether.

## Known limits

- Word lists cover several languages but are strongest in English.
- Browser and remote runs can be stopped only with the stop file. They do not notice you using the mouse or keyboard.
- The model checker covers an abstract state machine, not the shipped code. Implementation tests cover specific cases. See [what is and is not verified](docs/safety-and-verification.md#what-is-verified).
- Benchmarks approve every confirmation automatically. They say nothing about how well people judge the prompts.
