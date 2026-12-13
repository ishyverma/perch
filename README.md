<img src="docs/icon.png" width="96" alt="">

# Perch

Your AI coding agents, in the Mac notch. **[Download](https://perchnotch.vercel.app)**

Perch is a native macOS app that hangs a small strip under the notch while agents are running. Hover over it to see every agent, what it is doing, and how much of each plan is left. It is free, with every feature included.

## What it does

- **Agents.** Shows each running agent, its project and its current step. Click one to go to its window.
- **Alerts.** A drop falls out of the notch when an agent finishes or needs a reply, with a sound of its own.
- **Limits.** Every account, when it resets, and when it will run dry at the current pace.
- **Same-file warning.** Says so when two working agents edit the same file.
- **Replay.** Plays back what every agent did while you were away, or today.
- **Skills.** Every skill installed for Claude Code and Codex, by source.
- **Macs and teams.** Shows the agents on your other Macs and your team's. Off until you turn it on, and any agent can stay private.

| Agent | What Perch can see |
| --- | --- |
| Claude Code, Codex | Current step, model, tokens in context, and when it needs you |
| Cursor and Antigravity apps | Whether an agent is working |
| OpenCode app | That it is open |
| Gemini, Antigravity, Cursor CLI, Grok, Hermes, OpenCode, Amp, Copilot | That it is running in a terminal |

## Build it

You need macOS 14 or later, an Apple silicon Mac, and Xcode or the Command Line Tools (`xcode-select --install`).

```bash
./build.sh --run
```

The app lands in `dist/Perch.app`. Run the tests with `./test.sh`, and make a disk image with `scripts/make-dmg.sh`. Without an Apple Developer certificate the disk image is not notarized, so macOS asks whoever opens it to allow it in System Settings. [docs/RELEASING.md](docs/RELEASING.md) covers signing and notarizing.

Signing in goes through [perchnotch.vercel.app](https://perchnotch.vercel.app). To build an app that never contacts it, run `PERCH_SITE_URL=none ./build.sh`. That leaves out other Macs and teams, and keeps everything else.

## Privacy

Perch reads files that agents already keep on your Mac. It makes no network requests until you sign in, which is needed only for other Macs and teams, and it has no analytics.

If you sign in, it checks in about once a day. If you also turn on sharing, it sends which agents run, their model, the project folder's name, their state and times, and how many files and tokens they used. Task titles are sent only if you turn them on too. Prompts, replies, code and file names are never sent.

Claude limits are off until you click **Connect**. That changes one value in Claude Code's `settings.json`, the status line command. Your own status line keeps running, a backup is kept in `~/Library/Application Support/Perch`, and turning it off puts the file back exactly as it was.

## Good to know

- Claude's session files are not documented by Anthropic, so an update to Claude Code can break what Perch shows.
- On a display without a notch, Perch draws its own and hides it when nothing is running.
- `dist/Perch.app/Contents/MacOS/Perch --dump` prints every session Perch can see, and `--version` prints which version it is.

## Credits

Third-party code and logos are listed in [THIRD_PARTY.md](THIRD_PARTY.md). Agent names and logos belong to their companies. Perch is not affiliated with any of them.
