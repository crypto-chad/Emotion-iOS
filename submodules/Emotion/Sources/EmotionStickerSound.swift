import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import TelegramAudio
import AccountContext

/// What deciding about a sticker's sound needs to know of its message.
public struct EmotionStickerMessage: Equatable {
    public struct Chat: Hashable {
        let accountId: Int64
        let peerId: Int64

        var defaultsKey: String {
            return "emotion_sticker_heard_\(self.accountId)_\(self.peerId)"
        }
    }

    public let chat: Chat
    public let id: Int32
    /// Someone else sent it, and it was delivered to this chat: a scheduled message, say, wasn't yet.
    public let isReceived: Bool

    public init(message: EngineRawMessage, context: AccountContext) {
        self.chat = Chat(accountId: context.account.id.int64, peerId: message.id.peerId.toInt64())
        self.id = message.id.id
        self.isReceived = message.id.namespace == Namespaces.Message.Cloud && message.effectivelyIncoming(context.account.peerId)
    }
}

/// Decides when a sticker's sound plays. The rules are the Android app's (`EmotionStickerSound.java`):
///
/// A received sticker plays its sound by itself once, the first time the user sees it; after that only a tap plays
/// it. When several arrive together only the newest does: each chat remembers the newest sticker heard there, and
/// anything older counts as heard. The user's own sticker plays its sound once when it's sent. Only one sticker sounds
/// at a time.
///
/// Main thread only, except `noteInHistory`.
public final class EmotionStickerSound {
    public static let shared = EmotionStickerSound()

    public enum Event: Equatable {
        case startedByItself(Int32)
        case startedByTap(Int32)
        case stopped(Int32)
    }

    /// Lets stickers that arrive together all appear before choosing between them.
    private static let autoplayDelay: Double = 0.15
    /// How much of a sticker must be on screen for it to count as seen.
    private static let minVisibleFraction: CGFloat = 0.5

    /// How long the user's own sticker may take to appear in the chat and still be heard.
    private static let ownStickerWait: Double = 10.0

    /// A sticker the user is sending, until its sound starts.
    private struct OwnSticker {
        let chat: EmotionStickerMessage.Chat
        let hash: String
        /// The user's earlier messages with the same sticker mustn't play instead.
        let shownBefore: Set<UInt32>
        let deadline: Double
    }

    /// Debug tests listen here.
    var onEvent: ((Event) -> Void)?

    private let views = NSHashTable<EmotionStickerVideoView>.weakObjects()
    private weak var soundingView: EmotionStickerVideoView?
    private var soundingId: Int32?
    /// Counts the times a sound was started, so that a late call about an earlier one is recognised.
    private var playIndex = 0
    private let audioSessionDisposable = MetaDisposable()
    private var autoplayIsScheduled = false
    private var ownSticker: OwnSticker?

