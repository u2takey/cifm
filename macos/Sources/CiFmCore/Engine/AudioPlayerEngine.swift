import AppKit
import AVFoundation
import Foundation
import MediaPlayer

@MainActor
public final class AudioPlayerEngine: ObservableObject {
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var currentTimeSec: Double = 0
    @Published public private(set) var durationSec: Double = 0
    @Published public var volume: Float = 0.85 {
        didSet {
            let clamped = max(0, min(1, volume))
            if clamped != volume {
                volume = clamped
                return
            }
            player.volume = clamped
            UserDefaults.standard.set(clamped, forKey: "com.u2takey.cifm.volume")
        }
    }

    public var onTrackFinished: (() -> Void)?
    public var onPlaybackFailed: ((Error?) -> Void)?
    public var onRemotePlayPause: (() -> Void)?
    public var onRemoteNext: (() -> Void)?
    public var onRemotePrevious: (() -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var artworkTask: Task<Void, Never>?

    public init() {
        let savedVol = UserDefaults.standard.object(forKey: "com.u2takey.cifm.volume") as? Float
        let initialVol = max(0, min(1, savedVol ?? 0.85))
        self.volume = initialVol
        player.volume = initialVol
        setupTimeObserver()
        setupRemoteCommands()
        setupSleepObserver()
    }

    deinit {
        artworkTask?.cancel()
        statusObservation?.invalidate()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
    }

    public func adjustVolume(delta: Float) {
        volume = max(0, min(1, volume + delta))
    }

    public func play(
        url: URL,
        title: String,
        artist: String,
        album: String?,
        coverURL: URL? = nil,
        durationHint: Int
    ) {
        clearItemObservers()
        artworkTask?.cancel()

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.volume = volume
        self.currentTimeSec = 0
        self.durationSec = Double(max(0, durationHint))

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            guard observedItem.status == .failed else { return }
            let err = observedItem.error
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observedItem else { return }
                self.isPlaying = false
                self.onPlaybackFailed?(err)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isPlaying = false
                self?.onTrackFinished?()
            }
        }

        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor [weak self] in
                self?.isPlaying = false
                self?.onPlaybackFailed?(err)
            }
        }

        player.play()
        isPlaying = true
        updateNowPlayingInfo(title: title, artist: artist, album: album, duration: Double(durationHint), artwork: nil)

        if let coverURL {
            artworkTask = Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: coverURL),
                      let image = NSImage(data: data),
                      !Task.isCancelled else { return }
                let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                await MainActor.run {
                    self?.attachNowPlayingArtwork(art)
                }
            }
        }
    }

    public func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    public func pause() {
        player.pause()
        isPlaying = false
        syncNowPlayingPlaybackState(rate: 0.0, state: .paused)
    }

    public func resume() {
        player.play()
        isPlaying = true
        syncNowPlayingPlaybackState(rate: 1.0, state: .playing)
    }

    public func stop() {
        clearItemObservers()
        artworkTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        currentTimeSec = 0
        durationSec = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    public func seek(to seconds: Double) {
        let clamped = max(0, seconds)
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cm)
        currentTimeSec = clamped
        syncNowPlayingElapsed(clamped)
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 0.4, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite && sec >= 0 {
                    self.currentTimeSec = sec
                }
                if let dur = self.player.currentItem?.duration {
                    let d = CMTimeGetSeconds(dur)
                    if d.isFinite && d > 0 {
                        self.durationSec = d
                    }
                }
            }
        }
    }

    private func setupSleepObserver() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.isPlaying == true {
                    self?.pause()
                }
            }
        }
    }

    private func clearItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
            self.failObserver = nil
        }
    }

    private func setupRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.isEnabled = true
        cc.pauseCommand.isEnabled = true
        cc.togglePlayPauseCommand.isEnabled = true
        cc.nextTrackCommand.isEnabled = true
        cc.previousTrackCommand.isEnabled = true
        cc.changePlaybackPositionCommand.isEnabled = true

        cc.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        cc.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if let cb = self?.onRemotePlayPause {
                    cb()
                } else {
                    self?.togglePlayPause()
                }
            }
            return .success
        }
        cc.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onRemoteNext?() }
            return .success
        }
        cc.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.onRemotePrevious?() }
            return .success
        }
        cc.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: posEvent.positionTime) }
            return .success
        }
    }

    private func updateNowPlayingInfo(
        title: String,
        artist: String,
        album: String?,
        duration: Double,
        artwork: MPMediaItemArtwork?
    ) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0.0,
            MPNowPlayingInfoPropertyPlaybackRate: 1.0
        ]
        if let album, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    private func attachNowPlayingArtwork(_ artwork: MPMediaItemArtwork) {
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyArtwork] = artwork
        if durationSec > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = durationSec
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTimeSec
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func syncNowPlayingPlaybackState(rate: Double, state: MPNowPlayingPlaybackState) {
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTimeSec
        if durationSec > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = durationSec
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = state
    }

    private func syncNowPlayingElapsed(_ sec: Double) {
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = sec
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
