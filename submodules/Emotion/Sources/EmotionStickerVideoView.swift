import Foundation
import UIKit
import AVFoundation
import SwiftSignalKit
import TelegramCore
import AccountContext

/// Shows a sound sticker inside its message: the middle square of the video, looping silently. Its sound is played
/// from the start on top of that, when `EmotionStickerSound` says so.
///
/// The loop has no sound track at all rather than being muted: a muted player can still interrupt the user's music.
///
/// The video comes from our backend's fast copy, or from Telegram's if the backend's isn't there in time.
public final class EmotionStickerVideoView: UIView {
    public enum Source: String {
        case backend
        case telegram
    }

    public static let cornerRadius: CGFloat = 16.0
    /// A sticker's view can be gone for a moment while the chat rearranges its messages.
    private static let hideDelay: Double = 0.3

    public private(set) var message: EmotionStickerMessage
    private let context: AccountContext
    private(set) var sticker: EmotionSticker
    private var rawMessage: EngineRawMessage

    /// Stays the same when a message that was being sent gets its final id.
    var stableId: UInt32 {
        return self.rawMessage.stableId
    }

    var sharedContext: SharedAccountContext {
        return self.context.sharedContext
    }

    /// Where the video being shown came from; nil until there is one.
    public private(set) var source: Source?
    /// Whether the picture is on screen, so that its sound can start in step with it.
    public private(set) var isReady = false
    /// Debug tests: when this view gave up waiting for the backend, in seconds since it was made.
    public private(set) var fallbackDelay: Double?

    private let createdAt = ProcessInfo.processInfo.systemUptime
    private var videoURL: URL?
    /// Without a video, looks for one again each time the sticker comes back on screen: the connection may be back.
    private var shouldFindVideoAgain = false
    /// Keeps Telegram's file readable while it's used: it can be a decrypted temporary copy.
    private var telegramFileLease: AnyObject?
    private let fetchDisposable = MetaDisposable()
    private let dataDisposable = MetaDisposable()

    private var loopPlayer: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var loopLayer: AVPlayerLayer?
    private var loopReadyObservation: NSKeyValueObservation?
    private var loopIsLoading = false

    private var soundPlayer: AVPlayer?
    private var soundLayer: AVPlayerLayer?
    private var soundReadyObservation: NSKeyValueObservation?
    private var soundEndObserver: NSObjectProtocol?

    private var becameActiveObserver: NSObjectProtocol?

    /// How much of the message the user can see, from 0 to 1.
    public var visibleFraction: CGFloat = 0.0 {
        didSet {
            if self.visibleFraction != oldValue {
                self.updateIsShown()
            }
        }
    }

    public var isShown: Bool {
        return self.visibleFraction > 0.0 && self.window != nil
    }

    public init(context: AccountContext, sticker: EmotionSticker, message: EngineRawMessage) {
        self.context = context
        self.sticker = sticker
        self.rawMessage = message
        self.message = EmotionStickerMessage(message: message, context: context)

        super.init(frame: CGRect())

        self.isUserInteractionEnabled = false
        self.clipsToBounds = true
        self.layer.cornerRadius = EmotionStickerVideoView.cornerRadius

        // The system pauses players in the background.
        self.becameActiveObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else {
                return
            }
            if self.isShown && self.soundPlayer == nil {
                self.loopPlayer?.play()
            }
            EmotionStickerSound.shared.scheduleAutoplay()
        }

        EmotionStickerSound.shared.register(self)
        self.findVideo()
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    deinit {
        self.fetchDisposable.dispose()
        self.dataDisposable.dispose()
        self.soundPlayer?.pause()
        self.loopPlayer?.pause()
        self.looper?.disableLooping()
        for observer in [self.becameActiveObserver, self.soundEndObserver] {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    /// Takes over a message that was updated. False if it's another sticker, which needs a view of its own.
    ///
    /// The user's own sticker changes its id and its file once Telegram has it. Its view stays, so that the picture
    /// doesn't blink and the sound isn't cut off.
    public func update(sticker: EmotionSticker, message: EngineRawMessage, context: AccountContext) -> Bool {
        let updated = EmotionStickerMessage(message: message, context: context)
        let isSameFile = self.sticker.file.fileId == sticker.file.fileId
        let isSameSticker = self.sticker.hash != nil && self.sticker.hash == sticker.hash
        guard (isSameFile && self.message == updated) || (isSameSticker && self.stableId == message.stableId && self.message.chat == updated.chat) else {
            return false
        }
        self.message = updated
        self.sticker = sticker
        self.rawMessage = message
        return true
    }

    override public func layoutSubviews() {
        super.layoutSubviews()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.loopLayer?.frame = self.bounds
        self.soundLayer?.frame = self.bounds
        CATransaction.commit()
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()

        self.updateIsShown()
    }

    // MARK: Finding the video

    private func findVideo() {
        if let hash = self.sticker.hash, let file = EmotionStickerCache.shared.cachedFile(hash: hash) {
            self.setVideo(url: file, source: .backend)
            return
        }
        // If Telegram's copy is on the phone already it can play right now.
        let resources = self.context.engine.resources
        self.dataDisposable.set((resources.data(resource: EngineMediaResource(self.sticker.file.resource))
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self, self.videoURL == nil else {
                return
            }
            if data.isComplete {
                self.useTelegramFile(data)
            } else if let hash = self.sticker.hash {
                EmotionStickerCache.shared.fetch(hash: hash, settled: { [weak self] file in
                    guard let self, self.videoURL == nil else {
                        return
                    }
                    if let file {
                        self.setVideo(url: file, source: .backend)
                    } else {
                        self.fetchFromTelegram()
                    }
                })
            } else {
                self.fetchFromTelegram()
            }
        }))
    }

    private func fetchFromTelegram() {
        self.fallbackDelay = ProcessInfo.processInfo.systemUptime - self.createdAt
        let fileReference = FileMediaReference.message(message: MessageReference(self.rawMessage), media: self.sticker.file)
        self.fetchDisposable.set(freeMediaFileInteractiveFetched(account: self.context.account, userLocation: .peer(self.rawMessage.id.peerId), fileReference: fileReference).start())
        self.dataDisposable.set((self.context.engine.resources.data(resource: EngineMediaResource(self.sticker.file.resource))
        |> filter { $0.isComplete }
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self, self.videoURL == nil else {
                return
            }
            self.useTelegramFile(data)
        }))
    }

