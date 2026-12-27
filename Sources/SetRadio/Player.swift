import AVFoundation
import AppKit
import MediaPlayer
import CoreAudio

/// Plays cached sets back to back, resumes mid-set, and answers media keys / Control Center.
@MainActor
final class Player {
    let engine: Engine
    private let player = AVPlayer()
    private var timeObserver: Any?
    /// Play was pressed but nothing is downloaded yet; start as soon as something is.
    private(set) var waitingToPlay = false
    /// Set while a resume-seek is in flight, so we never save position 0 over the real one.
    private var pendingSeek: Double?
    var onChange: (() -> Void)?
    /// What the user wants (play pressed, not paused since). Used to decide whether to continue after a failed item.
    private var wantPlay = false
    private var failStreak = 0
    private var statusObs: NSKeyValueObservation?
    /// Where playback was at the last look, to count what was actually heard per song.
    private var mark: (id: String, position: Double, time: Date)?
    private var boundaryObs: Any?
    private var boundaryKey = ""
    private var hlsLoader: HLS.Loader?
    /// state.json is rewritten at most this often while playing (and on pause, skip, sleep, quit).
    private var lastPersist = Date.distantPast
    private let persistEvery: TimeInterval = 300 // pause, skip, sleep and quit save at once anyway
    private var headphonesActive = false
    /// Thumbnail of the current set (menu + Now Playing).
    private(set) var artwork: NSImage?
    private var artworkID: String?
    private let session = URLSession(configuration: .ephemeral)

