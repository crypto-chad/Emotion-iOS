import Foundation

/// The backend's copies of stickers, kept on the phone by content hash: a sticker seen once is instant from then
/// on, in any chat. If the backend is slow or unreachable, the caller falls back to Telegram's copy.
///
/// Main thread only; downloads run in the background.
public final class EmotionStickerCache {
    public static let shared = EmotionStickerCache()

    /// How long a sticker waits for the backend before falling back to Telegram's copy.
    private static let maxPlaybackWait: Double = 1.5
    /// After a failure, don't make the next stickers wait for a backend that seems unreachable.
    private static let failureBackoff: Double = 60.0
    private static let maxFileSize: Int64 = 25 * 1024 * 1024
    private static let maxCacheSize: Int64 = 200 * 1024 * 1024

    private final class Download {
        var waitIsOver = false
        var listeners: [(URL?) -> Void] = []
        /// These wait for the end of the download, however long it takes.
        var finishListeners: [(URL?) -> Void] = []
    }

    private enum Outcome {
        case stored
        case notOnBackend
        case failed
    }

    private let directory: URL
    private let session: URLSession
    private var downloads: [String: Download] = [:]
    private var recentFailures: [String: Double] = [:]
    private var lastNetworkFailure: Double = -.infinity

    private init() {
        self.directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("emotion_stickers", isDirectory: true)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10.0
        configuration.httpMaximumConnectionsPerHost = 3
        self.session = URLSession(configuration: configuration)
    }

    public func cachedFile(hash: String) -> URL? {
        let url = self.fileURL(hash: hash)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Downloads the sticker unless it's cached. Calls `settled` once: with the file, or with nil if the backend
    /// doesn't have it, can't be reached or takes too long. A slow download still finishes, for the next time.
    public func fetch(hash: String, settled: @escaping (URL?) -> Void) {
        if let file = self.cachedFile(hash: hash) {
            settled(file)
            return
        }
        if let download = self.downloads[hash] {
            if download.waitIsOver {
                settled(nil)
            } else {
                download.listeners.append(settled)
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastFailure = self.recentFailures[hash], now - lastFailure < EmotionStickerCache.failureBackoff {
            settled(nil)
            return
        }

        let download = Download()
        self.downloads[hash] = download
        if now - self.lastNetworkFailure < EmotionStickerCache.failureBackoff {
            download.waitIsOver = true
            settled(nil)
        } else {
            download.listeners.append(settled)
            DispatchQueue.main.asyncAfter(deadline: .now() + EmotionStickerCache.maxPlaybackWait) {
                self.settle(download, file: nil)
            }
        }
        self.start(download, hash: hash)
    }

    /// Like `fetch`, but for a sticker that has nothing to fall back to: waits for the download to end, and tries even
    /// if the last one failed. Calls `finished` once, with nil if the sticker can't be had.
    func download(hash: String, finished: @escaping (URL?) -> Void) {
        if let file = self.cachedFile(hash: hash) {
            finished(file)
            return
        }
        if let download = self.downloads[hash] {
            download.finishListeners.append(finished)
            return
        }
        let download = Download()
        download.finishListeners.append(finished)
        self.downloads[hash] = download
        // A chat that wants the same sticker meanwhile waits no longer than usual.
        DispatchQueue.main.asyncAfter(deadline: .now() + EmotionStickerCache.maxPlaybackWait) {
            self.settle(download, file: nil)
        }
        self.start(download, hash: hash)
    }

    private func start(_ download: Download, hash: String) {
        let target = self.fileURL(hash: hash)
        let directory = self.directory
        self.session.downloadTask(with: EmotionBackend.url.appendingPathComponent("s/\(hash).mp4")) { temporaryFile, response, _ in
            // The temporary file is deleted when this returns, so it's moved here and not on the main thread.
            let outcome = EmotionStickerCache.store(temporaryFile: temporaryFile, response: response, target: target, directory: directory)
            DispatchQueue.main.async {
                self.downloads.removeValue(forKey: hash)
                let now = ProcessInfo.processInfo.systemUptime
                if outcome != .stored {
                    self.recentFailures[hash] = now
                }
                if outcome == .failed {
                    self.lastNetworkFailure = now
                }
                let file = outcome == .stored ? target : nil
                self.settle(download, file: file)
                for listener in download.finishListeners {
                    listener(file)
                }
            }
        }.resume()
    }

    private func settle(_ download: Download, file: URL?) {
        download.waitIsOver = true
        let listeners = download.listeners
        download.listeners = []
        for listener in listeners {
            listener(file)
        }
    }

    private func fileURL(hash: String) -> URL {
        return self.directory.appendingPathComponent(hash + ".mp4")
    }

    private static func store(temporaryFile: URL?, response: URLResponse?, target: URL, directory: URL) -> Outcome {
        guard let temporaryFile, let response = response as? HTTPURLResponse else {
            return .failed
        }
        if response.statusCode == 404 {
            return .notOnBackend
        }
        let fileManager = FileManager.default
        guard response.statusCode == 200, let size = fileSize(temporaryFile), size > 0 && size <= maxFileSize else {
            return .failed
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
            try fileManager.moveItem(at: temporaryFile, to: target)
        } catch {
            return .failed
        }
        trim(directory: directory, justAdded: target)
        return .stored
    }

    private static func fileSize(_ url: URL) -> Int64? {
        return ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    /// Deletes the oldest files once the cache is over its limit.
    private static func trim(directory: URL, justAdded: URL) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        var files: [(url: URL, size: Int64, date: Date)] = names.compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
                return nil
            }
            return (url, (attributes[.size] as? NSNumber)?.int64Value ?? 0, attributes[.modificationDate] as? Date ?? .distantPast)
        }
        var total = files.reduce(Int64(0), { $0 + $1.size })
        files.sort(by: { $0.date < $1.date })
        for file in files {
            if total <= maxCacheSize {
                break
            }
            if file.url.lastPathComponent != justAdded.lastPathComponent, (try? fileManager.removeItem(at: file.url)) != nil {
                total -= file.size
            }
        }
    }
}
