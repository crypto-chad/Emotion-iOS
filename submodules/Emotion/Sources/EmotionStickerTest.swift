#if DEBUG
import Foundation
import UIKit
import SwiftSignalKit
import TelegramCore
import AccountContext

/// Debug builds only: receives sound stickers in a chat that exists only on this device and checks what the user
/// would see and hear.
///
/// Launch arguments: `--ui-test --emotion-backend <local server> --emotion-sticker-test <hash>,<hash>,<slow hash>`.
/// `--ui-test` is Telegram's own: it wipes the app's data at every start. The server is
/// `build-system/emotion/sticker_server.py`; it answers for the slow hash later than a sticker waits.
///
/// Taps are made by calling what the tap gesture calls, so the gesture itself isn't covered. "Sound plays" means
/// that the player with the sound moved through the video; nothing listens to the result. On the build machines
/// `--emotion-no-sound-track` leaves the sound track out as well, so only an iPhone shows that a sticker is heard.
public final class EmotionStickerTest {
    private static let test = "stickers"
    /// The first chat message that isn't a sticker: an ordinary video.
    private static let ordinaryId: Int32 = 9

    private let hashes: [String]
    private var isStarted = false
    private var events: [EmotionStickerSound.Event] = []
    private var failures = 0

    /// Nil unless the launch arguments ask for this test.
    public init?(arguments: [String]) {
        guard arguments.contains("--ui-test"), let index = arguments.firstIndex(of: "--emotion-sticker-test"), index + 1 < arguments.count else {
            return nil
        }
        let hashes = arguments[index + 1].split(separator: ",").map(String.init)
        guard hashes.count == 3 else {
            return nil
        }
        self.hashes = hashes
    }

    /// Call when the app shows the sign-in screen for `account`.
    public func start(account: UnauthorizedAccount, sharedContext: SharedAccountContext) {
        guard !self.isStarted, account.testingEnvironment else {
            return
        }
        self.isStarted = true
        self.log(.start, "opening the offline account" + (ProcessInfo.processInfo.arguments.contains("--emotion-no-sound-track") ? ", videos play WITHOUT their sound track" : ""))
        EmotionStickerSound.shared.onEvent = { [weak self] event in
            self?.events.append(event)
        }
        Task { @MainActor in
            await self.run(account: account, sharedContext: sharedContext)
            self.log(self.failures == 0 ? .done : .fail, "finished, \(self.failures) failed")
        }
    }

    @MainActor
    private func run(account: UnauthorizedAccount, sharedContext: SharedAccountContext) async {
        await self.complete(EmotionOfflineChat.signIn(account: account, accountManager: sharedContext.accountManager))
        let accountId = account.id
        var openedContext: AccountContext?
        let disposable = (sharedContext.activeAccountContexts
        |> deliverOnMainQueue).start(next: { value in
            openedContext = value.accounts.first(where: { $0.0 == accountId })?.1
        })
        let isOpen = await self.wait(seconds: 30.0, until: { openedContext != nil })
        disposable.dispose()
        self.check("account opened", isOpen, "")
        guard let context = openedContext else {
            return
        }

        let friend = EmotionOfflineChat.friendPeerId
        await self.sleep(2.0)
        sharedContext.navigateToChat(accountId: accountId, peerId: friend, messageId: nil)
        await self.sleep(3.0)

        await self.checkArrival(context: context)
        await self.checkTaps()
        await self.checkFallback(context: context, sharedContext: sharedContext)
    }

    /// Two stickers and an ordinary video arrive together: only the newest sticker is heard, once.
    @MainActor
    private func checkArrival(context: AccountContext) async {
        self.events = []
        await self.complete(EmotionOfflineChat.receive([
            EmotionOfflineChat.IncomingVideo(id: EmotionStickerTest.ordinaryId, caption: "An ordinary video", fileName: "video.mp4", width: 640, height: 360),
            self.sticker(id: 10, hash: self.hashes[0], width: 360, height: 640),
            self.sticker(id: 11, hash: self.hashes[1], width: 640, height: 360)
        ], account: context.account))

        let areShown = await self.wait(seconds: 20.0, until: { [10, 11].allSatisfy { self.view($0)?.isReady == true } })
        self.check("both stickers show their video", areShown, self.describeViews())
        self.check("both come from the backend", [10, 11].allSatisfy { self.view($0)?.source == .backend }, self.describeViews())
        self.check("both are square", [10, 11].allSatisfy { self.view($0)?.bounds.size == CGSize(width: 184.0, height: 184.0) }, self.describeViews())
        self.check("an ordinary video isn't a sticker", self.view(EmotionStickerTest.ordinaryId) == nil, "")

        let farthest = await self.farthestSoundPosition(id: 11, seconds: 10.0)
        self.check("the newest plays its sound to the end", farthest > 2.0, String(format: "reached %.2f of 2.5 s", farthest))
        // Longer than a sticker, so a second round would show.
        self.log(.start, "take screenshot arrival")
        await self.sleep(5.0)
        self.check("only the newest played, once", self.events == [.startedByItself(11), .stopped(11)], "\(self.events)")
    }

    @MainActor
    private func checkTaps() async {
        self.events = []
        guard let older = self.view(10), let newer = self.view(11) else {
            self.check("taps", false, "the stickers aren't on screen: \(self.describeViews())")
            return
        }
        EmotionStickerSound.shared.toggle(older)
        let olderPlays = await self.wait(seconds: 5.0, until: { (older.soundPosition ?? 0.0) > 0.5 })
        self.check("a tap plays an older sticker", olderPlays, "\(self.events)")

        EmotionStickerSound.shared.toggle(newer)
        let newerPlays = await self.wait(seconds: 5.0, until: { (newer.soundPosition ?? 0.0) > 0.5 })
        self.check("a tap on another stops the first", newerPlays && older.soundPosition == nil, "\(self.events)")

        EmotionStickerSound.shared.toggle(newer)
        await self.sleep(4.0)
        self.check("a tap while it plays stops it", self.events == [.startedByTap(10), .stopped(10), .startedByTap(11), .stopped(11)], "\(self.events)")
    }

