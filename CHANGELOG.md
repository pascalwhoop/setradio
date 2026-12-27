# Changelog

## 0.3.0 (unreleased)

### Added
- **Your song library.** SetRadio reads a set's tracklist from its description or comments and shows the song that's playing.
- **Save this song** in the menu, in Raycast and as `setradio save`. ♥ Love saves the current song too.
- `setradio songs`, `setradio tracklist` and `setradio export`, plus a Songs menu and a Raycast list, with links to the moment in the set, Beatport, Bandcamp and Apple Music.
- Songs from sets you finished earlier are added in the background.

### Fixed
- If your Mac couldn't start audio (for example with no usable output), SetRadio treated the set as broken and deleted it, up to three sets in a row. It now keeps the file and your position, and pauses. Only files that can't be read are deleted.

## 0.2.3 (2026-12-21)

### Fixed
- **Releases 0.2.0 to 0.2.2 shipped an old build of the app** because of a bug in the release script. Fixes from those versions, such as the version shown by `setradio doctor`, were missing from the download. 0.2.3 is built fresh, and the script now refuses to package a stale build.
- The app is now really built for macOS 13 (Ventura). It was built for macOS 14 before, so Ventura users could not have started it.

## 0.2.2 (2026-12-21)

### Changed
- **Runs on macOS 13 (Ventura)**, one version further back. Ventura support is new and has had limited testing. Please open an issue if something breaks.

### Fixed
- `setradio doctor` and `setradio version` now show the right version when started as plain `setradio`. 0.2.1 fixed this only when the full path was used.

## 0.2.1 (2026-12-21)

### Fixed
- `setradio doctor` and `setradio version` showed 0.1.0 when started through PATH. They now show the installed version.
- The Homebrew cask no longer prints a deprecation warning about its macOS requirement.

## 0.2.0 (2026-12-21)

### New
- **First-run setup.** A short wizard in three steps:
  1. Pick a few artists. Suggestions update after each pick, with names close to your picks and some that are different. "None of these" shows other names.
  2. Optionally use your browser's YouTube login.
  3. Play your first set.
- **The first set plays at once.** SetRadio looks for a set as soon as you pick the first artist. The set plays while it downloads, so you don't wait for the whole file.
- **A tidier menu.** Play/Pause, Skip, Love and Not for me are on top. Everything else moves into four submenus: This set, Up next, Add from clipboard, and SetRadio. All shortcuts still work.

### Better
- **Easier browser permission.** "Open Settings" goes straight to Privacy & Security → Files & Folders, with four short steps. In the terminal, `setradio login` errors link to the right settings page.
- **Download feedback.** While the first set downloads, the menu bar says so.
- **Less battery use:**
  - Downloads run at background priority, mostly on the efficiency cores.
  - The player wakes every 30 s instead of every 5 s.
  - The state is saved every 5 minutes instead of every minute.
  - Timers allow macOS to group wake-ups.
  - Widget status checks no longer fill the log.

### Raycast
- **Now Playing widget.** No progress bar, and the title no longer repeats the channel name, so titles fit.
- **Detail pane.** On by default, and Raycast remembers your choice.
- **Errors.** "Can't reach YouTube" replaces yt-dlp's network error text.

### For developers
- `scripts/dev.sh` builds and runs "SetRadio Dev" next to the installed app. It has its own bundle ID and its own data folder (`.dev-home/`).

## 0.1.0

First release: a menu-bar radio that keeps 10–20 hours of DJ sets cached from YouTube's recommendations, with a quality filter, a CLI, a Raycast extension and a Homebrew cask.
