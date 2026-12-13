---
name: sandbox
description: Use sandboxes from inside a sandbox. Covers sandbox/boat-dev lifecycle, self/current aliases, SSH, desktop, prompts, event reading, file copy, port forwarding, hosted services, QA, scraping, desktop/browser work, and small multi-Sandbox orchestration.
---

# Boat

Boat gives you cloud sandboxes that can run code, host services, expose desktops, and run agent-assisted work. Use the installed CLI:

```bash
boat list
```

On dev images the binary is usually:

```bash
boat-dev list
```

When unsure, use the binary already shown in the SSH banner or available on `PATH`.

## Identity Aliases

Use explicit sandbox IDs for durable scripts:

```bash
boat-dev info bx_234abcd
```

Use `self` inside a sandbox to target the sandbox you are currently in:

```bash
boat-dev info self
boat-dev events self
boat-dev prompt self --provider codex "Summarize this repository."
```

Use `current` to target the last sandbox created or forked from this shell. Shell integration parses the successful `new`, `start`, or `fork` output and updates:

```bash
BOAT_CURRENT_ID       # prod sandbox
BOAT_DEV_CURRENT_ID   # dev boat-dev
```

Typical flow:

```bash
boat-dev new
boat-dev ssh current
boat-dev fork current
boat-dev desktop current
```

`current` is shell-scoped and is not stored on disk. If it is missing, create or fork a sandbox in that shell, or use the explicit `bx_...` ID from `boat-dev list`.

## Basic Lifecycle

Create one sandbox:

```bash
boat-dev new
```

Create with a shorter TTL:

```bash
boat-dev new --ttl 1800
```

List sandboxes:

```bash
boat-dev list
boat-dev --json list
```

Inspect one sandbox:

```bash
boat-dev info current
boat-dev --json info current
```

Stop, resume, or delete:

```bash
boat-dev stop current
boat-dev resume current
boat-dev delete current
```

Check account limits before creating a batch:

```bash
boat-dev limits
boat-dev --json limits
```

Keep parallel workflows small. Do not create more than 20 Sandboxes from automation unless the user explicitly asks and limits allow it.

## SSH And Files

Open a shell:

```bash
boat-dev ssh current
```

Copy a file into a Sandbox:

```bash
boat-dev scp ./README.md current:/home/user/README.md
```

Copy a directory:

```bash
boat-dev scp -r ./app current:/home/user/app
```

Copy logs back:

```bash
boat-dev scp current:/home/user/app/server.log ./server.log
```

Use `self` for nested Boat workflows:

```bash
boat-dev scp self:/home/user/report.txt ./report.txt
```

## Agent Prompts

Send work to the sandbox's configured agent provider:

```bash
boat-dev prompt current --provider codex "Run the tests and report failures."
```

Choose model and reasoning effort when needed:

```bash
boat-dev prompt current --provider codex --model gpt-5.4 --reasoning-effort high "Investigate this flaky test."
```

Claude is accepted as `claude` or `claude-code`:

```bash
boat-dev prompt current --provider claude "Review the last commit for regressions."
```

Read events once:

```bash
boat-dev events current
```

Follow events:

```bash
boat-dev events current --follow
```

Interrupt active work:

```bash
boat-dev interrupt current
```

## Desktop, Browser, And QA

Open a sandbox desktop:

```bash
boat-dev desktop current
```

Inside the sandbox, drive the desktop with the `computer` tools (screenshots, clicks,
typing, scrolling, launching apps). They are registered as an MCP server on every
harness, so they are ordinary tools; no CLI and no skill to invoke. To put a page
on the screen first:

```bash
google-chrome --no-sandbox http://localhost:3000
```

QA workflow:

```bash
boat-dev new
boat-dev scp -r ./app current:/home/user/app
boat-dev ssh current
```

Inside the Sandbox:

```bash
cd /home/user/app
npm install
npm run dev -- --host 0.0.0.0 --port 3000
```

From another local terminal:

```bash
boat-dev desktop current
boat-dev forward current --remote 3000 --local 3000
```

Then test in the desktop browser and from the local forwarded URL.

## Hosting Services

Inside a sandbox, use `host` to expose a service with a public HTTPS URL:

```bash
cd /home/user/app
npm run dev -- --host 0.0.0.0 --port 3000
host 3000 --title "App preview"
host list
host url 3000
```

