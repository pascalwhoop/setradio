# SetRadio

[![CI](https://github.com/pascalwhoop/setradio/actions/workflows/ci.yml/badge.svg)](https://github.com/pascalwhoop/setradio/actions/workflows/ci.yml)

![](assets/cover.png)

A macOS menu-bar radio for long deep house and tech house sets. It plays what YouTube plays after a set you like (its "Up next" column), keeps 10-20 hours of audio cached ahead, and has no window.

## Who it's for

You listen to sets, not tracks: Cercle, Boiler Room, HÖR, an hour of Folamour, four hours of Kerri Chandler. You want the next one to be as good as the last, without opening YouTube and its feed of compilations, mixes "to focus to" and trailers.

SetRadio is opinionated and aimed at that taste. The defaults, the built-in trusted channels and the quality filter are tuned for deep house and tech house sets. It is not a general music player, and it will not be one. Single tracks, filler compilations and background-music mixes are filtered out on purpose, and other genres are not its job. If your taste is close, you can steer it a long way (see "Steer it"). If it is far, this is probably not your tool.

## Install

```bash
brew install --cask pascalwhoop/tap/setradio   # the app, plus yt-dlp, ffmpeg and deno
open -a SetRadio
```

If Homebrew refuses to load it from an "untrusted tap", run `brew trust pascalwhoop/tap` once and install again.

Needs macOS 13 (Ventura) or later. The first set takes 1-3 minutes to download; after that the next 10-20 hours are always ready. SetRadio has no Dock icon: look for the round waveform icon in the menu bar. Updates come with `brew upgrade --cask setradio`, and keep yt-dlp current with `brew upgrade yt-dlp` (old versions get HTTP 403 from YouTube).

The `setradio` command is installed into the Homebrew prefix (`/opt/homebrew/bin` on Apple silicon). If you build from source (see "Developing"), `./build.sh --install` puts it in `~/.local/bin` instead. Run `setradio doctor` if anything seems off.

## Use

### Menu bar

- **Left-click** the icon: play / pause. It resumes where you stopped, also after a restart.
- **Right-click**: play/pause, skip, love, "Save this song" and "Not for me" on top. Submenus: **Songs** (saved songs with links, export), **This set** (jump ±5 min, open on YouTube), **Up next** (status and queue), **Add from clipboard** (play a copied link next, or steer from it), **SetRadio** (settings, open at login, set up again, help).
- **Media keys / Control Center**: play/pause, next and scrubbing are wired up through Now Playing. Not yet tested with physical keys.

### Raycast

The [Raycast](https://www.raycast.com) extension in [`raycast-extension/`](raycast-extension/) is the richest UI: a station view (now playing, up next, history), search, hotkey commands, and two widgets (Now Playing and Queue). It is not in the Raycast Store yet. To use it, run `npm install && npm run dev` once in `raycast-extension/`. See its [README](raycast-extension/README.md) for the commands and keys.

### Command line and agents

```bash
setradio status
setradio next "https://www.youtube.com/watch?v=..."     # play a set after the current one
setradio search "ben böhmer live set"
setradio love        # or: ban, skip, seed "<url>", why "<url>"
setradio doctor      # checks tools, config, login and Up Next; paste it into bug reports
```

Add `--json` for scripts. See [AGENTS.md](AGENTS.md) for the contract and recipes, and [skills/setradio/SKILL.md](skills/setradio/SKILL.md) for a ready-made Claude Code skill.

URL commands work from anywhere (hotkey tools, Shortcuts):

```
setradio://toggle | play | pause | skip | ban | love | fwd | back
setradio://next?url=<urlencoded YouTube link>
setradio://seed?url=<urlencoded YouTube video or playlist link>
```

## Your song library

Many sets name their tracks, in the description or in a comment. SetRadio reads that tracklist when a set starts, so it knows which song is playing.

- **Save this song** (menu, Raycast or `setradio save`) keeps the song you're vibing with. ♥ Love saves it too. Saves go to `songs.md` in SetRadio's data folder.
- Songs you hear for a minute or more are counted, across all sets.
- Each song links to the moment in the set, Beatport, Bandcamp and Apple Music. `setradio songs` lists them and `setradio export csv` writes them to a file.

Not every set has a tracklist, and timestamps in comments are approximate. A save without a song name still keeps the moment, with a link to hear it again. Sets you finished earlier are added to the library in the background, one every few minutes.

## Steer it

| Action | Effect |
|---|---|
| ♥ Love | The set becomes a strong seed (weight 3). Its recommendations are fetched at once, and its best match plays after the current set. |
| Play the set to ≥ 80 % | It becomes a seed (weight 2). |
| Skip | Next set. No penalty. |
| Not for me | Never play it again. Never seed from it. |
| Play copied YouTube link next | Downloads that set now and plays it next. It also becomes a loved seed. Use it for sets people send you. |
| Steer from copied YouTube link | A video becomes a loved seed, and its best two matches play next. A playlist URL adds every set in it as a seed. |

Seeds and filters are in `~/Library/Application Support/SetRadio/config.json` (menu → SetRadio → Settings…). Edit the file and save it: changes apply within a minute. A file with a typo is never overwritten; SetRadio keeps the previous settings and `setradio doctor` shows the error. Most keys can also be set live with `setradio config <key> <json>`.

- `seeds`: video IDs or URLs that define your sound.
- `seedPlaylists`: your YouTube playlist URLs (public or unlisted). Sets in these are used to steer and are not replayed.
- `cookiesFromBrowser`: set it with `setradio login <browser>`, not by hand. See "Optional: personal recommendations".
- `markWatched`: `true` tells YouTube you watched a set once you have listened to it for 10 minutes (or loved it). SetRadio runs yt-dlp `--mark-watched` and passes it your browser name, so yt-dlp reads the cookies itself. The set then appears in your YouTube watch history and shapes your recommendations. Skipped and banned sets are never reported. Needs `cookiesFromBrowser`. Default `false`, because it writes to your Google account. Edit it in `config.json` (it can't be set over the CLI).
- `ytdlpPath`: which yt-dlp to run (edit the file; the CLI refuses to set it).
- `minCachedHours` / `maxCachedHours`: cache hysteresis (default 10 / 20 h ≈ 1.2 GB).
- `minSetMinutes` / `maxSetMinutes`: length filter (default 40–240 min).
- `denyWords`: whole words matched against title and channel; removes drift (EDM, hip hop, lofi, trance, off-genre artists, …).
- `softDenyWords`: ambiguous words (90s, 80s, jazz, piano, podcast). They drop a set only from an untrusted channel whose title names no house, techno, set or DJ context, so "Jazz House Session at Ronnie Scott's" passes and a jazz piano mix does not.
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

## Optional: personal recommendations

Off by default. Without it, Up next is what an anonymous visitor sees. With it, it is what YouTube would show you, based on your own history.

```bash
setradio login chrome      # or brave, edge, firefox, safari; a profile: chrome:"Profile 1"
setradio login chrome --check   # test without switching
setradio logout            # back to anonymous
```

What it does: yt-dlp's cookie reader opens that browser's cookie store, and SetRadio keeps only the `youtube.com` cookies in memory, re-reads them every 6 hours and sends them only with the Up next request. Nothing is stored on disk and the log shows only a count. Downloads and Mix listings stay signed out. `markWatched` (off by default) is the one other use of your login: SetRadio gives yt-dlp the browser name and yt-dlp reads the cookies itself to report a set as watched. Details: [SECURITY.md](SECURITY.md).

### Browser cookies and macOS privacy

macOS protects each app's data folder. To read a browser's cookies, SetRadio needs the per-app permission "access data from <Browser>" (not Full Disk Access).

1. Run `setradio login chrome` (or `brave`, `edge`, `firefox`, …; a profile: `chrome:"Profile 1"`). The first read fails, and macOS posts a notification (no pop-up).
2. Open System Settings → Privacy & Security → Files & Folders, expand SetRadio and switch on that browser.
3. Run `setradio login chrome` again. Allow the "<Browser> Safe Storage" keychain prompt with "Always Allow".
4. SetRadio asks in a dialog whether to use that browser's login. Click **Use Chrome**. An agent or script can't switch your login without this click.
5. It prints `signed in to YouTube with chrome`. `setradio login <browser> --check` tests without switching; `setradio logout` goes back to anonymous.

Only Safari needs Full Disk Access instead.

**If the switch turns itself off.** macOS pins the grant to the app's code signature. An ad-hoc signature is a hash of the binary, so it changes on every build. After a rebuild the stored grant no longer matches, and macOS switches it off on each read. Fix:

1. Sign with a stable identity. `build.sh` uses a code-signing certificate named "SetRadio Local" if the login keychain has one. A self-signed certificate is enough.
2. Delete the stale grant: `tccutil reset SystemPolicyAppDataDetailed com.pascalwhoop.setradio`
3. Switch SetRadio on again in Privacy & Security.

To see macOS's reason for a denial: `log show --last 2m --info --predicate 'process == "tccd"' | grep setradio`. Status `-67050` on a `cdhash` requirement means a stale grant.

## FAQ

**Where is it?** In the menu bar, a round waveform icon. There is no Dock icon and no window. On a Mac with a notch, a full menu bar can hide it behind the notch: hold ⌘ and drag other icons out, or use a menu-bar manager (Ice, Bartender). `setradio status` tells you whether it runs.

**The first set takes a while.** The first download takes 1-3 minutes. After that, 10-20 hours are always ready.

**Downloads fail with 403.** `brew upgrade yt-dlp`. YouTube changes often and yt-dlp follows within days. `setradio doctor` shows how old your yt-dlp is.

**How do I make it play what I like?** Copy the link of a set you love, right-click the icon and choose Add from clipboard → "Steer from copied YouTube link". Then love and skip for a day.

**Why did it play this, or drop that?** `setradio why "<link>"` shows the quality rules for one set. `setradio filtered` lists what was dropped.

**It plays something off-genre.** YouTube's Up next drifts, often toward melodic or progressive sounds. Use "Not for me" (two bans from one channel block it), add a word with `setradio config denyWords`, or block a channel with `setradio config blockedChannels '["Name"]'`. If a whole class keeps getting through, open a taste issue with the link.

**How much disk does it use?** About 60 MB per hour of audio, so about 1.2 GB at the default 20 h. Lower it with `setradio config maxCachedHours 6`.

**Does it use my YouTube account?** Only if you run `setradio login <browser>`. Then it sends your youtube.com cookies with the Up next request. `markWatched` (off by default) also reports the sets you listen to, so they appear in your watch history.

**Arc? Windows? iPhone? Spotify? SoundCloud?** No. yt-dlp can't read Arc's cookies; SetRadio is macOS-only; Spotify and Apple Music don't allow caching. YouTube is the only source with a usable recommendation chain.

**Can I keep the files?** No. Cached sets are deleted after you play them, and SetRadio has no export. Buy the tracks and go to the shows.

**Does it collect data?** No analytics, no crash reports, no update pings.

**Is it legal?** See "Limits and legal".

**Uninstall:** `brew uninstall --zap --cask setradio`, then `tccutil reset All com.pascalwhoop.setradio` to clear macOS permissions.

## Limits and legal

- Taste: tuned for deep and tech house sets. Other genres mostly get filtered.
- Source: YouTube only. It depends on YouTube's page layout and on yt-dlp, both of which change; breakages are usually fixed by `brew upgrade yt-dlp` or the next release.
- Platform: macOS 13+ (13 is built for but untested; developed on the latest), Apple silicon and Intel (universal binary; Intel is untested).
- Watch history: by default, listening here does not go into your YouTube watch history. With `markWatched: true` (needs a browser login), a set counts as watched after 10 minutes or a love. Love, skip and ban signals stay local and steer only this app.
- Terms: SetRadio uses yt-dlp to fetch audio from YouTube for your own listening, and deletes each set after you play it. YouTube's Terms of Service restrict downloading, so using it may breach them. That is between you and YouTube, and the decision and the responsibility are yours. This is not legal advice. SetRadio is not affiliated with or endorsed by YouTube or Google. Do not share the cache.
- Artists and labels who want a channel left out: open an issue and it will be left out.

## Developing

```bash
swift build -c release
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --daemon --muted &   # headless instance with its own data folder
SETRADIO_HOME=/tmp/sr .build/release/SetRadio status               # CLI against it
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --selftest           # fetch recommendations, cache ~1.5h, print queue
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --playtest           # muted: rollover, skip, ban, jump, steer
SETRADIO_HOME=/tmp/sr .build/release/SetRadio --steer <id>         # steer toward one video
printf 'ID\t4264\tCercle\t1\t\t\tSome title\n' | .build/release/SetRadio --rate   # score titles offline
./build.sh --install     # app to ~/Applications, CLI to ~/.local/bin/setradio
```

Always use a separate `SETRADIO_HOME` for tests so they don't touch your queue. Requirements for a source build: Swift 5.10+ and `brew install yt-dlp ffmpeg deno`. For start at login, use menu → Open at login.

Files: `~/Library/Application Support/SetRadio/` (`config.json`, `state.json` plus `state.json.bak` from the last good load, `log.txt` (rotated at 5 MB), `cache/`). A `state.json` that can't be read is renamed to `state.broken-<date>.json`, never deleted.

When downloads fail, SetRadio pauses and retries with backoff (2 min up to 30 min). It bans a set only when YouTube says it is gone for good (unavailable, private, removed, members-only, region-blocked).

## Releasing (maintainer)

1. One-time: install a "Developer ID Application" certificate; run `xcrun notarytool store-credentials setradio-notary --apple-id <id> --team-id <TEAMID>`.
2. `./release.sh 0.2.0` builds a universal app, sets the version in the bundle (the build number is the commit count), signs it with the hardened runtime, notarizes, staples and zips it.
3. Or all in one: `scripts/publish.sh 0.2.0` runs `release.sh`, tags, creates the GitHub release, and bumps `version` and `sha256` in [pascalwhoop/homebrew-tap](https://github.com/pascalwhoop/homebrew-tap) (template: `packaging/homebrew-tap/`).

The app icon comes from `swift scripts/make-icon.swift assets/icon.png`.
