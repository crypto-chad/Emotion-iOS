import Foundation
import TelegramCore

/// A sound sticker: an ordinary Telegram video message that carries an invisible marker in its caption.
/// Clients without this feature show it as a video. The format is the Android app's (`MessageObject`'s
/// `VIDEO_STICKER_CAPTION_SENTINEL` and `EmotionStickers`), so both apps show each other's stickers.
public struct EmotionSticker {
    public static let captionMarker = "\u{2060}\u{200C}\u{200D}\u{FEFF}\u{200B}\u{2060}\u{200D}"

    private static let fileNamePrefix = "emotion_"
    private static let fileNameSuffix = ".mp4"

    public let file: TelegramMediaFile
    /// The sticker's content hash, by which our backend serves a fast copy; nil if the file isn't named after one.
    public let hash: String?

    /// Nil if the message isn't a sound sticker.
    public init?(message: EngineRawMessage) {
        // Compared literally: Swift's own search works on whole characters, and these join their neighbours.
        guard (message.text as NSString).range(of: EmotionSticker.captionMarker, options: .literal).location != NSNotFound else {
            return nil
        }
        guard let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first else {
            return nil
        }
        guard file.isVideo && !file.isInstantVideo && !file.isAnimated && !file.isVideoSticker else {
            return nil
        }
        self.file = file
        self.hash = EmotionSticker.hash(fileName: file.fileName)
    }

    public static func fileName(hash: String) -> String {
        return self.fileNamePrefix + hash + self.fileNameSuffix
    }

    static func hash(fileName: String?) -> String? {
        guard let fileName, fileName.hasPrefix(self.fileNamePrefix), fileName.hasSuffix(self.fileNameSuffix) else {
            return nil
        }
        let hash = fileName.dropFirst(self.fileNamePrefix.count).dropLast(self.fileNameSuffix.count)
        guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) }) else {
            return nil
        }
        return String(hash)
    }
}
