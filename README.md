# SetRadio

[![CI](https://github.com/pascalwhoop/setradio/actions/workflows/ci.yml/badge.svg)](https://github.com/pascalwhoop/setradio/actions/workflows/ci.yml)

![](assets/cover.png)

Menu-bar radio for long DJ sets (deep house / tech house). It uses YouTube's recommendations without the YouTube UI.
It plays audio only and keeps 10–20 hours of sets downloaded ahead.

There is no window. The menu-bar icon is play/pause, [Raycast](https://www.raycast.com) is the UI, and the `setradio` CLI is for scripts and agents.

```bash
brew install --cask pascalwhoop/tap/setradio
open -a SetRadio
setradio login chrome        # optional: personal recommendations from your browser's YouTube login
```

Docs: [wiki](https://github.com/pascalwhoop/setradio/wiki) (install, Raycast, steering, privacy, troubleshooting).

## Use

- **Left-click** the menu-bar icon: play / pause. It resumes where you stopped, also after a restart.
- **Right-click**: menu (now playing, skip, love, up next, cache status).
- **Media keys / Control Center**: play/pause, next and scrubbing are wired up through Now Playing. Not yet tested with physical keys.

## Steer it

| Action | Effect |
|---|---|
| ♥ Love | The set becomes a strong seed (weight 3). Its recommendations are fetched at once, and its best match plays after the current set. |
| Play the set to ≥ 80 % | It becomes a seed (weight 2). |
| Skip | Next set. No penalty. |
| Not for me | Never play it again. Never seed from it. |
| Play copied YouTube link next | Downloads that set now and plays it next. It also becomes a loved seed. Use it for sets people send you. |
| Steer: seed from copied link | A video becomes a loved seed, and its best two matches play next. A playlist URL adds every set in it as a seed. |

Seeds and filters are in `~/Library/Application Support/SetRadio/config.json` (menu → Edit settings…). Restart the app after you edit it.

- `seeds`: video IDs or URLs that define your sound.
- `seedPlaylists`: your YouTube playlist URLs (public or unlisted). Sets in these are used to steer and are not replayed.
- `cookiesFromBrowser`: `"brave"`, `"chrome"`, `"firefox"`, `"safari"`, `"edge"`, … Makes Up Next personal: SetRadio reads only your youtube.com cookies from that browser (with yt-dlp's cookie reader), keeps them in memory, refreshes them every 6 h, and sends them only with the Up Next request. Downloads and Mix listings stay signed out. macOS asks once to allow access to "<Browser> Safe Storage" (again after yt-dlp upgrades). macOS also asks you to allow SetRadio to read that browser's data: see "Browser cookies and macOS privacy" below. `setradio status` shows whether recommendations are personal.
- `markWatched`: `true` tells YouTube you watched a set once you have listened to it for 10 minutes (or loved it), using yt-dlp `--mark-watched` with your browser cookies. The set then appears in your YouTube watch history and shapes your recommendations. Skipped and banned sets are never reported. Needs `cookiesFromBrowser`. Default `false`, because it writes to your Google account. Each set is reported once; the log shows "marked watched on YouTube".
- `minCachedHours` / `maxCachedHours`: cache hysteresis (default 10 / 20 h ≈ 1.2 GB).
- `minSetMinutes` / `maxSetMinutes`: length filter (default 40–240 min).
- `denyWords`: whole words matched against title and channel; removes drift (EDM, hip hop, lofi, trance, off-genre artists, …).
- `minQuality`: sets that score below this are never queued (default 2: favours dropping filler over catching every set). See below.
- `trustedChannels` / `blockedChannels`: extra channels to always trust or never play.

## How it picks sets

For up to 3 seeds per refill, it reads the seed's YouTube **Up next** column: the autoplay pick plus about 20 related
videos. The set that is playing now is always a seed too, so the station follows YouTube's own autoplay chain.
If Up next gives fewer than 3 usable sets, it also reads the seed's "Mix" (`watch?v=ID&list=RDID`) with yt-dlp.

Each recommendation must pass the length filter, the deny words and the **quality filter**. Each set gets a score:
seed weight × position (the autoplay pick counts most). Scores add up across seeds, and quality multiplies them
(up to 2×). It downloads the best set as m4a (AAC 128k) one at a time, until 20 h are cached. Played sets are deleted.

### Quality filter

YouTube recommends many faceless compilations ("Afro House 2026 | Black Coffee Style Vol. 31 ☕️", "Deep Work Music",
"Morning Coffee House Mix"). Each rule adds or removes points. Sets below `minQuality` (default 2) are dropped. The filter favours precision: missing a real set is fine, there are plenty.

| Points | Rule |
|---|---|
| +3 | Trusted channel: built-in series (Cercle, Boiler Room, Mixmag, HÖR, Anjunadeep, …), `trustedChannels`, and channels of sets you loved or put in your seed playlist |
| +2 | The title names an event, venue or series (`@`, `live at`, `for Cercle`, `b2b`, `Full Set`, festival names, …) |
| +2 | Posted by the artist (the title starts with the channel name) |
| +1 | Verified channel; over 1M views; "Artist – Title" format |
| −4 | "Artist style" compilation |
| −3 | Mood or activity wording (focus, work, coffee, cozy, vibes, …), ignored only for channels in `trustedChannels`; concert or fan edits; compilations ("best of", "tribute", "mixed by") |
| −2 | Numbered volumes; emoji; genre-only title without an artist; lists of other artists |
| −10 | Blocked channel. Banning 2 sets from one channel blocks it (unless you trust it in config) |

A reupload of a set you already have (same length within 3 s, same first word) is skipped.
`setradio why <id>` shows the rules for one set; `setradio filtered` lists what was dropped and why.
On 354 labelled recommendations, at the default of 2 it dropped all 83 filler videos and lost 8 of 271 real sets (3 %).
On the first blind batch (before the last tuning round) it caught 31 of 35 filler videos at the looser setting of 1.
It reads titles and channels, so it catches compilation channels, not AI-generated audio as such.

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
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --selftest     # fetch recommendations, cache ~1.5h, print queue
printf 'ID\t4264\tCercle\t1\t\t\tSome title\n' | .build/release/SetRadio --rate   # score titles offline
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --playtest     # muted: rollover, skip, ban, jump, steer
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --steer <id>   # steer toward one video
```

## Limits

- By default, listening here does not go into your YouTube watch history. With `markWatched: true` (needs a browser login), a set counts as watched after 10 minutes or a love. Love / Skip / ban signals stay local and steer only this app.
- Downloading from YouTube is against YouTube's terms. This is a personal tool. Do not share the cache.

## Browser cookies and macOS privacy

macOS protects each app's data folder. To read a browser's cookies, SetRadio needs the per-app permission "access data from <Browser>" (not Full Disk Access).

1. Run `setradio login chrome` (or `brave`, `edge`, `firefox`, …; a profile: `chrome:"Profile 1"`). The first read fails, and macOS posts a notification (no pop-up).
2. Open System Settings → Privacy & Security and switch SetRadio on for that browser.
3. Run `setradio login chrome` again. Allow the "<Browser> Safe Storage" keychain prompt with "Always Allow".
4. It prints `signed in to YouTube with chrome`. `setradio login <browser> --check` tests without switching; `setradio logout` goes back to anonymous.

Safari needs Full Disk Access instead.

**If the switch turns itself off.** macOS pins the grant to the app's code signature. An ad-hoc signature is a hash of the binary, so it changes on every build. After a rebuild the stored grant no longer matches, and macOS switches it off on each read. Fix:

1. Sign with a stable identity. `build.sh` uses a code-signing certificate named "SetRadio Local" if the login keychain has one. A self-signed certificate is enough.
2. Delete the stale grant: `tccutil reset SystemPolicyAppDataDetailed com.pascalwhoop.setradio`
3. Switch SetRadio on again in Privacy & Security.

To see macOS's reason for a denial: `log show --last 2m --info --predicate 'process == "tccd"' | grep setradio`. Status `-67050` on a `cdhash` requirement means a stale grant.

## Install

```bash
brew install --cask pascalwhoop/tap/setradio   # app + yt-dlp, ffmpeg, deno
open -a SetRadio
```

Or from source: `./build.sh --install` (needs Swift 5.10+ and the same three tools).

SetRadio downloads audio with yt-dlp. YouTube's terms restrict downloading, so use it for your own listening, at your own risk. Reading browser cookies (`cookiesFromBrowser`) and `markWatched` use your Google account and are off by default.

## Releasing (maintainer)

1. One-time: install a "Developer ID Application" certificate; run `xcrun notarytool store-credentials setradio-notary --apple-id <id> --team-id <TEAMID>`.
2. `./release.sh 0.2.0` builds a universal app, signs it with the hardened runtime, notarizes, staples and zips it.
3. Or all in one: `scripts/publish.sh 0.2.0` runs `release.sh`, tags, creates the GitHub release, and bumps `version` and `sha256` in [pascalwhoop/homebrew-tap](https://github.com/pascalwhoop/homebrew-tap) (template: `packaging/homebrew-tap/`).

The app icon comes from `swift scripts/make-icon.swift assets/icon.png`.