    private func useTelegramFile(_ data: EngineMediaResource.ResourceData) {
        // The player goes by the file's extension.
        guard let lease = data.lease(fileName: "sticker.mp4") else {
            return
        }
        self.telegramFileLease = lease
        self.setVideo(url: lease.url, source: .telegram)
    }

    private func setVideo(url: URL, source: Source) {
        self.videoURL = url
        self.source = source
        self.updateIsShown()
    }

    // MARK: The silent loop

    private func updateIsShown() {
        if self.isShown {
            if let loopPlayer = self.loopPlayer {
                if self.soundPlayer == nil {
                    loopPlayer.play()
                }
                EmotionStickerSound.shared.scheduleAutoplay()
            } else if self.videoURL != nil {
                self.startLoop()
            } else if self.shouldFindVideoAgain {
                self.shouldFindVideoAgain = false
                self.findVideo()
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + EmotionStickerVideoView.hideDelay) { [weak self] in
                guard let self, !self.isShown else {
                    return
                }
                EmotionStickerSound.shared.stop(self)
                self.removeLoop()
                self.shouldFindVideoAgain = true
            }
        }
    }

    private func startLoop() {
        guard let videoURL = self.videoURL, !self.loopIsLoading else {
            return
        }
        self.loopIsLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let item = EmotionStickerVideoView.makeSilentItem(url: videoURL)
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                self.loopIsLoading = false
                guard let item, self.isShown, self.loopPlayer == nil else {
                    return
                }
                self.showLoop(item: item)
            }
        }
    }

    private static func makeSilentItem(url: URL) -> AVPlayerItem? {
        let asset = AVURLAsset(url: url)
        let composition = AVMutableComposition()
        guard let track = asset.tracks(withMediaType: .video).first, let silentTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return nil
        }
        do {
            try silentTrack.insertTimeRange(track.timeRange, of: track, at: .zero)
        } catch {
            return nil
        }
        silentTrack.preferredTransform = track.preferredTransform
        return AVPlayerItem(asset: composition)
    }

    private func showLoop(item: AVPlayerItem) {
        let player = AVQueuePlayer()
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        self.looper = AVPlayerLooper(player: player, templateItem: item)
        self.loopPlayer = player

        let layer = self.makeLayer(player: player)
        self.loopLayer = layer
        self.loopReadyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else {
                return
            }
            DispatchQueue.main.async {
                guard let self, self.loopLayer === layer, !self.isReady else {
                    return
                }
                self.isReady = true
                EmotionStickerSound.shared.scheduleAutoplay()
            }
        }
        player.play()
    }

    private func removeLoop() {
        self.isReady = false
        self.loopReadyObservation = nil
        self.loopPlayer?.pause()
        self.looper?.disableLooping()
        self.loopLayer?.removeFromSuperlayer()
        self.loopPlayer = nil
        self.looper = nil
        self.loopLayer = nil
    }

    private func makeLayer(player: AVPlayer) -> AVPlayerLayer {
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.frame = self.bounds
        self.layer.addSublayer(layer)
        return layer
    }

    // MARK: Sound

    /// Seconds of sound played so far; nil when it isn't playing.
    public var soundPosition: Double? {
        return self.soundPlayer.map { $0.currentTime().seconds }
    }

    /// Plays the video from the start with its sound, once. Called by `EmotionStickerSound` only.
    func startSound(ended: @escaping () -> Void) {
        self.stopSound()
        guard let videoURL = self.videoURL else {
            ended()
            return
        }

        let item = EmotionStickerVideoView.makeSoundItem(url: videoURL)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.allowsExternalPlayback = false
        self.soundPlayer = player

        // The loop stays visible until the first picture of this one is there.
        let layer = self.makeLayer(player: player)
        self.soundLayer = layer
        self.soundReadyObservation = layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else {
                return
            }
            DispatchQueue.main.async {
                guard let self, self.soundLayer === layer else {
                    return
                }
                self.loopPlayer?.pause()
            }
        }
        self.soundEndObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in
            ended()
        }
        player.play()
    }

    private static func makeSoundItem(url: URL) -> AVPlayerItem {
        #if DEBUG
        // The build machines' simulators hang on any video with a sound track, so the tests there play without it.
        if ProcessInfo.processInfo.arguments.contains("--emotion-no-sound-track"), let item = self.makeSilentItem(url: url) {
            return item
        }
        #endif
        return AVPlayerItem(url: url)
    }

    func stopSound() {
        guard let soundPlayer = self.soundPlayer else {
            return
        }
        soundPlayer.pause()
        self.soundReadyObservation = nil
        if let soundEndObserver = self.soundEndObserver {
            NotificationCenter.default.removeObserver(soundEndObserver)
            self.soundEndObserver = nil
        }
        self.soundLayer?.removeFromSuperlayer()
        self.soundLayer = nil
        self.soundPlayer = nil

        if self.isShown {
            self.loopPlayer?.play()
        }
    }
}
