import Foundation
import UIKit
import AsyncDisplayKit
import Display
import TelegramCore
import AccountContext
import TelegramPresentationData
import ChatPresentationInterfaceState
import ChatInterfaceState
import ChatTextInputPanelNode
import Emotion

extension ChatControllerImpl {
    /// Holding the sticker button next to the text field opens the sound stickers.
    func setupEmotionStickers() {
        let view: UIView = self.chatDisplayNode.view
        view.addGestureRecognizer(EmotionStickersRecognizer(accepts: { [weak self, weak view] touch in
            guard let self, let view, let peerId = self.chatLocation.peerId, peerId.namespace != Namespaces.Peer.SecretChat else {
                return false
            }
            guard let (panel, button) = self.emotionStickersButton() else {
                return false
            }
            return view.convert(button, from: panel).contains(touch.location(in: view))
        }, began: { [weak self] in
            self?.openEmotionStickers()
        }))
    }

    /// The sticker button's place in the input panel. The button shows a smile instead of a sticker while there is text.
    private func emotionStickersButton() -> (panel: UIView, frame: CGRect)? {
        guard let panel = self.chatDisplayNode.inputPanelNode as? ChatTextInputPanelNode, let frame = panel.frameForStickersButton() ?? panel.frameForEmojiButton() else {
            return nil
        }
        return (panel.view, frame)
    }

    private func openEmotionStickers() {
        if self.presentationInterfaceState.slowmodeState != nil, self.presentationInterfaceState.subject != .scheduledMessages {
            if let (panel, button) = self.emotionStickersButton() {
                self.interfaceInteraction?.displaySlowmodeTooltip(panel, button)
            }
            return
        }
        // To the server a sound sticker is a video. In the app it's a sticker, so both must be allowed.
        let permissions: [TelegramChatBannedRightsFlags] = [.banSendStickers, .banSendVideos]
        for permission in permissions {
            if let channel = self.presentationInterfaceState.renderedPeer?.peer as? TelegramChannel, channel.hasBannedPermission(permission) != nil {
                if !canBypassRestrictions(chatPresentationInterfaceState: self.presentationInterfaceState) {
                    self.interfaceInteraction?.openBoostToUnrestrict()
                    return
                }
            } else if let group = self.presentationInterfaceState.renderedPeer?.peer as? TelegramGroup, group.hasBannedPermission(permission) {
                return
            }
        }

        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        self.chatDisplayNode.dismissInput()
        EmotionStickerPicker.present(context: self.context, isDark: self.presentationData.theme.overallDarkAppearance, send: { [weak self] sticker in
            self?.sendEmotionSticker(sticker)
        })
    }

    private func sendEmotionSticker(_ sticker: EmotionOutgoingSticker) {
        self.presentPaidMessageAlertIfNeeded(completion: { [weak self] postpone in
            guard let self, let peerId = self.chatLocation.peerId else {
                return
            }
            self.chatDisplayNode.setupSendActionOnViewUpdate({ [weak self] in
                self?.updateChatPresentationInterfaceState(animated: true, interactive: false, {
                    $0.updatedInterfaceState { $0.withUpdatedReplyMessageSubject(nil).withUpdatedSendMessageEffect(nil).withUpdatedPostSuggestionState(nil) }
                })
            }, nil)

            if self.presentationInterfaceState.subject != .scheduledMessages {
                EmotionStickerSound.shared.willSend(hash: sticker.hash, to: peerId, context: self.context)
            }
            let message: EnqueueMessage = .message(
                text: sticker.text,
                attributes: [],
                inlineStickers: [:],
                mediaReference: sticker.media,
                threadId: self.chatLocation.threadId,
                replyToMessageId: self.presentationInterfaceState.interfaceState.replyMessageSubject?.subjectModel,
                replyToStoryId: nil,
                localGroupingKey: nil,
                correlationId: nil,
                bubbleUpEmojiOrStickersets: []
            )
            self.sendMessages(self.transformEnqueueMessages([message], postpone: postpone))
        })
    }
}

private final class EmotionStickersRecognizer: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    private let accepts: (UITouch) -> Bool
    private let began: () -> Void

    init(accepts: @escaping (UITouch) -> Bool, began: @escaping () -> Void) {
        self.accepts = accepts
        self.began = began

        super.init(target: nil, action: nil)

        self.delegate = self
        self.addTarget(self, action: #selector(self.stateChanged))
    }

    @objc private func stateChanged() {
        if self.state == .began {
            self.began()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return self.accepts(touch)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}
