import Foundation
import UIKit
import AVFoundation
import AccountContext

/// A sheet with the stickers of the account's own and saved packs. A tap sends one.
public final class EmotionStickerPicker: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private static let columns: CGFloat = 4.0
    private static let spacing: CGFloat = 8.0
    private static let margin: CGFloat = 16.0

    private let context: AccountContext
    private let send: (EmotionOutgoingSticker) -> Void
    private var packs: [EmotionPack] = []
    private var isSending = false

    private let collectionView = UICollectionView(frame: CGRect(), collectionViewLayout: UICollectionViewFlowLayout())
    private let spinner = UIActivityIndicatorView(style: .large)
    private let messageLabel = UILabel()
    private let retryButton = UIButton(type: .system)

    /// Calls `send` with the chosen sticker once the sheet is closed.
    public static func present(context: AccountContext, isDark: Bool, send: @escaping (EmotionOutgoingSticker) -> Void) {
        let navigationController = UINavigationController(rootViewController: EmotionStickerPicker(context: context, send: send))
        navigationController.overrideUserInterfaceStyle = isDark ? .dark : .light
        navigationController.modalPresentationStyle = .pageSheet
        navigationController.sheetPresentationController?.detents = [.medium(), .large()]
        navigationController.sheetPresentationController?.prefersGrabberVisible = true
        context.sharedContext.applicationBindings.presentNativeController(navigationController)
    }

    private init(context: AccountContext, send: @escaping (EmotionOutgoingSticker) -> Void) {
        self.context = context
        self.send = send

        super.init(nibName: nil, bundle: nil)

        self.title = "Sound Stickers"
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override public func viewDidLoad() {
        super.viewDidLoad()

        self.view.backgroundColor = .systemBackground
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(self.closePressed))

        self.collectionView.backgroundColor = .clear
        self.collectionView.alwaysBounceVertical = true
        self.collectionView.dataSource = self
        self.collectionView.delegate = self
        self.collectionView.register(EmotionStickerCell.self, forCellWithReuseIdentifier: "sticker")
        self.collectionView.register(EmotionPackTitleView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "title")
        self.collectionView.frame = self.view.bounds
        self.collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(self.collectionView)

        self.messageLabel.numberOfLines = 0
        self.messageLabel.textAlignment = .center
        self.messageLabel.textColor = .secondaryLabel
        self.retryButton.setTitle("Try Again", for: .normal)
        self.retryButton.addTarget(self, action: #selector(self.loadPacks), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [self.spinner, self.messageLabel, self.retryButton])
        stack.axis = .vertical
        stack.spacing = 12.0
        stack.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor, constant: 48.0),
            stack.leadingAnchor.constraint(equalTo: self.view.leadingAnchor, constant: 32.0),
            stack.trailingAnchor.constraint(equalTo: self.view.trailingAnchor, constant: -32.0)
        ])

        self.show(packs: EmotionPacks.kept(context: self.context))
        self.loadPacks()
    }

    @objc private func closePressed() {
        self.dismiss(animated: true)
    }

    // MARK: The list

    @objc private func loadPacks() {
        self.showStatus(message: nil, isLoading: self.packs.isEmpty, canRetry: false)
        EmotionPacks.fetch(context: self.context, completion: { [weak self] result in
            guard let self else {
                return
            }
            switch result {
            case let .success(packs):
                self.show(packs: packs)
                self.showStatus(message: self.packs.isEmpty ? "You have no sound stickers yet. Make or save a pack in the Android app and it will appear here." : nil, isLoading: false, canRetry: false)
            case let .failure(failure):
                // The kept list stays usable.
                if self.packs.isEmpty {
                    self.showStatus(message: EmotionStickerPicker.describe(failure), isLoading: false, canRetry: true)
                }
            }
        })
    }

    private func show(packs: [EmotionPack]) {
        self.packs = packs.filter { !$0.stickers.isEmpty }
        self.collectionView.reloadData()
    }

    private func showStatus(message: String?, isLoading: Bool, canRetry: Bool) {
        if isLoading {
            self.spinner.startAnimating()
        } else {
            self.spinner.stopAnimating()
        }
        self.messageLabel.text = message
        self.messageLabel.isHidden = message == nil
        self.retryButton.isHidden = !canRetry
    }

    private static func describe(_ failure: EmotionBackend.Failure) -> String {
        switch failure {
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

    // MARK: Sending

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard !self.isSending else {
            return
        }
        self.isSending = true
        let cell = collectionView.cellForItem(at: indexPath) as? EmotionStickerCell
        cell?.contentView.alpha = 0.5
        EmotionStickerSender.prepare(hash: self.packs[indexPath.section].stickers[indexPath.item].hash, context: self.context, completion: { [weak self] sticker in
            guard let self else {
                return
            }
            self.isSending = false
            cell?.contentView.alpha = 1.0
            // Closed in the meantime: the user changed their mind.
            guard let navigationController = self.navigationController, navigationController.presentingViewController != nil, !navigationController.isBeingDismissed else {
                return
            }
            guard let sticker else {
                let alert = UIAlertController(title: nil, message: "Couldn't download this sticker. Please try again.", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(alert, animated: true)
                return
            }
            let send = self.send
            self.dismiss(animated: true, completion: {
                send(sticker)
            })
        })
    }

    // MARK: Layout

    public func numberOfSections(in collectionView: UICollectionView) -> Int {
        return self.packs.count
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return self.packs[section].stickers.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "sticker", for: indexPath)
        (cell as? EmotionStickerCell)?.show(hash: self.packs[indexPath.section].stickers[indexPath.item].hash)
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "title", for: indexPath)
        (view as? EmotionPackTitleView)?.label.text = self.packs[indexPath.section].title
        return view
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let available = collectionView.bounds.width - EmotionStickerPicker.margin * 2.0 - EmotionStickerPicker.spacing * (EmotionStickerPicker.columns - 1.0)
        let side = max(1.0, (available / EmotionStickerPicker.columns).rounded(.down))
        return CGSize(width: side, height: side)
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, insetForSectionAt section: Int) -> UIEdgeInsets {
        return UIEdgeInsets(top: 0.0, left: EmotionStickerPicker.margin, bottom: 12.0, right: EmotionStickerPicker.margin)
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, minimumLineSpacingForSectionAt section: Int) -> CGFloat {
        return EmotionStickerPicker.spacing
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        return EmotionStickerPicker.spacing
    }

    public func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> CGSize {
        return CGSize(width: collectionView.bounds.width, height: 36.0)
    }

    override public func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        self.collectionView.collectionViewLayout.invalidateLayout()
    }
}

