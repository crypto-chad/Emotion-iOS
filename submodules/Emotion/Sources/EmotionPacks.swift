import Foundation
import TelegramCore
import AccountContext

/// A pack of sound stickers, as the backend describes it.
struct EmotionPack: Codable {
    struct Sticker: Codable {
        let hash: String
    }

    let id: String
    let title: String
    let stickers: [Sticker]
}

/// The account's own packs and the ones it saved. The last known list is kept on the phone, so that it's there at
/// once and without a connection.
///
/// Main thread only.
enum EmotionPacks {
    private struct List: Codable {
        let packs: [EmotionPack]
    }

    static func kept(context: AccountContext) -> [EmotionPack] {
        guard let data = try? Data(contentsOf: self.fileURL(context: context)), let list = try? JSONDecoder().decode(List.self, from: data) else {
            return []
        }
        return list.packs
    }

    static func fetch(context: AccountContext, completion: @escaping (Result<[EmotionPack], EmotionBackend.Failure>) -> Void) {
        let fileURL = self.fileURL(context: context)
        EmotionBackend.shared.get("api/me/packs", context: context) { (result: Result<List, EmotionBackend.Failure>) in
            if case let .success(list) = result, let data = try? JSONEncoder().encode(list) {
                try? data.write(to: fileURL, options: .atomic)
            }
            completion(result.map { $0.packs })
        }
    }

    private static func fileURL(context: AccountContext) -> URL {
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("emotion_packs_\(context.account.peerId.toInt64()).json")
    }
}
