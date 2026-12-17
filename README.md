# SetRadio

Menu-bar radio for long DJ sets (deep house / tech house). It uses YouTube's recommendations without the YouTube UI.
It plays audio only and keeps 10–20 hours of sets downloaded ahead.

## Use

- **Left-click** the menu-bar icon: play / pause. It resumes where you stopped, also after a restart.
- **Right-click**: menu (now playing, skip, love, up next, cache status).
- **Media keys / Control Center**: play/pause, next and scrubbing are wired up through Now Playing. Not yet tested with physical keys.

## Steer it

| Action | Effect |
|---|---|
| ♥ Love | The set becomes a strong seed (weight 3). Its mix is fetched at once, and its best match plays after the current set. |
| Play the set to ≥ 80 % | It becomes a seed (weight 2). |
| Skip | Next set. No penalty. |
| Not for me | Never play it again. Never seed from it. |
| Play copied YouTube link next | Downloads that set now and plays it next. It also becomes a loved seed. Use it for sets people send you. |
| Steer: seed from copied link | A video becomes a loved seed, and its best two matches play next. A playlist URL adds every set in it as a seed. |

Seeds and filters are in `~/Library/Application Support/SetRadio/config.json` (menu → Edit settings…). Restart the app after you edit it.

- `seeds`: video IDs or URLs that define your sound.
- `seedPlaylists`: your YouTube playlist URLs (public or unlisted). Sets in these are used to steer and are not replayed.
- `cookiesFromBrowser`: for example `"brave"`. The mixes then use your YouTube account signal. macOS asks for keychain access once.
- `minCachedHours` / `maxCachedHours`: cache hysteresis (default 10 / 20 h ≈ 1.2 GB).
- `minSetMinutes` / `maxSetMinutes`: length filter (default 40–240 min).
- `denyWords`: whole-word title filter that removes drift (EDM, hip hop, lofi, …).

## How it picks sets

For up to 3 seeds per refill, it fetches the YouTube "Mix" (`watch?v=ID&list=RDID`) with `yt-dlp --flat-playlist`.
It keeps only sets that pass the length and word filters, and gives each a score: seed weight × position in the mix.
Scores add up across seeds, so a set that many of your seeds recommend rises to the top.
It downloads the highest-scored set as m4a (AAC 128k) one at a time, until 20 h are cached. Played sets are deleted.

## Agents (Claude Code, Codex, …)

The `setradio` CLI (installed to `~/.local/bin`) controls the running app. It prints plain text, or JSON with `--json`. Examples:
`setradio status`, `setradio next "<url>"`, `setradio search "ben böhmer live set"`, `setradio ban`.
See [AGENTS.md](AGENTS.md) for the contract and recipes. [skills/setradio/SKILL.md](skills/setradio/SKILL.md) is a ready-made Claude Code skill.

## Raycast

In Raycast → Settings → Extensions → Script Commands → Add Directories, add `raycast/`. Then assign hotkeys.
The scripts call URL commands, which you can also use from anywhere:

```
setradio://toggle | play | pause | skip | ban | love | fwd | back | quit
setradio://next?url=<urlencoded YouTube link>
setradio://seed?url=<urlencoded YouTube video or playlist link>
```

## Build / install

```bash
./build.sh --install     # builds and copies to ~/Applications/SetRadio.app
```

Requirements: `brew install yt-dlp ffmpeg deno`. Keep yt-dlp up to date (`brew upgrade yt-dlp`): old versions get HTTP 403 from YouTube.
For login start, use menu → Open at login.

Files: `~/Library/Application Support/SetRadio/` (`config.json`, `state.json`, `log.txt`, `cache/`).
Headless checks, with a separate data folder so they do not touch your queue:

```bash
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --selftest     # fetch mixes, cache ~1.5h, print queue
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --playtest     # muted: rollover, skip, ban, jump, steer
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --steer <id>   # steer toward one video
```

## Limits

- Listening here does not go into your YouTube watch history. YouTube's own algorithm does not learn from it. Your Love / Skip / finished signals stay local and steer only this app.
- Downloading from YouTube is against YouTube's terms. This is a personal tool. Do not share the cache.