    /// The backend doesn't have one sticker and is slow with another. Then the chat is left and opened again.
    @MainActor
    private func checkFallback(context: AccountContext, sharedContext: SharedAccountContext) async {
        self.events = []
        let missingHash = String(repeating: "d", count: 64)
        let missing = self.sticker(id: 12, hash: missingHash, width: 360, height: 640)
        await self.complete(EmotionOfflineChat.receive([missing, self.sticker(id: 13, hash: self.hashes[2], width: 480, height: 480)], account: context.account))

        let gaveUp = await self.wait(seconds: 10.0, until: { [12, 13].allSatisfy { self.view($0)?.fallbackDelay != nil } })
        self.check("both ask Telegram for its copy", gaveUp, self.describeViews())
        let slowDelay = self.view(13)?.fallbackDelay ?? 0.0
        self.check("a slow backend is waited for 1.5 s", slowDelay >= 1.4 && slowDelay < 2.5, String(format: "%.2f s", slowDelay))
        let isKept = await self.wait(seconds: 15.0, until: { EmotionStickerCache.shared.cachedFile(hash: self.hashes[2]) != nil })
        self.check("the slow download is kept for later", isKept, "")
        self.check("nothing played without a video", self.events.isEmpty, "\(self.events)")

        // Leave the chat, and let Telegram's copy of the missing one be on the phone by the time it's opened again.
        sharedContext.navigateToChat(accountId: context.account.id, peerId: EmotionOfflineChat.accountPeerId, messageId: nil)
        let isLeft = await self.wait(seconds: 10.0, until: { EmotionStickerSound.shared.visibleViews.isEmpty })
        self.check("the chat was left", isLeft, self.describeViews())
        if let copy = EmotionStickerCache.shared.cachedFile(hash: self.hashes[0]).flatMap({ try? Data(contentsOf: $0) }) {
            EmotionOfflineChat.storeTelegramCopy(copy, of: missing, account: context.account)
        }
        await self.sleep(1.0)
        sharedContext.navigateToChat(accountId: context.account.id, peerId: EmotionOfflineChat.friendPeerId, messageId: nil)

        let areShown = await self.wait(seconds: 20.0, until: { [12, 13].allSatisfy { self.view($0)?.isReady == true } })
        self.check("both show their video", areShown, self.describeViews())
        self.check("the missing one is Telegram's copy", self.view(12)?.source == .telegram, self.describeViews())
        self.check("the slow one is the kept copy", self.view(13)?.source == .backend, self.describeViews())
        let farthest = await self.farthestSoundPosition(id: 13, seconds: 10.0)
        await self.sleep(4.0)
        self.check("only the newest unheard played", farthest > 2.0 && self.events == [.startedByItself(13), .stopped(13)], String(format: "reached %.2f of 2.5 s, ", farthest) + "\(self.events)")
    }

    // MARK: Helpers

    private func sticker(id: Int32, hash: String, width: Int32, height: Int32) -> EmotionOfflineChat.IncomingVideo {
        return EmotionOfflineChat.IncomingVideo(id: id, caption: EmotionSticker.captionMarker, fileName: EmotionSticker.fileName(hash: hash), width: width, height: height)
    }

    private func view(_ id: Int32) -> EmotionStickerVideoView? {
        return EmotionStickerSound.shared.visibleViews.first(where: { $0.message.id == id })
    }

    private func describeViews() -> String {
        let views = EmotionStickerSound.shared.visibleViews.sorted(by: { $0.message.id < $1.message.id }).map { view in
            return "\(view.message.id): \(view.source?.rawValue ?? "no video"), ready \(view.isReady), \(Int(view.bounds.width))x\(Int(view.bounds.height)), visible \(String(format: "%.2f", view.visibleFraction))"
        }
        return "app state \(UIApplication.shared.applicationState.rawValue), stickers [\(views.joined(separator: "; "))]"
    }

    /// Follows a sticker's sound until it stops and returns how far it got.
    @MainActor
    private func farthestSoundPosition(id: Int32, seconds: Double) async -> Double {
        var farthest = 0.0
        _ = await self.wait(seconds: seconds, until: {
            farthest = max(farthest, self.view(id)?.soundPosition ?? 0.0)
            return self.events.contains(.stopped(id))
        })
        return farthest
    }

    @MainActor
    private func wait(seconds: Double, until condition: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            if ProcessInfo.processInfo.systemUptime > deadline {
                return false
            }
            await self.sleep(0.05)
        }
        return true
    }

    @MainActor
    private func sleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000.0))
    }

    @MainActor
    private func complete(_ signal: Signal<Never, NoError>) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let _ = signal.start(completed: {
                continuation.resume()
            })
        }
    }

    private func check(_ name: String, _ passed: Bool, _ details: String) {
        if !passed {
            self.failures += 1
        }
        EmotionTestLog.result(test: EmotionStickerTest.test, status: passed ? .pass : .fail, details: details.isEmpty ? name : "\(name) (\(details))")
    }

    private func log(_ status: EmotionTestLog.Status, _ details: String) {
        EmotionTestLog.result(test: EmotionStickerTest.test + "-run", status: status, details: details)
    }
}
#endif
