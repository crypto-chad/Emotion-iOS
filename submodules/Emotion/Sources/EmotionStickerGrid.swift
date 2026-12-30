import Foundation
import UIKit
import AVFoundation
import AccountContext

/// The first picture of a sticker, for lists. Main thread only.
enum EmotionStickerPictures {
    private static let pictures = NSCache<NSString, UIImage>()

    static func ready(hash: String) -> UIImage? {
        return self.pictures.object(forKey: hash as NSString)
    }

    /// Downloads the sticker if needed. Doesn't call `completion` if there's no picture to be had.
    static func load(hash: String, completion: @escaping (UIImage) -> Void) {
        if let picture = self.ready(hash: hash) {
            completion(picture)
            return
        }
        EmotionStickerCache.shared.download(hash: hash, finished: { file in
            guard let file else {
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 360.0, height: 360.0)
                guard let image = try? generator.copyCGImage(at: .zero, actualTime: nil) else {
                    return
                }
                DispatchQueue.main.async {
                    let picture = UIImage(cgImage: image)
                    EmotionStickerPictures.pictures.setObject(picture, forKey: hash as NSString)
                    completion(picture)
                }
            }
        })
    }
}

/// Shows one sticker's picture; also used for the previews in lists of packs.
final class EmotionStickerPictureView: UIImageView {
    private var stickerHash: String?

    init(cornerRadius: CGFloat) {
        super.init(frame: CGRect())

        self.backgroundColor = .tertiarySystemFill
        self.contentMode = .scaleAspectFill
        self.clipsToBounds = true
        self.layer.cornerRadius = cornerRadius
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    func show(hash: String?) {
        guard self.stickerHash != hash || self.image == nil else {
            return
        }
        self.stickerHash = hash
        self.image = hash.flatMap { EmotionStickerPictures.ready(hash: $0) }
        if let hash, self.image == nil {
            EmotionStickerPictures.load(hash: hash, completion: { [weak self] picture in
                if let self, self.stickerHash == hash {
                    self.image = picture
                }
            })
        }
    }
}

/// Packs of stickers, one after another. Holding a sticker plays it with sound.
final class EmotionStickerGrid: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private static let spacing: CGFloat = 8.0
    private static let margin: CGFloat = 16.0
    private static let maxCellSide: CGFloat = 100.0

    private let context: AccountContext

    var packs: [EmotionPack] = [] {
        didSet {
            if self.packs != oldValue {
                self.reloadData()
            }
        }
    }
    var showsTitles = true
    /// A tap on the sticker with this hash, shown by this view.
    var tapped: ((String, UIView) -> Void)?
    /// What the menu offers under a held sticker.
    var menuActions: ((EmotionPack) -> [UIAction])?

    init(context: AccountContext) {
        self.context = context

        super.init(frame: CGRect(), collectionViewLayout: UICollectionViewFlowLayout())

        self.backgroundColor = .clear
        self.alwaysBounceVertical = true
        self.dataSource = self
        self.delegate = self
        self.register(EmotionStickerCell.self, forCellWithReuseIdentifier: "sticker")
        self.register(EmotionPackTitleView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "title")
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override var frame: CGRect {
        didSet {
            if self.frame.width != oldValue.width {
                self.collectionViewLayout.invalidateLayout()
            }
        }
    }

    func scroll(toPack index: Int) {
        guard index < self.packs.count else {
            return
        }
        self.layoutIfNeeded()
        guard let title = self.collectionViewLayout.layoutAttributesForSupplementaryView(ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: index)) else {
            return
        }
        let lowest = -self.adjustedContentInset.top
        let highest = max(lowest, self.contentSize.height + self.adjustedContentInset.bottom - self.bounds.height)
        self.setContentOffset(CGPoint(x: 0.0, y: min(highest, title.frame.minY + lowest)), animated: true)
    }

    // MARK: Contents

    private func stickerHash(at indexPath: IndexPath) -> String {
        return self.packs[indexPath.section].stickers[indexPath.item].hash
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return self.packs.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return self.packs[section].stickers.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "sticker", for: indexPath)
        (cell as? EmotionStickerCell)?.pictureView.show(hash: self.stickerHash(at: indexPath))
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "title", for: indexPath)
        (view as? EmotionPackTitleView)?.label.text = self.packs[indexPath.section].title
        return view
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        if let cell = collectionView.cellForItem(at: indexPath) {
            self.tapped?(self.stickerHash(at: indexPath), cell)
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let hash = self.stickerHash(at: indexPath)
        let actions = self.menuActions?(self.packs[indexPath.section]) ?? []
        let context = self.context
        return UIContextMenuConfiguration(identifier: nil, previewProvider: {
            return EmotionStickerPreview(hash: hash, context: context)
        }, actionProvider: { _ in
            return UIMenu(title: "", children: actions)
        })
    }

    // MARK: Layout

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let available = collectionView.bounds.width - EmotionStickerGrid.margin * 2.0 + EmotionStickerGrid.spacing
        let columns = max(4.0, (available / (EmotionStickerGrid.maxCellSide + EmotionStickerGrid.spacing)).rounded(.up))
        let side = max(1.0, (available / columns - EmotionStickerGrid.spacing).rounded(.down))
        return CGSize(width: side, height: side)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, insetForSectionAt section: Int) -> UIEdgeInsets {
        return UIEdgeInsets(top: 0.0, left: EmotionStickerGrid.margin, bottom: 12.0, right: EmotionStickerGrid.margin)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, minimumLineSpacingForSectionAt section: Int) -> CGFloat {
        return EmotionStickerGrid.spacing
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        return EmotionStickerGrid.spacing
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForHeaderInSection section: Int) -> CGSize {
        return self.showsTitles ? CGSize(width: collectionView.bounds.width, height: 32.0) : CGSize()
    }
}

private final class EmotionStickerCell: UICollectionViewCell {
    let pictureView = EmotionStickerPictureView(cornerRadius: 12.0)

    override init(frame: CGRect) {
        super.init(frame: frame)

        self.pictureView.frame = self.contentView.bounds
        self.pictureView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.contentView.addSubview(self.pictureView)
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override func prepareForReuse() {
        super.prepareForReuse()

        self.alpha = 1.0
    }
}

private final class EmotionPackTitleView: UICollectionReusableView {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)

        self.label.font = .systemFont(ofSize: 14.0, weight: .semibold)
        self.label.textColor = .secondaryLabel
        self.label.frame = self.bounds.insetBy(dx: 16.0, dy: 0.0)
        self.label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.addSubview(self.label)
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }
}
