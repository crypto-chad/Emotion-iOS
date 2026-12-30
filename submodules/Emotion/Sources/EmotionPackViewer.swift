import Foundation
import UIKit
import AccountContext

/// Opens the screens about packs, in a sheet over the app.
public enum EmotionPackScreens {
    /// The pack that a received sticker belongs to.
    public static func showPack(ofSticker hash: String, context: AccountContext, isDark: Bool) {
        self.present(EmotionPackViewer(source: .sticker(hash: hash), title: "Pack", context: context), context: context, isDark: isDark)
    }

    static func showPack(_ pack: EmotionPack, context: AccountContext, isDark: Bool) {
        self.present(EmotionPackViewer(source: .pack(id: pack.id), title: pack.title, context: context), context: context, isDark: isDark)
    }

    static func browse(context: AccountContext, isDark: Bool) {
        self.present(EmotionPackBrowser(context: context), context: context, isDark: isDark)
    }

    static func showError(_ message: String, context: AccountContext, isDark: Bool) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.overrideUserInterfaceStyle = isDark ? .dark : .light
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        context.sharedContext.applicationBindings.presentNativeController(alert)
    }

    private static func present(_ controller: UIViewController, context: AccountContext, isDark: Bool) {
        let navigationController = UINavigationController(rootViewController: controller)
        navigationController.overrideUserInterfaceStyle = isDark ? .dark : .light
        navigationController.modalPresentationStyle = .pageSheet
        controller.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction(handler: { [weak navigationController] _ in
            navigationController?.dismiss(animated: true)
        }))
        context.sharedContext.applicationBindings.presentNativeController(navigationController)
    }
}

extension EmotionBackend.Failure {
    /// What to tell the user.
    var text: String {
        switch self {
        case .noSignIn:
            return "Couldn't sign in to the sticker server through Telegram."
        case .noConnection:
            return "Couldn't reach the sticker server. Check your connection."
        case let .refused(status):
            return "The sticker server refused the request (error \(status))."
        case .unreadable:
            return "The sticker server sent an answer this version doesn't understand."
        }
    }
}

/// Shows a pack's stickers and lets the user save the pack or remove it from the saved ones.
final class EmotionPackViewer: UIViewController {
    enum Source {
        case pack(id: String)
        case sticker(hash: String)
    }

    private let source: Source
    private let context: AccountContext
    /// Called with whether the pack is saved now, after the user saved or removed it.
    var savedChanged: ((Bool) -> Void)?

    private var pack: EmotionPack?
    private let grid: EmotionStickerGrid
    private let infoLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let actionButton = UIButton(configuration: .filled())

    init(source: Source, title: String, context: AccountContext) {
        self.source = source
        self.context = context
        self.grid = EmotionStickerGrid(context: context)

        super.init(nibName: nil, bundle: nil)

        self.title = title
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        self.view.backgroundColor = .systemBackground
        self.grid.showsTitles = false
        self.infoLabel.numberOfLines = 0
        self.infoLabel.textAlignment = .center
        self.infoLabel.font = .preferredFont(forTextStyle: .subheadline)
        self.infoLabel.textColor = .secondaryLabel
        self.actionButton.configuration?.buttonSize = .large
        self.actionButton.isHidden = true
        self.actionButton.addTarget(self, action: #selector(self.actionPressed), for: .touchUpInside)

        for view in [self.infoLabel, self.grid, self.spinner, self.actionButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        let area = self.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            self.infoLabel.topAnchor.constraint(equalTo: area.topAnchor, constant: 12.0),
            self.infoLabel.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 24.0),
            self.infoLabel.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -24.0),
            self.grid.topAnchor.constraint(equalTo: self.infoLabel.bottomAnchor, constant: 16.0),
            self.grid.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            self.grid.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            self.grid.bottomAnchor.constraint(equalTo: self.actionButton.topAnchor, constant: -12.0),
            self.actionButton.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 24.0),
            self.actionButton.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -24.0),
            self.actionButton.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -12.0),
            self.spinner.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
            self.spinner.centerYAnchor.constraint(equalTo: self.view.centerYAnchor)
        ])

        self.load()
    }

    private func load() {
        self.spinner.startAnimating()
        let completion: (Result<EmotionPack, EmotionBackend.Failure>) -> Void = { [weak self] result in
            guard let self else {
                return
            }
            self.spinner.stopAnimating()
            switch result {
            case let .success(pack):
                self.show(pack)
            case .failure(.refused(status: 404)):
                self.infoLabel.text = "This sticker isn't in a pack you can view."
            case let .failure(failure):
                self.infoLabel.text = failure.text
            }
        }
        switch self.source {
        case let .pack(id):
            EmotionPacks.pack(id: id, context: self.context, completion: completion)
        case let .sticker(hash):
            EmotionPacks.pack(ofSticker: hash, context: self.context, completion: completion)
        }
    }

    private func show(_ pack: EmotionPack) {
        self.pack = pack
        self.title = pack.title
        self.grid.packs = [pack]

        var lines = [pack.stickers.count == 1 ? "1 sticker" : "\(pack.stickers.count) stickers"]
        if pack.isOwn {
            lines.append(pack.isPublic ? "This is your public pack." : "This is your private pack: it isn't listed in Browse packs.")
        } else {
            if let creatorName = pack.creatorName {
                lines.append("By \(creatorName)")
            }
            if pack.status != "approved" {
                lines.append("This pack is waiting for moderation and can't be saved yet.")
            }
        }
        self.infoLabel.text = lines.joined(separator: "\n")
        self.showAction(isBusy: false)
    }

    private func showAction(isBusy: Bool) {
        guard let pack = self.pack else {
            return
        }
        self.actionButton.isHidden = pack.isOwn || !(pack.isSaved || (pack.canSave && !pack.stickers.isEmpty))
        self.actionButton.isEnabled = !isBusy
        self.actionButton.configuration?.title = pack.isSaved ? "Remove Pack" : "Save Pack"
        self.actionButton.configuration?.showsActivityIndicator = isBusy
    }

    @objc private func actionPressed() {
        guard let pack = self.pack else {
            return
        }
        self.showAction(isBusy: true)
        if pack.isSaved {
            EmotionPacks.remove(packId: pack.id, context: self.context, completion: { [weak self] result in
                self?.finishAction(result.map { _ in false })
            })
        } else {
            EmotionPacks.save(packId: pack.id, context: self.context, completion: { [weak self] result in
                self?.finishAction(result.map { _ in true })
            })
        }
    }

    private func finishAction(_ result: Result<Bool, EmotionBackend.Failure>) {
        switch result {
        case let .success(isSaved):
            if let pack = self.pack {
                self.pack = EmotionPack(id: pack.id, title: pack.title, status: pack.status, isPublic: pack.isPublic, creatorName: pack.creatorName, isOwn: pack.isOwn, isSaved: isSaved, canSave: pack.canSave, stickers: pack.stickers)
            }
            self.savedChanged?(isSaved)
        case let .failure(failure):
            let alert = UIAlertController(title: nil, message: failure.text, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        }
        self.showAction(isBusy: false)
    }
}
