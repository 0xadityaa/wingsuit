# Daytona Cloud

Run the browser in a [Daytona](https://www.daytona.io) sandbox and keep the planner, safety gate, approvals, audit log and model keys on your own machine.

```mermaid
flowchart LR
    subgraph local["Your machine"]
        wingsuit["wingsuit run<br/>planner, gate, audit"]
    end
    subgraph sandbox["Daytona sandbox"]
        body["wingsuit body-server<br/>port 7820"]
        chromium["Chromium<br/>CDP on port 9222"]
    end
    wingsuit -->|HTTPS preview URL| body
    body -->|loopback| chromium
```

> [!WARNING]
> **The body-server token gives full control of the sandbox browser, including running any JavaScript.** The safety gate runs on your machine, so it does not limit someone who calls the server directly. Use a throwaway browser profile, and never sign in to an account you care about.

## Set up a sandbox

You need a Daytona API key and a local Wingsuit build.

**1. Create the sandbox** from your machine:

```sh
export DAYTONA_API_KEY="..."
wingsuit daytona create        # or: create --image IMAGE
wingsuit daytona list          # shows the sandbox ID
```

**2. Install Wingsuit and Chromium inside the sandbox.** Open a terminal there and follow the Linux steps in the [quickstart](../README.md#quickstart). The binary must be a Linux x86-64 build, so a macOS build will not run. Install Chromium with your image's package manager.

**3. Start Chromium** in the sandbox:

```sh
chromium --headless --remote-debugging-port=9222 \
  --user-data-dir="$(mktemp -d)" about:blank
```

**4. Start the body server** in a second sandbox terminal, with a long random token:

```sh
BODY_TOKEN="$(openssl rand -hex 32)"
echo "$BODY_TOKEN"             # copy this to your machine
./dist/wingsuit body-server --port 7820 --token "$BODY_TOKEN" --cdp-port 9222
```

**5. Get the preview address** on your machine:

```sh
wingsuit daytona preview SANDBOX_ID 7820
```

This prints only the URL. For a private sandbox you also need Daytona's own preview token, which its dashboard, SDK or API provides. That token changes when the sandbox restarts.

## Connect

```sh
export PREVIEW_URL="https://..."
export BODY_TOKEN="..."
export PREVIEW_TOKEN="..."

wingsuit see \
  --remote-body "$PREVIEW_URL" \
  --remote-token "$BODY_TOKEN" \
  --remote-header "x-daytona-preview-token: $PREVIEW_TOKEN"
```

If `see` prints the page, use the same three options with `run`, `mcp`, `bench` or `listen`.

| Option | Purpose |
|---|---|
| `--remote-body URL` | The body server's address |
| `--remote-token TOKEN` | The token you gave `body-server` |
| `--remote-header "Name: value"` | Extra headers for the proxy. Separate several with `;`. A value with no name is sent as a bearer token |

`--remote-body` cannot be combined with `--cdp`, `--app`, `--background` or `--linux`.

Tokens passed as options can appear in your shell history and process list. Use short-lived ones.

## Run a benchmark

Serve the test pages **inside the sandbox**, because its browser is what loads them:

```sh
python3 -m http.server 8000 --bind 127.0.0.1 --directory bench/fixtures
```

Then run the suite on your machine. `--fixture-url` is the address as the sandbox sees it:

```sh
wingsuit bench --suite hangar --models claude-cli:haiku \
  --modes classic,wingsuit,replay \
  --remote-body "$PREVIEW_URL" \
  --remote-token "$BODY_TOKEN" \
  --remote-header "x-daytona-preview-token: $PREVIEW_TOKEN" \
  --fixture-url http://127.0.0.1:8000/hangar.html \
  --out dist/hangar.json
```

For MiniWoB++, you need the dataset in both places: the sandbox serves the pages, and `--dataset-dir` on your machine lists the tasks. The paths are in [BENCHMARKS.md](../BENCHMARKS.md#miniwob-1).

Timings include the network between you and the sandbox. Receipts do not record that a run used Daytona, so note it yourself.

### REAL v2 does not run here

REAL v2's hosted sites, at `evals-*.vercel.app`, reset outbound TLS connections from inside the Daytona sandbox (`ERR_CONNECTION_RESET`). We therefore have no v2 receipt for it. The harness is ready for a network with direct access to Vercel.

## Sandbox commands

| Command | What it does |
|---|---|
| `wingsuit daytona status` | Check the connection to Daytona |
| `wingsuit daytona list` | List sandboxes |
| `wingsuit daytona create [--image IMAGE]` | Create a sandbox |
| `wingsuit daytona exec ID COMMAND…` | Run a command in a sandbox |
| `wingsuit daytona preview ID PORT` | Print the preview URL for a port |
| `wingsuit daytona delete ID` | Delete a sandbox |

These commands use the Daytona API at `app.daytona.io`, and remove your API key from anything they print.

## Stop and clean up

To stop a run, create the stop file on **your** machine, not in the sandbox:

```sh
mkdir -p ~/.wingsuit && touch ~/.wingsuit/stop
rm ~/.wingsuit/stop            # before the next run
```

When you finish, delete the sandbox so that it stops costing money and its tokens stop working:

```sh
wingsuit daytona delete SANDBOX_ID
```

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| 401 | Wrong `--remote-token`, or a missing or expired Daytona preview token |
| 403 | Something added an `Origin` header; the body server refuses all of them |
| Connected, but no page | Chromium is not running, or `--cdp-port` does not match |
| Fixture page does not load | The file server is running on your machine instead of in the sandbox |
| Binary does not start | It was built for macOS, or the sandbox lacks the X11 libraries |

See [SECURITY.md](../SECURITY.md#body-server) for how the body server is protected.
