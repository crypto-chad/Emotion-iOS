import Foundation
import AVFoundation
import TelegramCore
import AccountContext

/// A sound sticker ready to be put in a message.
public struct EmotionOutgoingSticker {
    public let hash: String
    public let media: AnyMediaReference

    /// The message's text: the invisible marker that makes the video a sticker.
    public var text: String {
        return EmotionSticker.captionMarker
    }
}

/// Makes stickers sendable.
///
/// A sticker is sent as a file on this phone, but Telegram uploads it only the first time: it then remembers its own
/// copy under `referenceHash` and sends that at once from then on. If the copy has expired by then, Telegram uploads
/// the file again by itself. Each account has its own copies, because one account can't send another's.
public enum EmotionStickerSender {
    /// What Telegram remembers its copy of a file under, or nil if the file isn't a sticker of ours.
    public static func referenceHash(localFilePath: String) -> Data? {
        guard let hash = EmotionSticker.hash(fileName: (localFilePath as NSString).lastPathComponent) else {
            return nil
        }
        return Data(("emotion:" + hash).utf8)
    }

    /// Downloads the sticker if it isn't on the phone. Calls `completion` once, on the main thread; with nil if the
    /// sticker can't be had. Main thread only.
    static func prepare(hash: String, context: AccountContext, completion: @escaping (EmotionOutgoingSticker?) -> Void) {
        EmotionStickerCache.shared.download(hash: hash, finished: { file in
            guard let file else {
                completion(nil)
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let sticker = EmotionStickerSender.makeSticker(hash: hash, file: file, context: context)
                DispatchQueue.main.async {
                    completion(sticker)
                }
            }
        })
    }

    private static func makeSticker(hash: String, file: URL, context: AccountContext) -> EmotionOutgoingSticker? {
        guard let data = try? Data(contentsOf: file) else {
            return nil
        }
        let asset = AVURLAsset(url: file)
        guard let track = asset.tracks(withMediaType: .video).first else {
            return nil
        }
        let size = track.naturalSize.applying(track.preferredTransform)
        let dimensions = PixelDimensions(width: Int32(abs(size.width).rounded()), height: Int32(abs(size.height).rounded()))
        guard dimensions.width > 0 && dimensions.height > 0 else {
            return nil
        }

        // Telegram gets the contents now, under the resource's id, so it doesn't matter that the kept file may be
        // gone by the time a message without a connection is finally sent. The path only carries the hash.
        let fileName = EmotionSticker.fileName(hash: hash)
        let path = file.deletingLastPathComponent().appendingPathComponent(fileName).path
        let resource = LocalFileReferenceMediaResource(localFilePath: path, randomId: Int64.random(in: Int64.min ... Int64.max), size: Int64(data.count))
        context.engine.resources.storeResourceData(id: EngineMediaResource(resource).id, data: data, synchronous: true)

        let media = TelegramMediaFile(
            fileId: EngineMedia.Id(namespace: Namespaces.Media.LocalFile, id: Int64.random(in: Int64.min ... Int64.max)),
            partialReference: nil,
            resource: resource,
            previewRepresentations: [],
            videoThumbnails: [],
            immediateThumbnailData: nil,
            mimeType: "video/mp4",
            size: Int64(data.count),
            attributes: [
                .FileName(fileName: fileName),
                .Video(duration: asset.duration.seconds, size: dimensions, flags: [.supportsStreaming], preloadSize: nil, coverTime: nil, videoCodec: nil)
            ],
            alternativeRepresentations: []
        )
        return EmotionOutgoingSticker(hash: hash, media: .standalone(media: media))
    }
}
