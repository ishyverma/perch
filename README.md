<img src="docs/icon.png" width="96" alt="">

# Perch

Your AI coding agents, in the Mac notch.

Perch is a native macOS app that hangs a small strip under the notch while agents are running. Hover over it to see every agent, what it is doing, and how much of your plan is left.

This repository is the free version. Every feature listed here works without an account.

## What it does

- **Agents.** Shows each running agent, its project and its current step. Click one to go to its window.
- **Alerts.** A drop falls out of the notch when an agent finishes or needs a reply, with a short sound.
- **Limits.** What is left on your Claude or Codex plan, and when it resets.
- **Skills.** Every skill installed for Claude Code and Codex, by source. Click one to show it in Finder.

| Agent | What Perch can see |
| --- | --- |
| Claude Code, Codex | Current step, model, tokens in context, and when it needs you |
| Cursor app | Whether an agent is working |
| Gemini, Antigravity, Cursor CLI, Grok, Hermes, OpenCode, Amp, Copilot | That it is running in a terminal |

## Build it

You need macOS 14 or later, an Apple silicon Mac, and Xcode or the Command Line Tools (`xcode-select --install`).

```bash
./build.sh --run
```

The app lands in `dist/Perch.app`. Run the tests with `./test.sh`, and make a disk image with `scripts/make-dmg.sh`. The disk image is not notarized, so macOS asks whoever opens it to allow it in System Settings.

## Privacy

Perch reads files that agents already keep on your Mac. It makes no network requests and has no analytics.

Claude limits are off until you click **Connect**. That changes one value in Claude Code's `settings.json`, the status line command. Your own status line keeps running, a backup is kept in `~/Library/Application Support/Perch`, and turning it off puts the file back exactly as it was.

## Good to know

- Claude's session files are not documented by Anthropic, so an update to Claude Code can break what Perch shows.
- On a display without a notch, Perch draws its own and hides it when nothing is running.
- `dist/Perch.app/Contents/MacOS/Perch --dump` prints every session Perch can see.

## Credits

Third-party code and logos are listed in [THIRD_PARTY.md](THIRD_PARTY.md). Agent names and logos belong to their companies. Perch is not affiliated with any of them.
