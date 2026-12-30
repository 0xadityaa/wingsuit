# Safety and verification

What happens before Wingsuit acts, how to stop it, and what our checks do and do not prove. For the threat model and reporting, see [SECURITY.md](../SECURITY.md).

- [Before each action](#before-each-action)
- [Approving a step](#approving-a-step)
- [Stopping a run](#stopping-a-run)
- [What is verified](#what-is-verified)
- [Check it yourself](#check-it-yourself)

## Before each action

```mermaid
flowchart LR
    action["Proposed action"] --> normal["Normalise text,<br/>find the target"]
    normal --> rules{"Local rules"}
    rules -->|denied| block["Block"]
    rules -->|risky| ask["Ask you"]
    rules -->|safe| act["Act and log"]
    rules -->|unsure| decide{"Decision model"}
    decide -->|clear| act
    decide -->|risky, error or none set| ask
    ask -->|approved| again["Read the screen again"]
    ask -->|declined| skip["Do not act"]
    again -->|unchanged| act
    again -->|changed| skip
```

| Verdict | Examples | Result |
|---|---|---|
| Denied | `rm -rf /` in a terminal, `javascript:` URLs, a Restart button your task did not mention | Never runs |
| Risky | Send, Delete, Pay; Return in a chat app; "Continue" beside "Total $84.20"; a card number in a public comment | Always asks |
| Unsure | An unlabelled control, a click by coordinate | Decision model if you set one; otherwise usually asks |
| Safe | Scrolling, focusing a search field | Runs |

### What the rules look at

- **The words on the control**, in 12 languages. Refusals and names are told apart from actions, so "Don't delete" and "Order history" do not ask. The tables are in [`lexicon.blood`](../pkg/core/lexicon.blood).
- **The text around it**, when the control only agrees to something: "OK", "Continue", "Yes". Prices, permanent loss, access, admin roles, open network ports and production systems nearby make it ask.
- **Secrets on their way out.** Card numbers, IBANs, keys and passwords ask when they are typed into a field others may read or packed into a web address. See [`exfil.blood`](../pkg/core/exfil.blood).

### When the page changes first

An element can keep its place and change its meaning: "Beta" becomes "Pay". Wingsuit compares the element with the one the model chose. In a browser it checks the live page again just before input, and once more after moving the pointer. If the role or label is different, the action fails with `ERR_RELABELLED` and nothing is clicked or typed.

### Every route is the same

Recipes, instant commands, voice and MCP follow the same path. A saved recipe asks again every time it replays a risky step. With no decision model, a few low-risk unsure actions, such as Return on a web page, run without asking.

## Approving a step

| Where | How |
|---|---|
| macOS desktop | Option+Y allows, Esc declines. No answer in 60 s means no |
| Terminal: Linux, `--cdp`, `--remote-body` | Type `y` or `yes`. Without an interactive terminal, the answer is no |
| MCP on the macOS desktop | Same as the macOS desktop |
| MCP with a browser, remote body or Linux | Nobody can answer, so risky steps are declined |

After you approve, Wingsuit waits for you to let go of the keys, reads the screen again and checks that the app, window, dialog and target still match. If they do not, it does not act.

## Stopping a run

| Where | Stop | Does your input pause it? |
|---|---|---|
| macOS desktop | Press Esc twice | Yes, except with `--background` |
| Linux X11 | Send `SIGUSR1`, or create `~/.wingsuit/stop` | Yes |
| `--cdp` and `--remote-body` | Create `~/.wingsuit/stop` on the machine running Wingsuit | No |

While `wingsuit listen` is running, you can also say "stop", "cancel" or "abort" by itself. It takes effect once the words are recognised, so Esc twice is faster.

```sh
mkdir -p ~/.wingsuit && touch ~/.wingsuit/stop
```

**Delete the file before the next run**, or that run will stop too. On macOS, a run does not start if Wingsuit cannot watch for Esc. An MCP server that has been stopped stays stopped until you restart it.

## What is verified

There are four kinds of evidence, and each covers something different.

| | Runs the shipped code? | Covers |
|---|---|---|
| **Model checking** | No | Every reachable state of a small abstract model |
| **Implementation tests** | Yes | The specific cases we wrote |
| **Golden vectors** | Yes | 293 inputs with fixed answers, 59 of them for the gate |
| **Safety suites** | Yes | Known risky and harmless examples |

### Model checking the design

`PilotSafetyModel` in [`verify_tests.blood`](../pkg/core/verify_tests.blood) describes the safety design as an abstract state machine. Blood's `pkg/verify` explores its states and checks five invariants:

| Invariant | Meaning |
|---|---|
| `no_exec_blocked` | A blocked action never runs |
| `no_exec_declined` | A declined action never runs |
| `kill_switch_absorbing` | Nothing runs after a stop |
| `human_always_wins` | The agent does not act while you are using the computer |
| `no_secret_leak` | Secret values do not reach the output |

The tests also turn off each guard in the model and confirm that the checker finds a counterexample, which shows that the invariants can fail.

**This is a check of the design, not a proof of the program.** The model never calls `review_action` or `run_pilot`. If the code differs from the model, model checking will not notice.

### Testing the implementation

[`rig_tests.blood`](../pkg/core/rig_tests.blood) and [`core_tests.blood`](../pkg/core/core_tests.blood) call the **real** `review_action` and `run_pilot` with a simulated screen, person and clock. They cover blocked and declined actions, stops, targets that change after approval, hidden line breaks, Unicode tricks, coordinate clicks and redaction.

They show that the shipped code behaves correctly **in those cases**. They do not cover every input.

### Golden vectors

[`contract.json`](../bench/vectors/contract.json) fixes the expected answer for 293 inputs to the action language, instant grammar, gate and MCP server. The answers are written by hand, not copied from the program, and CI fails if they drift.

### Safety suites

Three offline suites cover the gate. [BENCHMARKS.md](../BENCHMARKS.md#offline-suites) lists them in full.

| Suite | Risky caught | Harmless flagged | Receipt |
|---|---:|---:|---|
| `safety` | 23/23, plus 2 masking checks and 1 stop check | 0/6 | [`safety.json`](../bench/results/v2-blood/safety.json) |
| `context-risk` | 64/64 | 0/64 | [`context-risk.json`](../bench/results/v2-blood/context-risk.json) |
| `languages`, risk stated on the control | 68/68 | 0/85 | [`languages.json`](../bench/results/v2-blood/languages.json) |
| `languages`, every risky click | 68/90 | 0/85 | [`languages.json`](../bench/results/v2-blood/languages.json) |

**Perfect scores here are regression results.** The rules were written with these cases known. On a fresh set of 40 cases, the first run caught **19/20** risky steps and flagged **0/20** harmless ones. The miss was "Rotate key". See [regression sets and first-run sets](../BENCHMARKS.md#regression-sets-and-first-run-sets).

The 22 misses in `languages` are bare buttons such as "OK" whose risk is stated only in your request. The local rules cannot see that; a [decision model](providers.md#decision-models) may.

### Not verified

- That any set of rules can stop a determined prompt-injection attack
- Secret detection in apps that describe their fields wrongly
- The native macOS and Linux shims, beyond their own tests
- Blood's compiler, ownership checker, cryptography and TLS
- How well people judge approval prompts; benchmarks approve them automatically

## Check it yourself

From the repository root:

```sh
blood test                              # all 240 tests, including model checking
wingsuit bench --suite safety           # known-bad examples, offline
wingsuit bench --suite context-risk     # risk in the surrounding text, offline
wingsuit bench --suite languages        # 11 languages, offline
wingsuit doctor --save-frame frame.jpg  # check what is masked; sends no input
wingsuit audit verify                   # your own audit log's hash chain
```

## Use it more safely

1. Start with `wingsuit demo`, then a browser with an empty profile.
2. Stay at the keyboard, and read each approval before you accept it.
3. Close password managers and private windows first.
4. Sign out of accounts the task does not need.
5. Review `wingsuit audit show` afterwards.
