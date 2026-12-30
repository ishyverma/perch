<img src="docs/icon.png" width="96" alt="">

# Perch

Your AI coding agents, in the Mac notch. **[Download](https://perchnotch.vercel.app)** or see [what is new](https://perchnotch.vercel.app/changelog)

Perch is a native macOS app that hangs a small strip under the notch while agents are running. Hover over it to see every agent, what it is doing, and how much of each plan is left. It is free, with every feature included.

## What it does

- **Agents.** Shows each running agent, its project and its current step. Click one to go to its window.
- **Alerts.** A drop falls out of the notch when an agent finishes or needs a reply, with a sound of its own.
- **Allow or deny.** When Claude Code asks permission, the notch shows the exact command or edit. Answer there or in the terminal, whichever you reach first. Off until you turn it on.
- **What it did.** A finished agent shows its last message, the lines it changed and whether its tests passed. Reply from the same place.
- **Write to any agent.** One line in the notch reaches the agent you choose, everyone who is ready, or a new session. A busy agent gets your message when it is done.
- **Questions and plans.** Answer what Claude Code asks, and approve its plans or say what to change.
- **Limits.** Every account, when it resets, and when it will run dry at the current pace. They are there when Perch opens, with no message needed. The agent you use most comes first, or the one you choose.
- **Start here.** Opens a terminal on the Claude or Codex account with the most room left.
- **Going nowhere.** Says so when an agent's command keeps failing, or it has been quiet for 10 minutes.
- **Back from a limit.** When a limit that stopped an agent resets, one click carries on, or Perch does it for you.
- **Your day as a picture.** How long your agents worked, to copy or save. Also by the week.
- **A companion.** A bird, cat, frog, ghost or robot. It is busy while agents work, sleeps when they are done, and panics when a limit is nearly gone.
- **Your way.** Dark or light, four sets of sounds, quiet hours, and keeping the Mac awake while agents work.
- **Keyboard.** Control-Option-P opens the notch. Arrows choose an agent, Return goes to it, and Command-Return or Command-Delete answers a request.
- **Same-file warning.** Says so when two working agents edit the same file.
- **Replay.** Plays back what every agent did while you were away, or today.
- **Skills.** Every skill installed for Claude Code and Codex, by source.
- **Macs and teams.** Shows the agents on your other Macs and your team's. Off until you turn it on, and any agent can stay private.

| Agent | What Perch can see |
| --- | --- |
| Claude Code, Codex | Current step, model, tokens in context, and when it needs you |
| Antigravity command (`agy`) | What it is doing, and its limits, once you connect it |
| Cursor and Antigravity apps | Whether an agent is working. They do not say when they finish, so Perch works it out from a minute of silence |
| OpenCode app | That it is open |
| Gemini, Cursor CLI, Grok, Hermes, OpenCode, Amp, Copilot | That it is running in a terminal |

## Build it

You need macOS 14 or later, an Apple silicon Mac, and Xcode or the Command Line Tools (`xcode-select --install`).

```bash
./build.sh --run
```

The app lands in `dist/Perch.app`. Run the tests with `./test.sh`, and make a disk image with `scripts/make-dmg.sh`. Without an Apple Developer certificate the disk image is not notarized, so macOS asks whoever opens it to allow it in System Settings. [docs/RELEASING.md](docs/RELEASING.md) covers signing and notarizing.

Signing in goes through [perchnotch.vercel.app](https://perchnotch.vercel.app). To build an app that never contacts it, run `PERCH_SITE_URL=none ./build.sh`. That leaves out other Macs and teams, and keeps everything else.

## Privacy

Perch reads files that agents already keep on your Mac. It makes no network requests of its own until you sign in, which is needed only for other Macs and teams, and it has no analytics.

For your limits, it asks the `codex` command and, once you connect them, `claude` and `agy`. Each answers with its own sign-in, which Perch never sees, and asking uses nothing up. The last answers are kept in `~/Library/Application Support/Perch/limits.json`.

If you sign in, it checks in about once a day. If you also turn on sharing, it sends which agents run, their model, the project folder's name, their state and times, and how many files and tokens they used. Task titles are sent only if you turn them on too. Prompts, replies, code and file names are never sent.

Claude limits are off until you click **Connect**. That changes one value in Claude Code's `settings.json`, the status line command. Your own status line keeps running, a backup is kept in `~/Library/Application Support/Perch`, and turning it off puts the file back exactly as it was. Antigravity limits work the same way, in `~/.gemini/antigravity-cli/settings.json`.

Allow or Deny from the Notch adds one `PermissionRequest` hook to the same Claude Code file. Requests go to Perch through a socket only your user account can open, and are never saved or sent anywhere. Nothing is allowed without your click, and if Perch is closed Claude asks in the terminal as usual.

How long each agent worked, with project names, is kept for 30 days in `~/Library/Application Support/Perch/usage.json`. It stays on your Mac.

Replies are typed for you in tmux, Terminal, iTerm, Ghostty and cmux. macOS asks for your permission the first time, except in tmux. In other terminals, the reply is copied for you to paste.

## Good to know

- Claude's session files, and the way Perch asks it for limits, are not documented by Anthropic, so an update to Claude Code can break what Perch shows.
- On a display without a notch, Perch draws its own and hides it when nothing is running.
- `dist/Perch.app/Contents/MacOS/Perch --dump` prints every session Perch can see, `--limits` what each agent says is left, and `--version` prints which version it is.

## Credits

Third-party code and logos are listed in [THIRD_PARTY.md](THIRD_PARTY.md). Agent names and logos belong to their companies. Perch is not affiliated with any of them.