private final class EmotionPackTitleView: UICollectionReusableView {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)

        self.label.font = .systemFont(ofSize: 15.0, weight: .semibold)
        self.label.textColor = .secondaryLabel
        self.label.frame = self.bounds.insetBy(dx: 16.0, dy: 0.0)
        self.label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.addSubview(self.label)
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }
}

/// Shows a sticker's first picture.
private final class EmotionStickerCell: UICollectionViewCell {
    private static let pictures = NSCache<NSString, UIImage>()

    private let imageView = UIImageView()
    private var stickerHash: String?

    override init(frame: CGRect) {
        super.init(frame: frame)

        self.contentView.backgroundColor = .secondarySystemBackground
        self.contentView.layer.cornerRadius = 12.0
        self.contentView.clipsToBounds = true
        self.imageView.contentMode = .scaleAspectFill
        self.imageView.frame = self.contentView.bounds
        self.imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.contentView.addSubview(self.imageView)
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override func prepareForReuse() {
        super.prepareForReuse()

        self.contentView.alpha = 1.0
        self.imageView.image = nil
        self.stickerHash = nil
    }

    func show(hash: String) {
        self.stickerHash = hash
        if let picture = EmotionStickerCell.pictures.object(forKey: hash as NSString) {
            self.imageView.image = picture
            return
        }
        EmotionStickerCache.shared.download(hash: hash, finished: { [weak self] file in
            guard let file, let self, self.stickerHash == hash else {
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let picture = EmotionStickerCell.firstPicture(file: file)
                DispatchQueue.main.async {
                    guard let picture else {
                        return
                    }
                    EmotionStickerCell.pictures.setObject(picture, forKey: hash as NSString)
                    if let self, self.stickerHash == hash {
                        self.imageView.image = picture
                    }
                }
            }
        })
    }

    private static func firstPicture(file: URL) -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360.0, height: 360.0)
        return (try? generator.copyCGImage(at: .zero, actualTime: nil)).map { UIImage(cgImage: $0) }
    }
}
