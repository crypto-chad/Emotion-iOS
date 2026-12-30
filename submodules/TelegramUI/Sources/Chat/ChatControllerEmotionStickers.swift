import Foundation
import UIKit
import AsyncDisplayKit
import Display
import TelegramCore
import AccountContext
import ChatPresentationInterfaceState
import ChatInterfaceState
import Emotion

/// Sending from `EmotionKeyboardView`, the sound stickers in the sticker keyboard.
extension ChatControllerImpl {
    /// Secret chats can't use Telegram's stored copies, and the poll editor's keyboard is only for emoji.
    var canShowEmotionStickers: Bool {
        guard let peerId = self.chatLocation.peerId, peerId.namespace != Namespaces.Peer.SecretChat else {
            return false
        }
        if case .customChatContents = self.presentationInterfaceState.subject {
            return false
        }
        return self.presentationInterfaceState.focusedPollAddOptionMessageId == nil
    }

    /// `sourceView` is where the user tapped.
    func sendEmotionSticker(_ sticker: EmotionOutgoingSticker, sourceView: UIView) {
        if self.presentationInterfaceState.slowmodeState != nil, self.presentationInterfaceState.subject != .scheduledMessages {
            self.interfaceInteraction?.displaySlowmodeTooltip(sourceView, sourceView.bounds)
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