Hide a hosted port:

```bash
host hide 3000
```

A server on `0.0.0.0` needs no flag. For a server on `localhost`, `127.0.0.1` or `::1` only (Vite's default), add `--localhost`: the sandbox relays the URL to it.

```bash
npm run dev -- --port 5173
host 5173 --localhost
```

Use `boat-dev forward` when you want a local tunnel instead of a public URL:

```bash
boat-dev forward current --remote 3000 --local 3000
```

Use `host` when collaborators or browser-based QA need a stable HTTPS URL.

## Parallel Sandboxes

Create a small test fleet:

```bash
for i in 1 2 3; do
  boat-dev new --ttl 1800
done
boat-dev list
```

Collect IDs:

```bash
boat-dev --json list | jq -r '.sandboxes[].id'
```

Run the same prompt on up to a few sandboxes:

```bash
for id in $(boat-dev --json list | jq -r '.sandboxes[0:3][].id'); do
  boat-dev prompt "$id" --provider codex "Run smoke tests and write /home/user/smoke.txt." &
done
wait
```

Fetch outputs:

```bash
mkdir -p smoke-results
for id in $(boat-dev --json list | jq -r '.sandboxes[0:3][].id'); do
  boat-dev scp "$id:/home/user/smoke.txt" "smoke-results/$id.txt" || true
done
```

Stop the fleet when done:

```bash
for id in $(boat-dev --json list | jq -r '.sandboxes[0:3][].id'); do
  boat-dev stop "$id"
done
```

## Forking

Fork a sandbox to preserve the source and branch into a new environment:

```bash
boat-dev fork current
boat-dev ssh current
```

Because `current` updates after a successful fork, the second command enters the fork, not the source.

Use fork for:

- trying a risky migration while keeping the original Boat intact
- splitting QA between browsers or OS-level settings
- comparing two dependency versions
- making a hosting copy while the original continues agent work

Example:

```bash
boat-dev new
boat-dev prompt current --provider codex "Prepare the app and leave it runnable on port 3000."
boat-dev fork current
boat-dev prompt current --provider codex "Change the theme and run visual QA."
boat-dev desktop current
```

## Hybrid Agent And Hosting Workflow

Use the agent to prepare the app, then host it:

```bash
boat-dev new
boat-dev prompt current --provider codex "Install dependencies, run tests, and start the app on port 3000."
boat-dev ssh current
```

Inside the Sandbox:

```bash
host 3000 --title "QA preview"
host url 3000
```

Keep an event stream open while testing:

```bash
boat-dev events current --follow
```

## Scraping And Browser Automation

For scraping or browser-heavy work, use a sandbox desktop plus Chrome:

```bash
boat-dev new
boat-dev desktop current
boat-dev ssh current
```

Inside:

```bash
google-chrome --no-sandbox
python3 -m venv .venv
. .venv/bin/activate
pip install playwright
python -m playwright install chromium
```

Keep scraping within the target site's rules and rate limits. Use small test runs first.

## Multiplayer Or Networked Apps

For TCP web apps, prefer `host` or `forward`.

For UDP or custom protocols, first check the app's requirements and firewall behavior. Sandboxes are full Linux machines, so you can run the server process, inspect listeners, and open app-level ports where the platform supports it. For browser-playable multiplayer games, exposing the HTTP/WebSocket frontend through `host` is usually simpler:

```bash
npm run dev -- --host 0.0.0.0 --port 3000
host 3000 --title "Multiplayer test"
```

For multi-client testing, fork sandboxes or open multiple desktop sessions:

```bash
boat-dev fork current
boat-dev desktop current
```

## JSON And Automation

Prefer JSON in scripts:

```bash
boat-dev --json list | jq .
boat-dev --json info current | jq '.sandbox.state'
boat-dev --json limits | jq '.currentLimits'
```

Do not parse colored human output. Use explicit IDs in long-running scripts; use `current` only when shell-scoped behavior is intended.

## Safety

- Check `boat-dev limits` before creating batches.
- Keep automated batches at 20 Sandboxes or fewer.
- Stop or delete sandboxes when work is done.
- Keep public `host` URLs private unless intended for sharing.
- Use `self` only inside a sandbox.
- Use `current` only after this shell has created or forked a sandbox.
