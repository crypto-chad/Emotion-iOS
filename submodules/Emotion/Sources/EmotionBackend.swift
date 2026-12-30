import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext

/// Requests to emotion-backend that need to know who is asking.
///
/// The proof is signed Mini App data (init data): Telegram gives it to the signed-in account for our bot's Mini App,
/// the same data the Mini App would get if it were opened. Nothing is shown. The backend checks Telegram's signature
/// and accepts the data for an hour, so it's fetched again before that. The rules are the Android app's
/// (`EmotionAuth.java`).
///
/// Main thread only; the work happens in the background.
final class EmotionBackend {
    enum Failure: Error {
        /// Telegram didn't give us the signed data.
        case noSignIn
        case noConnection
        case refused(status: Int)
        case unreadable
    }

    static let shared = EmotionBackend()

    static let url: URL = {
        #if DEBUG
        // The simulator tests run their own small server.
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--emotion-backend"), index + 1 < arguments.count, let url = URL(string: arguments[index + 1]) {
            return url
        }
        #endif
        return URL(string: "https://emotion-backend.deniskaarediskaa.workers.dev")!
    }()

    private static let botUsername = "emotion_videosticker_bot"
    private static let miniAppName = "emotion"
    private static let refreshAfter: Double = 50.0 * 60.0
    private static let signInTimeout: Double = 10.0

    private let session: URLSession
    private var initData: [Int64: (value: String, fetchedAt: Date)] = [:]
    /// Everyone waiting for an account's data while it's being fetched.
    private var waiting: [Int64: [(String?) -> Void]] = [:]

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15.0
        self.session = URLSession(configuration: configuration)
    }

    // These ask as the given account and call `completion` once, on the main thread.

    func get<T: Decodable>(_ path: String, query: [String: String] = [:], context: AccountContext, completion: @escaping (Result<T, Failure>) -> Void) {
        self.send("GET", path, query: query, context: context, completion: { completion(EmotionBackend.decode($0)) })
    }

    func post<T: Decodable>(_ path: String, context: AccountContext, completion: @escaping (Result<T, Failure>) -> Void) {
        self.send("POST", path, context: context, completion: { completion(EmotionBackend.decode($0)) })
    }

    func delete(_ path: String, context: AccountContext, completion: @escaping (Result<Void, Failure>) -> Void) {
        self.send("DELETE", path, context: context, completion: { completion($0.map { _ in }) })
    }

    private static func decode<T: Decodable>(_ result: Result<Data, Failure>) -> Result<T, Failure> {
        return result.flatMap { data in
            do {
                return .success(try JSONDecoder().decode(T.self, from: data))
            } catch {
                Logger.shared.log("EmotionBackend", "Unreadable answer: \(error)")
                return .failure(.unreadable)
            }
        }
    }

    private static func requestURL(path: String, query: [String: String]) -> URL {
        let url = EmotionBackend.url.appendingPathComponent(path)
        guard !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // Left alone by URLComponents, but servers read it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url ?? url
    }

    private func send(_ method: String, _ path: String, query: [String: String] = [:], context: AccountContext, canSignInAgain: Bool = true, completion: @escaping (Result<Data, Failure>) -> Void) {
        self.withInitData(context: context) { initData in
            guard let initData else {
                completion(.failure(.noSignIn))
                return
            }
            var request = URLRequest(url: EmotionBackend.requestURL(path: path, query: query))
            request.httpMethod = method
            request.setValue("tma " + initData, forHTTPHeaderField: "Authorization")
            self.session.dataTask(with: request) { data, response, _ in
                let result: Result<Data, Failure>
                if let response = response as? HTTPURLResponse {
                    if (200 ..< 300).contains(response.statusCode) {
                        result = .success(data ?? Data())
                    } else {
                        result = .failure(.refused(status: response.statusCode))
                    }
                } else {
                    result = .failure(.noConnection)
                }
                DispatchQueue.main.async {
                    // The data can be older than it seems, for example if the phone's clock was changed.
                    if case .failure(.refused(status: 401)) = result, canSignInAgain {
                        self.initData.removeValue(forKey: context.account.id.int64)
                        self.send(method, path, query: query, context: context, canSignInAgain: false, completion: completion)
                        return
                    }
                    if case let .failure(failure) = result {
                        Logger.shared.log("EmotionBackend", "\(method) \(path): \(failure)")
                    }
                    completion(result)
                }
            }.resume()
        }
    }

    private func withInitData(context: AccountContext, completion: @escaping (String?) -> Void) {
        let accountId = context.account.id.int64
        if let known = self.initData[accountId] {
            let age = Date().timeIntervalSince(known.fetchedAt)
            if age >= 0.0 && age < EmotionBackend.refreshAfter {
                completion(known.value)
                return
            }
        }
        if self.waiting[accountId] != nil {
            self.waiting[accountId]?.append(completion)
            return
        }
        self.waiting[accountId] = [completion]

        let _ = (EmotionBackend.fetchInitData(context: context)
        |> deliverOnMainQueue).start(next: { value in
            if let value {
                self.initData[accountId] = (value, Date())
            } else {
                Logger.shared.log("EmotionBackend", "Telegram gave no signed data")
            }
            let waiting = self.waiting.removeValue(forKey: accountId) ?? []
            for completion in waiting {
                completion(value)
            }
        })
    }

    /// Gives exactly one value: the signed data, or nil if it can't be had.
    private static func fetchInitData(context: AccountContext) -> Signal<String?, NoError> {
        let engine = context.engine
        let bot: Signal<EnginePeer?, NoError> = engine.peers.resolvePeerByName(name: EmotionBackend.botUsername, referrer: nil)
        |> mapToSignal { result -> Signal<EnginePeer?, NoError> in
            switch result {
            case .progress:
                return .complete()
            case let .result(peer):
                return .single(peer)
            }
        }
        |> take(1)

        let initData: Signal<String?, NoError> = bot
        |> mapToSignal { bot -> Signal<String?, NoError> in
            guard let bot else {
                return .single(nil)
            }
            return engine.messages.requestAppWebView(peerId: bot.id, appReference: .shortName(peerId: bot.id, shortName: EmotionBackend.miniAppName), payload: nil, themeParams: nil, compact: false, fullscreen: false, allowWrite: false)
            |> map { result -> String? in
                return EmotionBackend.initData(url: result.url)
            }
            |> `catch` { _ -> Signal<String?, NoError> in
                return .single(nil)
            }
        }

        return initData
        |> timeout(EmotionBackend.signInTimeout, queue: Queue.mainQueue(), alternate: .single(nil))
        |> take(1)
    }

    /// The part of the URL after `#` carries `tgWebAppData=<encoded init data>`. Decoded once, it's the string that
    /// Telegram signed.
    static func initData(url: String) -> String? {
        guard let hashIndex = url.firstIndex(of: "#") else {
            return nil
        }
        let prefix = "tgWebAppData="
        for part in url[url.index(after: hashIndex)...].split(separator: "&") where part.hasPrefix(prefix) {
            return String(part.dropFirst(prefix.count)).removingPercentEncoding
        }
        return nil
    }
}
