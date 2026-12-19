# Security

SetRadio is a small macOS menu-bar app for listening to DJ sets. This page says what it touches and what it does not defend against.

## Supported versions

Only the latest release gets fixes.

## Reporting a vulnerability

Use GitHub's private reporting: the repository's Security tab, then "Report a vulnerability". Please do not open a public issue.
I will try to answer within 7 days. If you want credit, it goes in the release notes.

## What SetRadio accesses

| What | Details |
|---|---|
| Network | YouTube watch pages (the "Up next" column) and yt-dlp requests to YouTube. Both are signed out, except the Up Next request when you ran `setradio login`, and the optional `markWatched`. Nothing else: no analytics, no crash reports, no update pings. |
| Files | Its own folder, `~/Library/Application Support/SetRadio` (config, state, log, cache). |
| Browser data | Only after `setradio login <browser>`. yt-dlp's cookie reader opens the browser's cookie database. SetRadio keeps only the `youtube.com` cookies, in memory, re-reads them every 6 hours and sends them only to `www.youtube.com`. They are never written to disk and never logged (the log shows a count). |
| Keychain | "<Browser> Safe Storage", read by yt-dlp's Python to decrypt Chromium cookies. The macOS prompt names Python. |
| Your Google account | Written to only with `markWatched: true` (off by default): listened sets are reported to YouTube as watched. |

## Local control interface

- The CLI talks to the app over a Unix socket in the data folder (mode 0600). Only your user can open it. There is no network port.
- The `setradio://` URL scheme can be opened by any app, and by a web page after the browser asks you. It can control playback, queue a link (`next`) and seed a link (`seed`). It cannot quit the app or change settings.
- `ytdlpPath` and `markWatched` cannot be set over the socket, and `cookiesFromBrowser` only through `setradio login` / `logout`. Edit `config.json` for the first two. This stops a stray process from making SetRadio run another program or touch your Google account through the socket.

## Threat model

SetRadio does not defend against malware running as your user. Such malware can read your browser cookies without SetRadio.
It does defend against remote callers (no port is open) and against other users on the same Mac (socket permissions).

## Signing and distribution

- Releases are Developer ID signed, notarized and stapled. The sha256 of each zip is in the release notes and the cask.
- There are no third-party Swift dependencies. yt-dlp, ffmpeg and deno come from Homebrew and are not bundled.

## How to revoke access

1. `setradio logout` (SetRadio stops reading browser cookies).
2. `tccutil reset SystemPolicyAppDataDetailed com.pascalwhoop.setradio` (macOS forgets the browser-data permission).
3. Optional: remove "Always Allow" for "<Browser> Safe Storage" in Keychain Access.
