# SetRadio for agents

SetRadio is a macOS menu-bar player for long DJ sets from YouTube (audio only, 10–20 h cached ahead).
People use the menu-bar icon. Agents use the `setradio` CLI, which talks to the running app over a
Unix socket that only this user can open (`~/Library/Application Support/SetRadio/control.sock`). It has no network port.

## Contract

- `setradio <command> [args]` prints **plain text** for people and agents. List lines show the 11-character video id,
  duration, title and channel. Errors go to stderr as `error: ...`.
- Add `--json` for scripts: `{"ok": true, "result": ...}` or `{"ok": false, "error": "..."}`.
- Exit code: `0` ok, `1` command error, `2` app not reachable. If the app is not running, the CLI starts it
  (only for the real data folder, never when `SETRADIO_HOME` is set).
- Only one instance runs per data folder, and only one menu-bar app runs in total. Extra launches exit at once.
- `setradio help` lists every command with its arguments (it is answered locally).
- IDs are 11-character YouTube video IDs. Wherever an ID is accepted, a URL works too (watch, youtu.be, `?si=` share links).
- **Quote URLs** in the shell (`"https://...?v=..."`), because zsh treats `?` as a wildcard.
- `next`, `playnow`, `seed` and `search` call YouTube and can take 5–60 s. They return when the work is done.

## Commands

| Command | Purpose |
|---|---|
| `status` | playing, current set (id, title, position_s, duration_s, loved), cached_hours, queue_count, activity |
| `queue [n]` / `history [n]` / `candidates [n]` | the downloaded queue in order / recent plays with flags / scored pool not yet downloaded |
| `seeds` | config seeds, playlists, playlist sets, loved, recently finished |
| `play` `pause` `toggle` `skip` | transport |
| `seek <s>` / `jump <±s>` | absolute / relative position in the current set |
| `next <url>` | download the set and play it after the current one (makes it a loved seed) |
| `playnow <url>` | like `next`, then switch to it |
| `seed <url>` | steer: video → loved seed and its 2 best matches queued next; playlist → all its sets become seeds |
| `love [id]` / `unlove <id>` | strong seed (default: the current set) |
| `ban [id]` / `unban <id>` | never play or seed from it (default: the current set, which also skips) |
| `remove <id>` / `move <id> <index>` | curate the queue (0 = next up) |
| `search <query>` | YouTube search filtered to sets. Does not queue anything. |
| `config [key [json]]` | read config, or set a key live (for example `config maxCachedHours 12`) |
| `refill` / `log [n]` / `quit` | run the cache loop now / tail the log / save and quit |

## Recipes

```bash
# What's playing
setradio status

# Queue the top 3 search hits next, best first
setradio search "ben böhmer live set" --json | jq -r '.result[:3][].id' | tail -r | xargs -n1 setradio next

# Ban everything queued from one channel
setradio queue 100 --json | jq -r '.result[] | select(.channel=="Some Channel") | .id' | xargs -n1 setradio ban

# Steer the whole station toward a playlist someone shared
setradio seed "https://youtube.com/playlist?list=PL..."

# Keep drift out: add a deny word
setradio config denyWords "$(setradio config denyWords --json | jq -c '.result.denyWords + ["calvin harris"]')"
```

## How picking works (for reasoning about results)

Candidates come from YouTube "Mix" lists (`watch?v=ID&list=RDID`) of seed sets. They are filtered by length (40–240 min)
and whole-word `denyWords`. Scores add up across seeds. If a seed's mix has only single tracks (common for melodic sets),
SetRadio searches "<artist> live set" for the most frequent artists in that mix.
Loved sets weigh 3, finished sets (≥80 % played) 2, config/playlist seeds 1. Playlist sets are seeds only and are never replayed.

## Files (read-only for agents unless asked)

`~/Library/Application Support/SetRadio/`: `config.json` (edit through `setradio config` so changes apply live),
`state.json` (queue, history, pool; the app owns it, so do not write it while the app runs), `log.txt`, `cache/*.m4a`.

## Developing

```bash
swift build -c release
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --daemon --muted &   # headless instance with its own data dir
SETRADIO_HOME=/tmp/sr .build/release/SetRadio status               # CLI against it
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --playtest           # muted end-to-end checks (8)
./build.sh --install                                               # app to ~/Applications, CLI to ~/.local/bin/setradio
```

Code: `Engine.swift` (seeding, scoring, cache), `Player.swift` (AVPlayer, Now Playing), `Control.swift`
(command list, socket server, CLI client), `AppDelegate.swift` (menu bar), `YT.swift` (yt-dlp wrapper).
To add a command, add it to `commandSpecs` and to `Control.run`.
