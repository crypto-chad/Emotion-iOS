import Foundation
import UIKit
import AVFoundation
import SwiftSignalKit
import TelegramAudio
import AccountContext

/// Plays a held sticker once, with its sound, for as long as it's held or its menu is open.
final class EmotionStickerPreview: UIViewController {
    private let stickerHash: String
    private let context: AccountContext

    private let pictureView = EmotionStickerPictureView(cornerRadius: 0.0)
    private let audioSessionDisposable = MetaDisposable()
    private var player: AVPlayer?
    private var playerLayer: AVPlayerLayer?
    private var isGone = false

    init(hash: String, context: AccountContext) {
        self.stickerHash = hash
        self.context = context

        super.init(nibName: nil, bundle: nil)

        self.preferredContentSize = CGSize(width: 260.0, height: 260.0)
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    deinit {
        self.player?.pause()
        self.audioSessionDisposable.dispose()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        self.view.addSubview(self.pictureView)
        self.pictureView.show(hash: self.stickerHash)
        EmotionStickerCache.shared.download(hash: self.stickerHash, finished: { [weak self] file in
            if let self, let file, !self.isGone {
                self.play(file: file)
            }
        })
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        self.pictureView.frame = self.view.bounds
        self.playerLayer?.frame = self.view.bounds
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)

        self.isGone = true
        self.player?.pause()
        self.audioSessionDisposable.set(nil)
    }

    private func play(file: URL) {
        let player = AVPlayer(url: file)
        player.actionAtItemEnd = .pause
        player.allowsExternalPlayback = false
        self.player = player

        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.frame = self.view.bounds
        self.view.layer.addSublayer(layer)
        self.playerLayer = layer

        // Never over a call.
        if let callManager = self.context.sharedContext.callManager, callManager.hasActiveCall || callManager.hasActiveGroupCall {
            player.isMuted = true
            player.play()
            return
        }
        self.audioSessionDisposable.set(self.context.sharedContext.mediaManager.audioSession.push(audioSessionType: .play(mixWithOthers: false), activate: { [weak self] _ in
            DispatchQueue.main.async {
                if let self, !self.isGone {
                    self.player?.play()
                }
            }
        }, deactivate: { [weak self] _ in
            return Signal { subscriber in
                DispatchQueue.main.async {
                    self?.player?.pause()
                    subscriber.putCompletion()
                }
                return EmptyDisposable
            }
        }))
    }
}
