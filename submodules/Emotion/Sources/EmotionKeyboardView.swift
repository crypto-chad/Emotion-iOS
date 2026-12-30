import Foundation
import UIKit
import AccountContext

/// The sound stickers inside Telegram's sticker keyboard.
///
/// It lies on top of the keyboard. Closed, it's only a round button; open, it covers the keyboard with the account's
/// packs. Whether it was open is remembered, so the next time the keyboard shows what the user left.
///
/// Telegram's own keyboard isn't changed for this: most of the app would have to be compiled again.
public final class EmotionKeyboardView: UIView {
    private static let isOpenKey = "emotion_keyboard_open"
    private static let buttonSize: CGFloat = 40.0
    /// The height of the keyboard's own row of tabs, which the button stays above.
    private static let tabsHeight: CGFloat = 54.0
    private static let barHeight: CGFloat = 52.0
    private static let cornerRadius: CGFloat = 30.0

    private let context: AccountContext
    private let send: (EmotionOutgoingSticker, UIView) -> Void
    private let openChanged: () -> Void

    public private(set) var isOpen = false
    private var isDark = false
    private var insets = UIEdgeInsets()
    private var isSending = false
    private var changeObserver: NSObjectProtocol?

    private let openButton = UIButton(type: .system)
    private let panel = UIView()
    private let closeButton = UIButton(type: .system)
    private let browseButton = UIButton(type: .system)
    private let packBar = UIScrollView()
    private var packButtons: [UIButton] = []
    private let grid: EmotionStickerGrid
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let messageLabel = UILabel()
    private let messageButton = UIButton(type: .system)