    private let newestReceived = Atomic<[EmotionStickerMessage.Chat: Int32]>(value: [:])

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.stop()
        }
    }

    // MARK: What's in the chats

    /// Called for every message a chat has loaded, on screen or not, on any thread: a sticker on screen doesn't
    /// play by itself while a newer unheard one is further down.
    public func noteInHistory(message: EngineRawMessage, context: AccountContext) {
        guard EmotionSticker(message: message) != nil else {
            return
        }
        let message = EmotionStickerMessage(message: message, context: context)
        guard message.isReceived else {
            return
        }
        let _ = self.newestReceived.modify { current in
            var updated = current
            updated[message.chat] = max(updated[message.chat] ?? 0, message.id)
            return updated
        }
    }

    func register(_ view: EmotionStickerVideoView) {
        self.views.add(view)
    }

    var visibleViews: [EmotionStickerVideoView] {
        return self.views.allObjects.filter { $0.isShown }
    }

    private func heardUpTo(_ chat: EmotionStickerMessage.Chat) -> Int32 {
        return Int32(clamping: UserDefaults.standard.integer(forKey: chat.defaultsKey))
    }

    private func markHeard(_ message: EmotionStickerMessage) {
        if message.isReceived && message.id > self.heardUpTo(message.chat) {
            UserDefaults.standard.set(Int(message.id), forKey: message.chat.defaultsKey)
        }
    }

    /// Call right before sending a sticker to a chat: its sound plays once when it appears there.
    public func willSend(hash: String, to peerId: EnginePeer.Id, context: AccountContext) {
        self.ownSticker = OwnSticker(
            chat: EmotionStickerMessage.Chat(accountId: context.account.id.int64, peerId: peerId.toInt64()),
            hash: hash,
            shownBefore: Set(self.views.allObjects.map { $0.stableId }),
            deadline: ProcessInfo.processInfo.systemUptime + EmotionStickerSound.ownStickerWait
        )
    }

    // MARK: Playing

    /// Called whenever a sticker may have become the one to play by itself.
    func scheduleAutoplay() {
        if self.autoplayIsScheduled {
            return
        }
        self.autoplayIsScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + EmotionStickerSound.autoplayDelay) {
            self.autoplayIsScheduled = false
            self.autoplay()
        }
    }

    private func autoplay() {
        guard UIApplication.shared.applicationState == .active else {
            return
        }
        if let own = self.ownSticker {
            if ProcessInfo.processInfo.systemUptime > own.deadline {
                self.ownSticker = nil
            } else if let view = self.visibleViews.first(where: { view in
                return view.isReady && view.visibleFraction >= EmotionStickerSound.minVisibleFraction && view.message.chat == own.chat
                    && view.sticker.hash == own.hash && !own.shownBefore.contains(view.stableId)
            }) {
                self.ownSticker = nil
                self.play(view, byTap: false)
                return
            }
        }
        let newestReceived = self.newestReceived.with { $0 }
        guard let view = self.visibleViews.first(where: { view in
            let message = view.message
            return view.isReady && view.visibleFraction >= EmotionStickerSound.minVisibleFraction && message.isReceived
                && message.id == newestReceived[message.chat] && message.id > self.heardUpTo(message.chat)
        }) else {
            return
        }
        self.play(view, byTap: false)
    }

    /// A tap on a sticker: turns its sound off if it's playing, otherwise plays it from the start.
    public func toggle(_ view: EmotionStickerVideoView) {
        if self.soundingView === view {
            self.stop()
        } else if view.source != nil {
            self.play(view, byTap: true)
        }
    }

    private func play(_ view: EmotionStickerVideoView, byTap: Bool) {
        self.stop()
        self.markHeard(view.message)
        // Never over a call.
        if let callManager = view.callManager, callManager.hasActiveCall || callManager.hasActiveGroupCall {
            return
        }

        let id = view.message.id
        self.soundingView = view
        self.soundingId = id
        self.playIndex += 1
        let playIndex = self.playIndex
        // By itself a sticker respects the phone's silent switch. After a tap it's heard anyway, like other videos.
        self.audioSessionDisposable.set(view.audioSession.push(audioSessionType: byTap ? .play(mixWithOthers: false) : .ambient, activate: { [weak self, weak view] _ in
            DispatchQueue.main.async {
                guard let self, let view, self.soundingView === view, self.playIndex == playIndex, view.soundPosition == nil else {
                    return
                }
                view.startSound(ended: { [weak self, weak view] in
                    if let self, let view {
                        self.stop(view)
                    }
                })
                self.onEvent?(byTap ? .startedByTap(id) : .startedByItself(id))
            }
        }, deactivate: { [weak self] _ in
            return Signal { subscriber in
                DispatchQueue.main.async {
                    if let self, self.playIndex == playIndex {
                        self.stop()
                    }
                    subscriber.putCompletion()
                }
                return EmptyDisposable
            }
        }))
    }

    /// Stops this sticker's sound if it's the one playing.
    func stop(_ view: EmotionStickerVideoView) {
        if self.soundingView === view {
            self.stop()
        }
    }

    private func stop() {
        guard let id = self.soundingId else {
            return
        }
        let view = self.soundingView
        self.soundingId = nil
        self.soundingView = nil
        view?.stopSound()
        self.audioSessionDisposable.set(nil)
        self.onEvent?(.stopped(id))
    }
}

private extension EmotionStickerVideoView {
    var audioSession: ManagedAudioSession {
        return self.sharedContext.mediaManager.audioSession
    }

    var callManager: PresentationCallManager? {
        return self.sharedContext.callManager
    }
}
