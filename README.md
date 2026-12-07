# Lintel

**Your AI coding sessions, at a glance, in the MacBook notch.**

Lintel sits in the notch and watches the Claude Code and Codex sessions running on your Mac.
You see how many are working, which one has finished, and which one is waiting for you —
and one click takes you straight to it.

![Lintel open: sessions that need you, active and finished, with usage meters](docs/open.png)

Collapsed, it is just the notch, with the camera left alone in the middle:

- **Left of the camera**: a grid that moves while anything works, with how many sessions do.
  At rest, a ring for the plan limit closest to running out — grey with plenty left, amber
  with a number from 80 %, red from 95 %, and the time to reset once it is used up.
- **Right of the camera**: how many sessions need you and how many have finished (loops, when
  nothing is waiting).
- **Under the notch**: a faint glow while something works, in the limit's colour — silver,
  amber from 80 %, red from 95 %.

![Lintel collapsed in the notch](docs/collapsed.png)

When a session finishes or starts waiting for you, a short banner drops out of the notch. A
finished one draws a check and sends a run of light around the notch's edge; a command that
waits for approval is shown whole, with **Deny** and **Allow** right there:

![Lintel banner for a finished session](docs/peek.png)

Tick **Parallel** and two widgets open beside the notch: the whole last answer of the session
you point at, and your own notes and todos:

![Lintel parallel view: the answer on the left, notes on the right](docs/parallel.png)

<sub>Images are rendered from the app's own views with sample sessions (`Lintel --demo docs`).</sub>

## Features

- **Live status** of every local session: working, needs you, finished, idle.
- **One click to jump back** to the exact session — the Claude desktop app, the Codex app,
  or the terminal a CLI session runs in.
- **Last message preview** under each session, or the command it is about to run.
- **A heads-up when something finishes or needs you**: a short banner drops out of the notch,
  light runs around its edge and a sound plays (the sound is skipped when that app is already
  in front; the bell turns it off).
- **Limits where you look**: the closed notch shows the plan limit closest to running out and
  warns in colour before you hit it.
- **Read the answer without opening the chat**: in parallel view the left widget shows the
  whole last message of the session under your pointer (tool calls left out).
- **Find a session**: press `⌘F` (or `⌃F`) while the panel is open and type a few letters
  of its title, project or last message. Idle sessions are found too. `esc` puts the
  search away.
- **Notes, todos and pins**: right-click a session to pin it or write a note or a todo on it.
  Move a note to Apple Notes, paste it into the chat it belongs to, or start a new Claude chat
  with it. Notes stay in `~/Library/Application Support/Lintel/notes.json` on your Mac.
- **Loops in purple**: a session that keeps waking itself up (`/loop`, a scheduled task) gets
  its own group, shows when its next run is due, and does not ring "finished" after every turn.