    init(engine: Engine) {
        self.engine = engine
        player.actionAtItemEnd = .pause
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance(finished: true) }
        }
        // Now Playing works out the elapsed time itself from the rate; this tick only keeps the position
        // for saving and counts listening time, so every 30 s is enough.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 30, preferredTimescale: 1), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated { self?.itemFailed(item, n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]) }
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }
        // Async: the book also changes from inside sample() and advance().
        engine.songs.onChange = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed() } } }
        watchOutputDevice()
        setupRemoteCommands()
        _ = load(autoplay: false) // resume where we left off, paused
    }

    var isPlaying: Bool { player.rate > 0 }
    var currentID: String? { engine.state.current }
    var currentTrack: Track? { currentID.flatMap { engine.state.tracks[$0] } }
    var elapsed: Double {
        if let p = pendingSeek { return p }
        let t = player.currentTime().seconds
        return t.isFinite ? t : engine.state.position
    }

    // MARK: songs

    /// The track playing now, when the set has a tracklist.
    var currentCue: Cue? { currentID.flatMap { engine.songs.book.cue($0, at: elapsed) } }

    /// Credits the time since the last look to the track it was spent in. Seeks reset the mark.
    private func sample() {
        guard let id = currentID, player.currentItem != nil, pendingSeek == nil else { mark = nil; return }
        let pos = elapsed, now = Date()
        let last = mark
        mark = (id, pos, now) // first: counting can call back into here
        if let m = last, m.id == id {
            let d = pos - m.position
            if d > 0, d <= now.timeIntervalSince(m.time) + 2 { engine.songs.heard(id, from: m.position, to: pos) }
        }
    }

    /// Wakes up exactly at track changes, so Now Playing and the counts follow without polling.
    private func watchTrackChanges() {
        let cues = currentID.flatMap { engine.songs.book.tracklists[$0]?.cues } ?? []
        let key = "\(currentID ?? "-") \(cues.count) \(player.currentItem.map { ObjectIdentifier($0).hashValue } ?? 0)"
        guard key != boundaryKey else { return }
        boundaryKey = key
        if let o = boundaryObs { player.removeTimeObserver(o); boundaryObs = nil }
        let times = cues.filter { $0.start > 0 }.map { NSValue(time: CMTime(seconds: $0.start, preferredTimescale: 600)) }
        guard !times.isEmpty, player.currentItem != nil else { return }
        boundaryObs = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.sample(); self?.changed() }
        }
    }

    /// Saves the song playing now (or at least this moment). Returns its name if known.
    @discardableResult
    func saveSong() -> String? {
        guard let id = currentID, player.currentItem != nil else { return nil }
        engine.fetchTracklist(id)
        return engine.songs.saveMoment(set: id, setTitle: engine.title(id), position: elapsed)
    }

    /// ♥ loves the set and, when the tracklist names it, saves the song that made you press it.
    func love(_ id: String) {
        engine.love(id)
        if id == currentID, currentCue?.title != nil { saveSong() }
    }

    // MARK: transport

    func toggle() { isPlaying || waitingToPlay ? pause() : play() }

    func setMuted(_ m: Bool) { player.isMuted = m }

    func play() {
        wantPlay = true; failStreak = 0
        if player.currentItem == nil && !load(autoplay: true) {
            waitingToPlay = true
            engine.kick()
            changed()
            return
        }
        player.play()
        changed()
    }

    /// First run: plays a set straight from YouTube while it downloads. Later launches use the cached file.
    func playStream(_ s: YT.Stream) {
        let id = s.track.id
        engine.state.queue.removeAll { $0 == id }
        engine.state.current = id
        engine.state.position = 0
        let loader = HLS.Loader(s.playlist)
        hlsLoader = loader // the asset holds its delegate weakly
        let item = AVPlayerItem(asset: loader.makeAsset(headers: s.headers))
        player.replaceCurrentItem(with: item)
        statusObs = item.observe(\.status) { [weak self] it, _ in
            guard it.status == .failed else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.itemFailed(it, it.error) } }
        }
        loadArtwork(id)
        pendingSeek = nil
        wantPlay = true; failStreak = 0; waitingToPlay = false
        log("streaming \(engine.title(id)) while it downloads")
        engine.save()
        player.play()
        changed()
    }

    func pause() {
        wantPlay = false
        waitingToPlay = false
        player.pause()
        savePosition()
        mark = nil
        changed()
    }

    func jump(_ secs: Double) {
        var target = max(0, elapsed + secs)
        // Past the end: land 2s before it and let the normal end-of-set rollover happen.
        if let d = currentTrack?.duration, d > 0 { target = min(target, d - 2) }
        sample()
        mark = nil
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            DispatchQueue.main.async { self?.mark = nil; self?.savePosition(); self?.changed() }
        }
    }

    func seek(to secs: Double) { jump(secs - elapsed) }

    /// Skip the current set. `ban` = never again and never seed from it.
    func skip(ban: Bool = false) { advance(finished: false, ban: ban) }

    func playNow(_ id: String) {
        guard engine.state.queue.contains(id) else { return }
        engine.state.queue.removeAll { $0 == id }
        engine.state.queue.insert(id, at: 0)
        advance(finished: false, forcePlay: true)
    }

    /// Undo a skip: back to the last finished/skipped set if its file is still cached. The current set goes back to the queue head.
    func previous() {
        guard let p = engine.takeLastPlayed() else { return }
        let wasPlaying = isPlaying || waitingToPlay
        if let cur = engine.state.current { engine.state.queue.insert(cur, at: 0) }
        player.replaceCurrentItem(with: nil)
        engine.state.current = p; engine.state.position = 0
        wantPlay = wasPlaying
        if load(autoplay: wasPlaying), wasPlaying { player.play() }
        changed()
    }

    /// Engine downloaded something; start if the user was waiting.
    func queueChanged() {
        if waitingToPlay, load(autoplay: true) { waitingToPlay = false; wantPlay = true; player.play() }
        changed()
    }

    private func advance(finished: Bool, ban: Bool = false, forcePlay: Bool = false) {
        let wasPlaying = isPlaying || waitingToPlay || forcePlay || finished || (wantPlay && player.currentItem == nil)
        wantPlay = wasPlaying
        if let cur = engine.state.current {
            let dur = engine.state.tracks[cur]?.duration ?? 0
            let mostlyHeard = dur > 0 && elapsed / dur >= 0.8
            sample()
            if !finished && !mostlyHeard && player.currentItem != nil { engine.songs.skipped(cur, at: elapsed) }
            engine.songs.save()
            mark = nil
            engine.state.current = nil
            engine.state.position = 0
            player.replaceCurrentItem(with: nil)
            engine.markPlayed(cur, finished: finished || mostlyHeard, ban: ban)
        }
        if load(autoplay: wasPlaying) {
            if wasPlaying { player.play() }
        } else if wasPlaying {
            waitingToPlay = true
        }
        changed()
    }

    /// Loads the current set (or the next queued one) into the player. Returns false if nothing is cached.
    @discardableResult
    private func load(autoplay: Bool) -> Bool {
        if player.currentItem != nil { return true }
        var id = engine.state.current
        if let c = id, !FileManager.default.fileExists(atPath: Paths.audio(c).path) {
            engine.state.current = nil; engine.state.position = 0; id = nil
        }
        if id == nil {
            id = engine.popNext()
            engine.state.current = id
            engine.state.position = 0
        }
        guard let id else { engine.save(); return false }
        hlsLoader = nil
        let item = AVPlayerItem(url: Paths.audio(id))
        player.replaceCurrentItem(with: item)
        statusObs = item.observe(\.status) { [weak self] it, _ in
            guard it.status == .failed else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.itemFailed(it, it.error) } }
        }
        loadArtwork(id)
        let pos = engine.state.position
        pendingSeek = nil
        if pos > 1 {
            pendingSeek = pos
            player.seek(to: CMTime(seconds: pos, preferredTimescale: 600)) { [weak self] _ in
                DispatchQueue.main.async { self?.pendingSeek = nil }
            }
        }
        log("loaded \(engine.title(id)) at \(fmtDuration(pos))")
        engine.save()
        return true
    }

    /// Periodic: keep the position in memory, hit the disk at most once a minute.
    private func tick() {
        if isPlaying && elapsed > 3 { failStreak = 0 }
        guard engine.state.current != nil, player.currentItem != nil else { return }
        engine.state.position = elapsed
        if let cur = engine.state.current { engine.noteListening(cur, seconds: elapsed) }
        sample()
        if Date().timeIntervalSince(lastPersist) >= persistEvery { persist() }
    }

    private func persist() {
        lastPersist = Date()
        engine.save(prune: false)
        engine.songs.save()
    }

    /// Persist now (pause, skip, sleep, quit).
    func savePosition() {
        guard engine.state.current != nil, player.currentItem != nil else { return }
        engine.state.position = elapsed
        if let cur = engine.state.current { engine.noteListening(cur, seconds: elapsed) }
        sample()
        persist()
        updateNowPlaying()
    }

    // MARK: failures

    /// True if the file still decodes. Needs no audio device, so it tells a broken file from a Mac that can't
    /// play right now (locked, no output, audio service hiccup).
    nonisolated static func decodes(_ url: URL) -> Bool {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4096) else { return false }
        for at in [0, f.length / 2] {
            f.framePosition = at
            guard (try? f.read(into: buf)) != nil, buf.frameLength > 0 else { return false }
        }
        return true
    }

    /// The file is fine but the audio system is not: keep the set and where you were, and stay paused.
    private func audioUnavailable(_ id: String, _ err: Any?) {
        log("can't play audio right now, keeping \(engine.title(id)): \(String(describing: err))")
        engine.state.position = max(engine.state.position, pendingSeek ?? 0)
        pendingSeek = nil; mark = nil
        statusObs = nil
        player.replaceCurrentItem(with: nil) // the next Play loads it afresh
        wantPlay = false; waitingToPlay = false
        engine.setActivity("Can't play audio right now: check your sound output, then press play")
        engine.save()
        changed()
    }

    /// A broken file (corrupt or partial m4a): log, delete it, go to the next set. Gives up after 3 in a row.
    private func itemFailed(_ item: AVPlayerItem?, _ err: Any?) {
        guard let item, item === player.currentItem, let id = engine.state.current else { return }
        if hlsLoader != nil { streamFailed(id, err ?? item.error); return }
        if Player.decodes(Paths.audio(id)) { audioUnavailable(id, err ?? item.error); return }
        log("playback failed for \(engine.title(id)): \(String(describing: err ?? item.error)); dropping it")
        statusObs = nil
        player.replaceCurrentItem(with: nil)
        engine.state.current = nil; engine.state.position = 0
        Paths.drop(id)
        failStreak += 1
        if failStreak >= 3 {
            log("3 sets in a row failed to play; stopping")
            wantPlay = false; waitingToPlay = false
            engine.setActivity("Playback failed 3 times in a row: see the log")
            engine.save()
            changed(); engine.kick()
            return
        }
        if load(autoplay: wantPlay) { if wantPlay { player.play() } } else if wantPlay { waitingToPlay = true }
        engine.kick()
        changed()
    }

    /// A streamed set failed (network, or its URL expired while paused). Continue from the cached
    /// file if the download has finished; otherwise move on and leave the download alone.
    private func streamFailed(_ id: String, _ err: Any?) {
        hlsLoader = nil
        statusObs = nil
        engine.state.position = max(engine.state.position, elapsed)
        player.replaceCurrentItem(with: nil)
        if FileManager.default.fileExists(atPath: Paths.audio(id).path) {
            log("stream of \(engine.title(id)) stopped; continuing from the cached file")
        } else {
            log("stream of \(engine.title(id)) failed (\(String(describing: err))); skipping to the next set")
            engine.state.current = nil; engine.state.position = 0
        }
        if load(autoplay: wantPlay) { if wantPlay { player.play() } } else if wantPlay { waitingToPlay = true }
        engine.kick()
        changed()
    }

    // MARK: sleep & wake

    private func willSleep() {
        log("system sleeping: saving position")
        if isPlaying || waitingToPlay { pause() } else { savePosition() }
    }

    /// Stay paused after wake (never surprise-play); re-sync Now Playing and recover a broken item.
    private func didWake() {
        if player.rate > 0 && !wantPlay { player.pause() }
        if let item = player.currentItem, item.status == .failed { itemFailed(item, item.error) }
        else if player.currentItem == nil && engine.state.current != nil { _ = load(autoplay: false) }
        changed()
    }

    // MARK: output device

    private func watchOutputDevice() {
        headphonesActive = Self.isHeadphones(Self.defaultOutput())
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.outputChanged() }
        }
    }

    /// Headphones/AirPods gone (to speakers, HDMI, ...): pause like Apple's apps do. Never auto-resume.
    private func outputChanged() {
        let now = Self.isHeadphones(Self.defaultOutput())
        let was = headphonesActive
        headphonesActive = now
        log("output device changed (headphones \(was) -> \(now))")
        if was && !now && (isPlaying || waitingToPlay) { log("headphones gone: pausing"); pause() }
    }

    private static func defaultOutput() -> AudioObjectID {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = AudioObjectID(kAudioObjectUnknown); var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
        return dev
    }

    /// Bluetooth output (AirPods etc.) or the built-in jack/headphone data source.
    private static func isHeadphones(_ dev: AudioObjectID) -> Bool {
        guard dev != kAudioObjectUnknown else { return false }
        func u32(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32? {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var v: UInt32 = 0; var size = UInt32(4)
            return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? v : nil
        }
        let t = u32(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
        if t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE { return true }
        return t == kAudioDeviceTransportTypeBuiltIn && u32(kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput) == 0x6864706E // 'hdpn'
    }

    // MARK: artwork

    /// YouTube thumbnail, cached next to the audio as <id>.jpg (removed with it).
    private func loadArtwork(_ id: String) {
        artworkID = id; artwork = nil
        if let img = NSImage(contentsOf: Paths.art(id)) { artwork = img; return }
        Task { [session] in
            for q in ["hqdefault", "mqdefault"] {
                guard let url = URL(string: "https://i.ytimg.com/vi/\(id)/\(q).jpg"),
                      let (data, resp) = try? await session.data(from: url),
                      (resp as? HTTPURLResponse)?.statusCode == 200, let img = NSImage(data: data) else { continue }
                guard self.artworkID == id, self.engine.state.current == id else { return }
                try? data.write(to: Paths.art(id), options: .atomic)
                self.artwork = img
                self.changed()
                return
            }
            log("no thumbnail for \(id)")
        }
    }

    private func changed() {
        if isPlaying, let id = currentID { engine.fetchTracklist(id) }
        watchTrackChanges()
        sample()
        updateNowPlaying()
        onChange?()
    }

    // MARK: media keys & Control Center

    private func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ f: @escaping @MainActor () -> Void) {
            cmd.isEnabled = true
            cmd.addTarget { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { f() } }
                return .success
            }
        }
        on(c.playCommand) { [weak self] in log("remote: play"); self?.play() }
        on(c.pauseCommand) { [weak self] in log("remote: pause"); self?.pause() }
        on(c.togglePlayPauseCommand) { [weak self] in log("remote: toggle"); self?.toggle() }
        on(c.nextTrackCommand) { [weak self] in log("remote: skip"); self?.skip() }
        on(c.previousTrackCommand) { [weak self] in log("remote: previous"); self?.previous() }
        c.previousTrackCommand.isEnabled = false
        c.changePlaybackPositionCommand.isEnabled = true
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let pos = e.positionTime
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.sample()
                    self.mark = nil
                    self.player.seek(to: CMTime(seconds: pos, preferredTimescale: 600)) { [weak self] _ in
                        DispatchQueue.main.async { self?.mark = nil; self?.savePosition(); self?.changed() }
                    }
                }
            }
            return .success
        }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard let t = currentTrack else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = engine.lastPlayed != nil
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.channel ?? "SetRadio",
            MPMediaItemPropertyPlaybackDuration: t.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let c = currentCue, let song = c.title {
            info[MPMediaItemPropertyTitle] = song
            info[MPMediaItemPropertyArtist] = c.artist ?? t.channel ?? "SetRadio"
            info[MPMediaItemPropertyAlbumTitle] = t.title
        }
        if let img = artwork, artworkID == currentID {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }
}
