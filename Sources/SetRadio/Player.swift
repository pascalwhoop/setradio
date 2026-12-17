import AVFoundation
import AppKit
import MediaPlayer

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

    init(engine: Engine) {
        self.engine = engine
        player.actionAtItemEnd = .pause
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance(finished: true) }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.savePosition() }
        }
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

    // MARK: transport

    func toggle() { isPlaying || waitingToPlay ? pause() : play() }

    func setMuted(_ m: Bool) { player.isMuted = m }

    func play() {
        if player.currentItem == nil && !load(autoplay: true) {
            waitingToPlay = true
            engine.kick()
            changed()
            return
        }
        player.play()
        changed()
    }

    func pause() {
        waitingToPlay = false
        player.pause()
        savePosition()
        changed()
    }

    func jump(_ secs: Double) {
        var target = max(0, elapsed + secs)
        // Past the end: land 2s before it and let the normal end-of-set rollover happen.
        if let d = currentTrack?.duration, d > 0 { target = min(target, d - 2) }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            DispatchQueue.main.async { self?.savePosition(); self?.changed() }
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

    /// Engine downloaded something; start if the user was waiting.
    func queueChanged() {
        if waitingToPlay, load(autoplay: true) { waitingToPlay = false; player.play() }
        changed()
    }

    private func advance(finished: Bool, ban: Bool = false, forcePlay: Bool = false) {
        let wasPlaying = isPlaying || waitingToPlay || forcePlay || finished
        if let cur = engine.state.current {
            let dur = engine.state.tracks[cur]?.duration ?? 0
            let mostlyHeard = dur > 0 && elapsed / dur >= 0.8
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
        let item = AVPlayerItem(url: Paths.audio(id))
        player.replaceCurrentItem(with: item)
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

    func savePosition() {
        guard engine.state.current != nil, player.currentItem != nil else { return }
        engine.state.position = elapsed
        if let cur = engine.state.current { engine.noteListening(cur, seconds: elapsed) }
        engine.save()
        updateNowPlaying()
    }

    private func changed() {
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
        c.previousTrackCommand.isEnabled = false
        c.changePlaybackPositionCommand.isEnabled = true
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let pos = e.positionTime
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.player.seek(to: CMTime(seconds: pos, preferredTimescale: 600))
                    self.savePosition()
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
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.channel ?? "SetRadio",
            MPMediaItemPropertyPlaybackDuration: t.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        center.playbackState = isPlaying ? .playing : .paused
    }
}