- **Pull requests** (optional): your open pull requests and the ones waiting for your review,
  with checks and review state. Needs the [GitHub CLI](https://cli.github.com) (`gh`), signed in.
- **Quick actions** on a Claude session (right-click): set a goal for it (`/goal`), move it to
  the cloud, or start a new chat in its folder. A running chat cannot be typed into from
  outside, so the first two copy the message, open the chat and tell you to paste:

  ![Lintel hint after a quick action](docs/toast.png)
- **Allow / Deny from the notch** for Claude Code permission prompts (optional, see below):
  in the banner that drops down, or in the open panel. Allow in the banner takes no click for
  its first moment, so a click already on its way cannot approve a command.
- **Usage meters** for Claude and Codex plan limits (5-hour and weekly), with time to reset.
- **Keyboard control**: `⌃⌥N` opens the list — `↑` `↓` select, `↩` open, `⌘Y` allow,
  `⌘N` deny, `⌘F` search, `esc` close.
- **On and off**: `⌃⌥L` hides Lintel down to the bare notch and brings it back; light runs
  around the notch's edge as it does. Off, nothing drops down, sounds or opens.
- **It answers the pointer**: the notch's edge lights up as the pointer comes close, before
  the panel opens.
- Tiny footprint: no Dock icon, under 1% CPU. Works on Macs without a notch too
  (it shows a small pill at the top of the screen).

Supported today: **Claude Code** (desktop app and CLI) and **Codex** (desktop app and CLI).

## Requirements

- macOS 14 Sonoma or later
- Xcode command line tools (`xcode-select --install`) to build it

## Install

```bash
git clone https://github.com/JOPPA5/lintel.git
cd lintel
./build.sh --install
```

This builds `Lintel.app`, copies it to `/Applications` and starts it. Look at your notch.

To start it with your Mac, open the panel and tick **Login**.

The Claude usage meter is off until you click it in the panel. When you turn it on, macOS
asks whether Lintel may read the keychain item **Claude Code-credentials** — that is how it
shows your Claude usage. Enter your Mac password and choose **Always Allow**. Builds are
signed ad hoc, so macOS asks again after every rebuild; right-click the meter to turn it off.
Nothing else in Lintel touches the keychain.

## Approve permission prompts from the notch (optional)

Claude Code can ask Lintel before showing its own permission dialog. To turn it on, add this
to `~/.claude/settings.json` (merge it into an existing `"hooks"` key if you have one):

```json
{
  "hooks": {
    "PermissionRequest": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "/Applications/Lintel.app/Contents/MacOS/Lintel --hook",
            "timeout": 60
          }
        ]
      }
    ]
  }
}
```

Then a waiting session shows **Allow** and **Deny** in the notch. Good to know:

- Clicking the row itself (instead of Allow/Deny) hands the prompt back to Claude and opens
  the session.
- If Lintel is not running, or you do not answer within 55 seconds, Claude simply asks you
  the usual way. Lintel never answers on its own.
- The hook talks to Lintel over a local socket that only your user account can open.
- Codex approvals are not supported yet: Codex does not expose them anywhere Lintel can read.

## Privacy

Lintel runs entirely on your Mac and only **reads** files that Claude Code and Codex already
keep in your home folder (`~/.claude` and `~/.codex`). It never changes them, collects no
analytics and sends nothing anywhere — with one exception: to show the Claude usage meter it
asks Anthropic's API for your plan usage, using the sign-in Claude Code already has.
Codex usage is read from local files. The pull request list, if you turn it on, asks GitHub
through your own `gh` command line tool. Both are off until you click them in the panel.

## Troubleshooting

- **A session is missing.** Lintel shows live Claude Code sessions and Codex threads active in
  the last 6 hours. Idle ones are folded under *Idle*.
- **Clicking a Claude CLI session does nothing.** Lintel brings forward the app the CLI runs in;
  some terminal multiplexers hide that from macOS.
- **The Claude meter says "sign-in expired".** Open Claude Code once so it refreshes its sign-in.
- **Debug:** `/Applications/Lintel.app/Contents/MacOS/Lintel --dump` prints everything Lintel
  sees.

## How it works

| | Status | Preview | Open |
|---|---|---|---|
| Claude Code | `~/.claude/sessions/<pid>.json` | the session transcript | `claude://code/continue?session=…`, or the terminal for CLI sessions |
| Codex | `~/.codex/state_5.sqlite` + turn events in each thread's log | the thread's log | `codex://threads/<id>` |

These are internal formats of Claude Code and Codex, not public APIs, so an update to either
app can break detection until Lintel catches up. Issues and pull requests are welcome.

## Development

```bash
./build.sh --run                           # build and run from ./build
./build.sh --install                       # build, copy to /Applications, run
.build/release/Lintel --snapshot out.png   # render the open panel (your sessions) to a PNG
.build/release/Lintel --demo docs          # re-render the README images (sample data)
LINTEL_DEBUG=1 .build/release/Lintel       # keep the panel open and log its state
```

Swift Package, SwiftUI + AppKit, no dependencies.

## License

[MIT](LICENSE)

---

Lintel is an independent project. It is not affiliated with or endorsed by Anthropic or
OpenAI. Claude and Claude Code are trademarks of Anthropic; Codex is a trademark of OpenAI.