    /// `send` gets the chosen sticker and the view it was tapped on. `openChanged` is called after the user opened or
    /// closed the stickers.
    public init(context: AccountContext, canStartOpen: Bool, send: @escaping (EmotionOutgoingSticker, UIView) -> Void, openChanged: @escaping () -> Void) {
        self.context = context
        self.send = send
        self.openChanged = openChanged
        self.grid = EmotionStickerGrid(context: context)

        super.init(frame: CGRect())

        self.openButton.setImage(UIImage(systemName: "speaker.wave.2.fill"), for: .normal)
        self.openButton.accessibilityLabel = "Sound stickers"
        self.openButton.layer.cornerRadius = EmotionKeyboardView.buttonSize / 2.0
        self.openButton.addTarget(self, action: #selector(self.openPressed), for: .touchUpInside)
        self.addSubview(self.openButton)

        self.setUpPanel()
        if canStartOpen && UserDefaults.standard.bool(forKey: EmotionKeyboardView.isOpenKey) {
            self.setOpen(true)
        }
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    deinit {
        if let changeObserver = self.changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
        }
    }

    private func setUpPanel() {
        self.panel.clipsToBounds = true
        self.panel.layer.cornerRadius = EmotionKeyboardView.cornerRadius
        self.panel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]

        self.closeButton.setImage(UIImage(systemName: "face.smiling"), for: .normal)
        self.closeButton.accessibilityLabel = "Telegram stickers"
        self.closeButton.addTarget(self, action: #selector(self.closePressed), for: .touchUpInside)
        self.browseButton.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
        self.browseButton.accessibilityLabel = "Browse packs"
        self.browseButton.addTarget(self, action: #selector(self.browsePressed), for: .touchUpInside)
        self.packBar.showsHorizontalScrollIndicator = false
        self.messageLabel.numberOfLines = 0
        self.messageLabel.textAlignment = .center
        self.messageLabel.font = .systemFont(ofSize: 15.0)
        self.messageLabel.textColor = .secondaryLabel
        self.messageButton.titleLabel?.font = .systemFont(ofSize: 15.0, weight: .semibold)

        self.grid.contentInsetAdjustmentBehavior = .never
        self.grid.tapped = { [weak self] hash, view in
            self?.sendSticker(hash: hash, from: view)
        }
        self.grid.menuActions = { [weak self] pack in
            return self?.menuActions(pack: pack) ?? []
        }

        for view in [self.grid, self.closeButton, self.packBar, self.browseButton, self.spinner, self.messageLabel, self.messageButton] {
            self.panel.addSubview(view)
        }
    }

    // MARK: Layout

    /// `insets` are what the keyboard keeps free at the sides and at the bottom.
    public func update(size: CGSize, insets: UIEdgeInsets, isDark: Bool, backgroundColor: UIColor, accentColor: UIColor) {
        self.frame = CGRect(origin: CGPoint(), size: size)
        self.insets = insets
        self.isDark = isDark
        self.overrideUserInterfaceStyle = isDark ? .dark : .light
        self.tintColor = accentColor
        self.panel.backgroundColor = backgroundColor
        self.openButton.backgroundColor = backgroundColor
        self.openButton.layer.borderWidth = 1.0 / UIScreen.main.scale
        self.openButton.layer.borderColor = UIColor(white: isDark ? 1.0 : 0.0, alpha: 0.15).cgColor

        let button = EmotionKeyboardView.buttonSize
        self.openButton.frame = CGRect(x: size.width - insets.right - 18.0 - button, y: size.height - insets.bottom - EmotionKeyboardView.tabsHeight - 8.0 - button, width: button, height: button)

        // A little lower than the keyboard, which bounces when it appears.
        self.panel.frame = CGRect(x: 0.0, y: 0.0, width: size.width, height: size.height + 32.0)
        let bar = EmotionKeyboardView.barHeight
        self.closeButton.frame = CGRect(x: insets.left + 10.0, y: 4.0, width: 44.0, height: bar - 8.0)
        self.browseButton.frame = CGRect(x: size.width - insets.right - 54.0, y: 4.0, width: 44.0, height: bar - 8.0)
        self.packBar.frame = CGRect(x: self.closeButton.frame.maxX, y: 0.0, width: max(0.0, self.browseButton.frame.minX - self.closeButton.frame.maxX), height: bar)
        self.grid.frame = CGRect(x: insets.left, y: bar, width: max(0.0, size.width - insets.left - insets.right), height: max(0.0, size.height - bar))
        self.grid.contentInset = UIEdgeInsets(top: 0.0, left: 0.0, bottom: insets.bottom + 8.0, right: 0.0)

        let middle = bar + (size.height - bar - insets.bottom) / 2.0
        self.spinner.center = CGPoint(x: size.width / 2.0, y: middle)
        self.messageLabel.frame = CGRect(x: insets.left + 32.0, y: middle - 72.0, width: max(0.0, size.width - insets.left - insets.right - 64.0), height: 80.0)
        self.messageButton.frame = CGRect(x: self.messageLabel.frame.minX, y: self.messageLabel.frame.maxY, width: self.messageLabel.frame.width, height: 44.0)
    }

    /// Closed, everything but the button belongs to Telegram's keyboard.
    override public func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let result = super.hitTest(point, with: event)
        return result === self ? nil : result
    }

    // MARK: Opening and closing

    @objc private func openPressed() {
        UserDefaults.standard.set(true, forKey: EmotionKeyboardView.isOpenKey)
        self.setOpen(true)
        self.openChanged()
    }

    @objc private func closePressed() {
        UserDefaults.standard.set(false, forKey: EmotionKeyboardView.isOpenKey)
        self.setOpen(false)
        self.openChanged()
    }

    @objc private func browsePressed() {
        EmotionPackScreens.browse(context: self.context, isDark: self.isDark)
    }

    private func setOpen(_ isOpen: Bool) {
        self.isOpen = isOpen
        self.openButton.isHidden = isOpen
        guard isOpen else {
            // Hiding it isn't enough: the gesture that expands the keyboard finds the lists in hidden views too, and
            // would then get in the way of scrolling Telegram's own stickers.
            self.panel.removeFromSuperview()
            return
        }
        self.addSubview(self.panel)
        if self.changeObserver == nil {
            self.changeObserver = NotificationCenter.default.addObserver(forName: EmotionPacks.changed, object: nil, queue: .main) { [weak self] _ in
                self?.showKeptPacks()
            }
        }
        self.showKeptPacks()
        self.refresh()
    }

    // MARK: The packs

    @objc private func refresh() {
        if self.grid.packs.isEmpty {
            self.showMessage(nil, button: nil, action: nil)
            self.spinner.startAnimating()
        }
        EmotionPacks.refresh(context: self.context, completion: { [weak self] result in
            guard let self else {
                return
            }
            self.spinner.stopAnimating()
            // Packs that are kept stay usable, so an error is only shown without any.
            guard self.grid.packs.isEmpty else {
                return
            }
            switch result {
            case .success:
                self.showNoPacks()
            case let .failure(failure):
                self.showMessage(failure.text, button: "Try Again", action: #selector(self.refresh))
            }
        })
    }

    private func showKeptPacks() {
        let hadPacks = !self.grid.packs.isEmpty
        let packs = EmotionPacks.kept(context: self.context).filter { !$0.stickers.isEmpty }
        if packs != self.grid.packs {
            self.grid.packs = packs
            self.showPackButtons()
        }
        if !packs.isEmpty {
            self.showMessage(nil, button: nil, action: nil)
        } else if hadPacks {
            self.showNoPacks()
        }
    }

    private func showNoPacks() {
        self.showMessage("You have no sound stickers yet. Save a pack, or make your own in the Android app.", button: "Browse Packs", action: #selector(self.browsePressed))
    }

    private func showMessage(_ message: String?, button: String?, action: Selector?) {
        self.messageLabel.text = message
        self.messageLabel.isHidden = message == nil
        self.messageButton.isHidden = action == nil
        self.messageButton.setTitle(button, for: .normal)
        self.messageButton.removeTarget(self, action: nil, for: .touchUpInside)
        if let action {
            self.messageButton.addTarget(self, action: action, for: .touchUpInside)
        }
    }

    private func showPackButtons() {
        for button in self.packButtons {
            button.removeFromSuperview()
        }
        self.packButtons = self.grid.packs.enumerated().map { index, pack in
            let button = UIButton(type: .custom)
            button.tag = index
            button.accessibilityLabel = pack.title
            button.frame = CGRect(x: 4.0 + CGFloat(index) * 44.0, y: 4.0, width: 44.0, height: 44.0)
            button.addTarget(self, action: #selector(self.packPressed(_:)), for: .touchUpInside)
            let picture = EmotionStickerPictureView(cornerRadius: 8.0)
            picture.isUserInteractionEnabled = false
            picture.frame = button.bounds.insetBy(dx: 5.0, dy: 5.0)
            picture.show(hash: pack.stickers.first?.hash)
            button.addSubview(picture)
            self.packBar.addSubview(button)
            return button
        }
        self.packBar.contentSize = CGSize(width: 8.0 + CGFloat(self.packButtons.count) * 44.0, height: EmotionKeyboardView.barHeight)
    }

    @objc private func packPressed(_ button: UIButton) {
        self.grid.scroll(toPack: button.tag)
    }

    private func menuActions(pack: EmotionPack) -> [UIAction] {
        let context = self.context
        let isDark = self.isDark
        var actions = [UIAction(title: "View Pack", image: UIImage(systemName: "square.grid.2x2"), handler: { _ in
            EmotionPackScreens.showPack(pack, context: context, isDark: isDark)
        })]
        if !pack.isOwn {
            actions.append(UIAction(title: "Remove Pack", image: UIImage(systemName: "trash"), attributes: .destructive, handler: { _ in
                EmotionPacks.remove(packId: pack.id, context: context, completion: { result in
                    if case let .failure(failure) = result {
                        EmotionPackScreens.showError(failure.text, context: context, isDark: isDark)
                    }
                })
            }))
        }
        return actions
    }

    // MARK: Sending

    private func sendSticker(hash: String, from view: UIView) {
        guard !self.isSending else {
            return
        }
        self.isSending = true
        view.alpha = 0.5
        EmotionStickerSender.prepare(hash: hash, context: self.context, completion: { [weak self, weak view] sticker in
            view?.alpha = 1.0
            guard let self else {
                return
            }
            self.isSending = false
            // The keyboard was closed in the meantime: the user changed their mind.
            guard self.window != nil && self.isOpen else {
                return
            }
            if let sticker {
                self.send(sticker, view ?? self)
            } else {
                EmotionPackScreens.showError("Couldn't download this sticker. Please try again.", context: self.context, isDark: self.isDark)
            }
        })
    }
}
