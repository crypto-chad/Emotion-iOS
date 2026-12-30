import Foundation
import TelegramCore
import AccountContext

/// A pack of sound stickers, as the backend describes it.
struct EmotionPack: Codable, Equatable {
    struct Sticker: Codable, Equatable {
        let hash: String
    }

    let id: String
    let title: String
    let status: String
    let isPublic: Bool
    /// Nil for the user's own packs.
    let creatorName: String?
    let isOwn: Bool
    let isSaved: Bool
    let canSave: Bool
    let stickers: [Sticker]
}

/// A page of other people's public packs, each with its first few stickers.
struct EmotionPackPage: Decodable {
    struct Pack: Decodable {
        let id: String
        let title: String
        let creatorName: String?
        let stickerCount: Int
        var isSaved: Bool
        let previews: [EmotionPack.Sticker]
    }

    let packs: [Pack]
    /// Nil on the last page.
    let nextOffset: Int?
}

/// The account's own packs and the ones it saved. The last known list is kept on the phone, so that it's there at
/// once and without a connection.
///
/// Main thread only.
enum EmotionPacks {
    /// Posted when an account's list changed.
    static let changed = Notification.Name("EmotionPacksChanged")

    private struct List: Codable {
        let packs: [EmotionPack]
    }

    private struct StickerPlace: Decodable {
        let packId: String
    }

    // MARK: The account's list

    static func kept(context: AccountContext) -> [EmotionPack] {
        guard let data = try? Data(contentsOf: self.fileURL(context: context)), let list = try? JSONDecoder().decode(List.self, from: data) else {
            return []
        }
        return list.packs
    }

    /// Fetches the list and keeps it.
    static func refresh(context: AccountContext, completion: @escaping (Result<Void, EmotionBackend.Failure>) -> Void) {
        EmotionBackend.shared.get("api/me/packs", context: context) { (result: Result<List, EmotionBackend.Failure>) in
            if case let .success(list) = result {
                self.keep(list.packs, context: context)
            }
            completion(result.map { _ in })
        }
    }

    /// Adds someone else's pack to the account's list.
    static func save(packId: String, context: AccountContext, completion: @escaping (Result<EmotionPack, EmotionBackend.Failure>) -> Void) {
        EmotionBackend.shared.post("api/packs/\(packId)/save", context: context) { (result: Result<EmotionPack, EmotionBackend.Failure>) in
            if case let .success(pack) = result {
                self.keep(self.kept(context: context).filter { $0.id != pack.id } + [pack], context: context)
            }
            completion(result)
        }
    }

    /// Takes a saved pack off the account's list.
    static func remove(packId: String, context: AccountContext, completion: @escaping (Result<Void, EmotionBackend.Failure>) -> Void) {
        EmotionBackend.shared.delete("api/packs/\(packId)/save", context: context) { result in
            if case .success = result {
                self.keep(self.kept(context: context).filter { $0.id != packId }, context: context)
            }
            completion(result)
        }
    }

    private static func keep(_ packs: [EmotionPack], context: AccountContext) {
        if let data = try? JSONEncoder().encode(List(packs: packs)) {
            try? data.write(to: self.fileURL(context: context), options: .atomic)
        }
        NotificationCenter.default.post(name: self.changed, object: nil)
    }

    private static func fileURL(context: AccountContext) -> URL {
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("emotion_packs_\(context.account.peerId.toInt64()).json")
    }

    // MARK: Other packs

    static func pack(id: String, context: AccountContext, completion: @escaping (Result<EmotionPack, EmotionBackend.Failure>) -> Void) {
        EmotionBackend.shared.get("api/packs/\(id)", context: context, completion: completion)
    }

    /// The pack a received sticker belongs to. Refused with 404 if it isn't in one the account may see.
    static func pack(ofSticker hash: String, context: AccountContext, completion: @escaping (Result<EmotionPack, EmotionBackend.Failure>) -> Void) {
        EmotionBackend.shared.get("api/stickers/\(hash)", context: context) { (result: Result<StickerPlace, EmotionBackend.Failure>) in
            switch result {
            case let .success(place):
                self.pack(id: place.packId, context: context, completion: completion)
            case let .failure(failure):
                completion(.failure(failure))
            }
        }
    }

    static func browse(query: String, offset: Int, context: AccountContext, completion: @escaping (Result<EmotionPackPage, EmotionBackend.Failure>) -> Void) {
        EmotionBackend.shared.get("api/packs/browse", query: ["q": query, "offset": "\(offset)"], context: context, completion: completion)
    }
}
