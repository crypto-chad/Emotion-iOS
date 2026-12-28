#if DEBUG
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

/// Debug tests only: an account that exists only on this device, with one chat, so that receiving stickers can be
/// tested without signing in (Telegram switched off its test accounts). It never reaches Telegram: its connection
/// goes to a proxy that isn't there, because a server would answer that nobody is signed in and close the account.
enum EmotionOfflineChat {
    static let accountPeerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1000001))
    static let friendPeerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(1000002))

    struct IncomingVideo {
        var id: Int32
        var caption: String
        var fileName: String
        var width: Int32
        var height: Int32

        var resource: CloudDocumentMediaResource {
            return CloudDocumentMediaResource(datacenterId: 2, fileId: 900000 + Int64(self.id), accessHash: 1, size: 40000, fileReference: nil, fileName: self.fileName)
        }
    }

    /// Turns an account waiting for sign-in into a signed-in one. The app then opens it as usual.
    static func signIn(account: UnauthorizedAccount, accountManager: AccountManager<TelegramAccountManagerTypes>) -> Signal<Never, NoError> {
        let nowhere = ProxyServerSettings(host: "127.0.0.1", port: 9, connection: .socks5(username: nil, password: nil))
        let blockNetwork = updateProxySettingsInteractively(accountManager: accountManager, { _ in
            return ProxySettings(enabled: true, servers: [nowhere], activeServer: nowhere, useForCalls: false)
        })
        |> ignoreValues

        let fillAccount = account.postbox.transaction { transaction -> Void in
            transaction.updatePeersInternal([self.user(id: self.accountPeerId, name: "Test"), self.user(id: self.friendPeerId, name: "Friend")], update: { _, updated in
                return updated
            })
            if let hole = account.postbox.seedConfiguration.initializeChatListWithHole.topLevel {
                transaction.replaceChatListHole(groupId: .root, index: hole.index, hole: nil)
            }
            let now = Int32(Date().timeIntervalSince1970)
            transaction.setState(AuthorizedAccountState(isTestingEnvironment: account.testingEnvironment, masterDatacenterId: account.masterDatacenterId, peerId: self.accountPeerId, state: AuthorizedAccountState.State(pts: 1, qts: 1, date: now, seq: 1), invalidatedChannels: []))
            // The chat waits until it knows whether the friend has a business intro.
            transaction.updatePeerCachedData(peerIds: Set([self.friendPeerId]), update: { _, _ in
                return CachedUserData().withUpdatedBusinessIntro(nil)
            })
            // The whole history is known, so the chat doesn't wait for Telegram to send the rest. Messages are added
            // "in order", which says that none are missing between them.
            transaction.removeHole(peerId: self.friendPeerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... (Int32.max - 1))
            let _ = transaction.addMessages([self.message(id: 1, text: "Offline test chat", media: [])], location: .InOrder)
        }
        |> ignoreValues

        let switchAccount = accountManager.transaction { transaction -> Void in
            transaction.updateRecord(account.id, { _ in
                return AccountRecord(id: account.id, attributes: [
                    .environment(AccountEnvironmentAttribute(environment: account.testingEnvironment ? .test : .production)),
                    .sortOrder(AccountSortOrderAttribute(order: 1))
                ], temporarySessionId: nil)
            })
            transaction.setCurrentId(account.id)
            transaction.removeAuth()
        }
        |> ignoreValues

        return blockNetwork
        |> then(fillAccount)
        |> then(switchAccount)
    }

    /// Puts videos into the chat as if they had just arrived together.
    static func receive(_ videos: [IncomingVideo], account: Account) -> Signal<Never, NoError> {
        return account.postbox.transaction { transaction -> Void in
            let messages = videos.map { video -> StoreMessage in
                let file = TelegramMediaFile(
                    fileId: MediaId(namespace: Namespaces.Media.CloudFile, id: 900000 + Int64(video.id)),
                    partialReference: nil,
                    resource: video.resource,
                    previewRepresentations: [],
                    videoThumbnails: [],
                    immediateThumbnailData: nil,
                    mimeType: "video/mp4",
                    size: 40000,
                    attributes: [
                        .FileName(fileName: video.fileName),
                        .Video(duration: 2.5, size: PixelDimensions(width: video.width, height: video.height), flags: [.supportsStreaming], preloadSize: nil, coverTime: nil, videoCodec: nil)
                    ],
                    alternativeRepresentations: []
                )
                return self.message(id: video.id, text: video.caption, media: [file])
            }
            let _ = transaction.addMessages(messages, location: .InOrder)
        }
        |> ignoreValues
    }

    /// Makes it look as if Telegram's copy of a video had been downloaded.
    static func storeTelegramCopy(_ data: Data, of video: IncomingVideo, account: Account) {
        account.postbox.mediaBox.storeResourceData(video.resource.id, data: data, synchronous: true)
    }

    private static func message(id: Int32, text: String, media: [Media]) -> StoreMessage {
        return StoreMessage(
            id: MessageId(peerId: self.friendPeerId, namespace: Namespaces.Message.Cloud, id: id),
            customStableId: nil,
            globallyUniqueId: nil,
            groupingKey: nil,
            threadId: nil,
            timestamp: Int32(Date().timeIntervalSince1970) - 60 + id,
            flags: [.Incoming],
            tags: [],
            globalTags: [],
            localTags: [],
            forwardInfo: nil,
            authorId: self.friendPeerId,
            text: text,
            attributes: [],
            media: media
        )
    }

    private static func user(id: PeerId, name: String) -> TelegramUser {
        return TelegramUser(id: id, accessHash: .personal(1), firstName: name, lastName: nil, username: nil, phone: nil, photo: [], botInfo: nil, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
    }
}
#endif
