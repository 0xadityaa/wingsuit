# Contributing

Thanks for helping with Wingsuit. For anything larger than a small fix, open an issue first so we can agree on the approach. Report security problems [privately](SECURITY.md#report-a-vulnerability).

## Set up

You need macOS 15 or later on Apple Silicon with the Xcode Command Line Tools, or Linux x86-64 with glibc 2.27 or later and Clang 16 or later.

On Debian or Ubuntu:

```sh
sudo apt-get install clang libx11-dev libxtst-dev libxext-dev xvfb xauth
```

Install Blood. The workspace pins **v0.0.27**, and Blood fetches that version if you have another:

```sh
curl -fsSL https://blood-lang.org/install.sh | sh
export PATH="$HOME/.blood/bin:$PATH"
blood --version
```

To avoid piping a script to a shell, download v0.0.27 from [Blood's releases](https://github.com/anomalyco/blood/releases/tag/v0.0.27) and check it against the SHA-256 values in our [CI workflow](.github/workflows/ci.yml).

## Build and test

Run these before every pull request:

```sh
blood check
blood lint          # must print "ok: 0 lint findings"
blood test
mkdir -p dist
blood build cli.main --release -o dist/wingsuit
```

`blood test -k NAME` runs matching tests. The full suite has 338 tests, and all pass on macOS. The last Linux x86-64 run was on a Wave 8 build, with 235 passes and one macOS-only skip.

If you changed native code or the build, also run:

```sh
./dist/wingsuit --version
./dist/wingsuit demo
for suite in speed safety everyday context-risk languages scroll-matrix; do
  ./dist/wingsuit bench --suite "$suite"
done
```

Check the C shims from either system. **On a Mac this checks only the Linux stub:** the real X11 code needs the X11 headers, so Linux CI compiles it.

```sh
for shim in pkg/platform_linux/shim/wingsuit_linux.c pkg/platform_mac/shim/wingsuit_mac_stub.c; do
  clang -std=c99 -Wall -Wextra -Werror -pedantic -fsyntax-only -Ipkg/platform_linux/shim "$shim"
done
```

## Golden vectors

[`bench/vectors/contract.json`](bench/vectors/contract.json) holds 384 inputs with the answers we expect from the action language, instant grammar, gate, safety rules, workflows, events and MCP server. `blood test` runs them, and CI checks that the file is up to date:

```sh
python3 -B bench/vectors/generate_vectors.py           # rewrite contract.json
python3 -B bench/vectors/generate_vectors.py --check   # fail if it is out of date
```

Add cases to the script, not the JSON. Write the expected answer by hand. If the code disagrees, decide which is wrong before you change either.

## Keep tests off your desktop

**Automated tests must never click, type or capture on a developer's real Mac.** Your own apps, messages and passwords are on that screen.

- Use the simulated environment, stub services and virtual clock.
- Test platform code with bad arguments, stopped runs and pure functions, as [`mac_tests.blood`](pkg/platform_mac/mac_tests.blood) does.
- Do not call `doctor --request`, `doctor --save-frame`, `run`, `point`, `chat`, `see`, `listen`, `live`, `mcp` or `daemon` against the real desktop from a test. `--dry-run` sends no input but still reads the screen.
- Give tests a temporary `HOME`, so they never touch your own `~/.wingsuit`.
- For a manual check, use a disposable app or a browser with an empty profile, and stay at the keyboard with Esc-Esc ready.
- Run anything that needs a live browser in a separate profile or on Daytona.

## Test on Daytona

Use a [Daytona](https://www.daytona.io) sandbox to test Linux, or to run live browser suites away from your machine.

1. Set `DAYTONA_API_KEY`.
2. Create a sandbox with `wingsuit daytona create`.
3. Inside it, install the Linux packages and Blood, then run the commands above.
4. For browser suites, follow [docs/daytona-cloud.md](docs/daytona-cloud.md).
5. Delete the sandbox with `wingsuit daytona delete ID`.

Never commit sandbox IDs, preview URLs or tokens.

## Code guidelines

- **Keep `core` free of system access.** New system work belongs behind a service, with its layer in a platform, browser or model package.
- **Grant the fewest capabilities.** Explain any new grant or FFI use in the pull request.
- **Send every action through the gate.** Do not add a path from a model, recipe or tool to `Environment` that skips `review_action`.
- **Fail closed.** If a safety check cannot finish, block or ask.
- **Make a new option a field** in `RunArgs` or `PilotConfig`, not a new layer. Each new combination of layers compiles the run loop again. The release binary is 9,695,061 bytes; say in the pull request if yours grows it noticeably.
- **Treat saved and imported files as untrusted.** Parse them again, and never store a key in `config.json`.
- **Keep the interfaces stable.** Add fields to the JSON from `doctor`, `apps`, `--events-json` and the daemon, but do not rename them.
- **Put `@budget(max_heap_allocs: 0)` on a test wrapper** when a hot path must not allocate.

## Safety changes

A change to the gate, approvals, masking, interrupts or audit log needs:

- a test that fails without the change and runs the real `review_action` or `run_pilot` code
- a new case in the safety suite if it covers a new kind of attack
- an update to the model in [`verify_tests.blood`](pkg/core/verify_tests.blood) if the design changed
- no edits to a fresh evaluation set in [`core_tests.blood`](pkg/core/core_tests.blood) to make it pass: add new cases, and never fix a miss by adding its words to a list
- matching edits to [SECURITY.md](SECURITY.md) or [docs/safety-and-verification.md](docs/safety-and-verification.md)

## Benchmark changes

- Commit the raw JSON receipt with any new number.
- Copy numbers from the receipt, and state the model, run count and setup.
- Report failures and rounds that got worse.
- Say whether a safety set was seen before the rules were written. Once it has been, it is regression coverage.
- Do not tune a prompt to one benchmark task or change a grader to turn a failure into a pass.

## Pull requests

- Keep each pull request to one change.
- Say what changed, why, and how you tested it, including the platform.
- Make sure CI passes on macOS and Linux. It also packs both binaries and writes a `SHA256SUMS` file.
- Update the docs and [CHANGELOG.md](CHANGELOG.md) when behaviour changes.
- Use the logo files in [`brand/`](brand) as they are; do not redraw them in docs.
- Leave out secrets, personal paths, private hostnames and screenshots of personal data.

Contributions are released under the [MIT License](LICENSE).
