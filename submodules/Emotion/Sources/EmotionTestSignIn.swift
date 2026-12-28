import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext

/// Debug builds only: signs in to Telegram's test servers without anyone tapping, so tests can run in a
/// simulator. Creates the account if the number has none.
///
/// Launch arguments: `--ui-test --emotion-sign-in <number>,<number>,... [--emotion-accounts <count>]`.
/// `--ui-test` is Telegram's own: it puts the app on the test servers and wipes its data at every start.
/// Numbers look like 99966XYYYY, where X is the data center; their code is X five times. Give more numbers
/// than accounts: anyone can sign in to these and set a password, so one that can't be used is skipped.
///
/// All methods run on the main thread.
public final class EmotionTestSignIn {
    private static let test = "signin"
    private static let attemptTimeout: Double = 60.0

    private var numbers: [String]
    private let accountCount: Int
    private var signedInCount = 0
    private var startedAccountIds = Set<Int64>()

    private var attempt = 0
    private var attemptIsActive = false
    private let disposable = MetaDisposable()

    /// Nil unless the launch arguments ask for a test sign-in.
    public init?(arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
                return nil
            }
            return arguments[index + 1]
        }
        guard arguments.contains("--ui-test"), let list = value(after: "--emotion-sign-in") else {
            return nil
        }
        self.numbers = list.split(separator: ",").map(String.init).filter { number in
            return number.count == 10 && number.hasPrefix("99966") && number.allSatisfy { $0.isNumber }
        }
        self.accountCount = value(after: "--emotion-accounts").flatMap { Int($0) } ?? 1
        EmotionTestLog.result(test: EmotionTestSignIn.test, status: .start, details: "accounts wanted: \(self.accountCount), numbers: \(self.numbers.count)")
    }

    deinit {
        self.disposable.dispose()
    }

    /// Call when the app shows the sign-in screen for `account`. It's called again for each further account.
    public func start(account: UnauthorizedAccount, sharedContext: SharedAccountContext, apiId: Int32, apiHash: String) {
        guard account.testingEnvironment else {
            EmotionTestLog.result(test: EmotionTestSignIn.test, status: .fail, details: "the app is not on the test servers, not signing in")
            return
        }
        guard self.signedInCount < self.accountCount, self.startedAccountIds.insert(account.id.int64).inserted else {
            return
        }
        self.tryNextNumber(account: account, sharedContext: sharedContext, apiId: apiId, apiHash: apiHash)
    }

    private func tryNextNumber(account: UnauthorizedAccount, sharedContext: SharedAccountContext, apiId: Int32, apiHash: String) {
        guard !self.numbers.isEmpty else {
            EmotionTestLog.result(test: EmotionTestSignIn.test, status: .fail, details: "no numbers left, signed in to \(self.signedInCount) of \(self.accountCount) accounts")
            return
        }
        let number = self.numbers.removeFirst()
        let startTime = CFAbsoluteTimeGetCurrent()

        self.attempt += 1
        self.attemptIsActive = true
        let attempt = self.attempt

        let giveUp: (UnauthorizedAccount, String) -> Void = { [weak self] account, reason in
            guard let self, self.attemptIsActive, self.attempt == attempt else {
                return
            }
            self.attemptIsActive = false
            self.disposable.set(nil)
            EmotionTestLog.result(test: EmotionTestSignIn.test, status: .start, details: "number \(number) can't be used: \(reason)")
            self.tryNextNumber(account: account, sharedContext: sharedContext, apiId: apiId, apiHash: apiHash)
        }

        let finish: (UnauthorizedAccount, Bool) -> Void = { [weak self] account, isNew in
            guard let self, self.attemptIsActive, self.attempt == attempt else {
                return
            }
            // It only counts once the app itself has opened the account.
            let accountId = account.id.int64
            self.disposable.set((sharedContext.activeAccountContexts
            |> map { value -> Int64? in
                return value.accounts.first(where: { $0.0.int64 == accountId })?.1.account.peerId.id._internalGetInt64Value()
            }
            |> filter { $0 != nil }
            |> take(1)
            |> deliverOnMainQueue).start(next: { [weak self] userId in
                guard let self, let userId, self.attemptIsActive, self.attempt == attempt else {
                    return
                }
                self.attemptIsActive = false
                self.signedInCount += 1
                let seconds = String(format: "%.1f", CFAbsoluteTimeGetCurrent() - startTime)
                EmotionTestLog.result(test: EmotionTestSignIn.test, status: .pass, details: "account \(self.signedInCount) of \(self.accountCount): number \(number), user \(userId), \(isNew ? "new" : "existing"), \(seconds) s")
                if self.signedInCount < self.accountCount {
                    sharedContext.beginNewAuth(testingEnvironment: true)
                } else {
                    EmotionTestLog.result(test: EmotionTestSignIn.test, status: .done, details: "signed in to \(self.signedInCount) accounts")
                }
            }))
        }

        let signUp: (UnauthorizedAccount, AuthorizationSignUpData) -> Void = { [weak self] account, data in
            guard let self else {
                return
            }
            self.disposable.set((beginSignUp(account: account, data: data)
            |> deliverOnMainQueue).start(completed: { [weak self] in
                guard let self else {
                    return
                }
                self.disposable.set((signUpWithName(accountManager: sharedContext.accountManager, account: account, firstName: "Emotion", lastName: "Test", avatarData: nil, avatarVideo: nil, videoStartTimestamp: nil, disableJoinNotifications: true, forcedPasswordSetupNotice: { _ in nil })
                |> deliverOnMainQueue).start(error: { error in
                    giveUp(account, "sign-up failed: \(error)")
                }, completed: {
                    finish(account, true)
                }))
            }))
        }

        let enterCode: (UnauthorizedAccount, Int32) -> Void = { [weak self] account, codeLength in
            guard let self else {
                return
            }
            let dataCenterDigit = number[number.index(number.startIndex, offsetBy: 5)]
            let code = String(repeating: String(dataCenterDigit), count: Int(codeLength))
            self.disposable.set((authorizeWithCode(accountManager: sharedContext.accountManager, account: account, code: .phoneCode(code), termsOfService: nil, forcedPasswordSetupNotice: { _ in nil })
            |> deliverOnMainQueue).start(next: { result in
                switch result {
                case let .signUp(data):
                    signUp(account, data)
                case .loggedIn:
                    finish(account, false)
                }
            }, error: { error in
                giveUp(account, "the code was refused: \(error)")
            }))
        }

        let readState: (UnauthorizedAccount) -> Void = { [weak self] account in
            guard let self else {
                return
            }
            self.disposable.set((TelegramEngineUnauthorized(account: account).auth.state()
            |> take(1)
            |> deliverOnMainQueue).start(next: { state in
                guard case let .unauthorized(signInState)? = state else {
                    giveUp(account, "unexpected state after asking for a code")
                    return
                }
                switch signInState.contents {
                case let .confirmationCodeEntry(_, type, _, _, _, _, _, _):
                    switch type {
                    case let .sms(length), let .call(length), let .otherSession(length):
                        enterCode(account, length)
                    default:
                        giveUp(account, "the code goes to \(type)")
                    }
                case .passwordEntry:
                    giveUp(account, "it has a password")
                default:
                    giveUp(account, "unexpected step after asking for a code")
                }
            }))
        }

        Queue.mainQueue().after(EmotionTestSignIn.attemptTimeout, {
            giveUp(account, "no result after \(Int(EmotionTestSignIn.attemptTimeout)) s")
        })

        self.disposable.set((sendAuthorizationCode(accountManager: sharedContext.accountManager, account: account, phoneNumber: "+" + number, apiId: apiId, apiHash: apiHash, pushNotificationConfiguration: nil, firebaseSecretStream: .never(), syncContacts: false, forcedPasswordSetupNotice: { _ in nil })
        |> deliverOnMainQueue).start(next: { result in
            switch result {
            case let .sentCode(account):
                readState(account)
            case .loggedIn:
                finish(account, false)
            }
        }, error: { error in
            giveUp(account, "Telegram didn't send a code: \(error)")
        }))
    }
}
