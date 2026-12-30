import Foundation
import UIKit
import AccountContext

/// "Browse packs": approved public packs by other people, most saved first, with a title search. A tap opens the
/// pack, where it can be saved.
final class EmotionPackBrowser: UITableViewController, UISearchResultsUpdating {
    private static let searchDelay: Double = 0.4

    private let context: AccountContext
    private var packs: [EmotionPackPage.Pack] = []
    private var query = ""
    private var nextOffset: Int? = 0
    private var isLoading = false
    /// Goes up with every new search, so that an answer to an older one is ignored.
    private var generation = 0
    private var searchTimer: Timer?

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let messageLabel = UILabel()

    init(context: AccountContext) {
        self.context = context

        super.init(style: .plain)

        self.title = "Browse Packs"
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    deinit {
        self.searchTimer?.invalidate()
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        self.tableView.register(EmotionPackCell.self, forCellReuseIdentifier: "pack")
        self.tableView.rowHeight = EmotionPackCell.height
        self.messageLabel.numberOfLines = 0
        self.messageLabel.textAlignment = .center
        self.messageLabel.textColor = .secondaryLabel
        self.messageLabel.isUserInteractionEnabled = true
        self.messageLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.loadMore)))

        let searchController = UISearchController(searchResultsController: nil)
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Search packs"
        self.navigationItem.searchController = searchController
        self.navigationItem.hidesSearchBarWhenScrolling = false
        self.definesPresentationContext = true

        self.reload()
    }

    func updateSearchResults(for searchController: UISearchController) {
        let query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != self.query else {
            return
        }
        self.query = query
        self.searchTimer?.invalidate()
        self.searchTimer = Timer.scheduledTimer(withTimeInterval: EmotionPackBrowser.searchDelay, repeats: false, block: { [weak self] _ in
            self?.reload()
        })
    }

    // MARK: Loading

    private func reload() {
        self.generation += 1
        self.isLoading = false
        self.nextOffset = 0
        self.packs = []
        self.tableView.reloadData()
        self.loadMore()
    }

    @objc private func loadMore() {
        guard !self.isLoading, let offset = self.nextOffset else {
            return
        }
        self.isLoading = true
        self.showFooter(message: nil)
        let generation = self.generation
        EmotionPacks.browse(query: self.query, offset: offset, context: self.context, completion: { [weak self] result in
            guard let self, self.generation == generation else {
                return
            }
            self.isLoading = false
            switch result {
            case let .success(page):
                self.nextOffset = page.nextOffset
                self.packs.append(contentsOf: page.packs)
                self.tableView.reloadData()
                if self.packs.isEmpty {
                    self.showFooter(message: self.query.isEmpty ? "No packs to browse yet." : "No packs match \"\(self.query)\".")
                } else {
                    self.tableView.tableFooterView = nil
                }
            case let .failure(failure):
                self.showFooter(message: failure.text + "\nTap to try again.")
            }
        })
    }

    /// Shows the message under the packs, or that more are loading if there's none.
    private func showFooter(message: String?) {
        let footer: UIView
        if let message {
            self.messageLabel.text = message
            footer = self.messageLabel
        } else {
            self.spinner.startAnimating()
            footer = self.spinner
        }
        footer.frame = CGRect(x: 0.0, y: 0.0, width: self.tableView.bounds.width, height: 88.0)
        self.tableView.tableFooterView = footer
    }

    // MARK: The list

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return self.packs.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "pack", for: indexPath)
        (cell as? EmotionPackCell)?.show(self.packs[indexPath.row])
        return cell
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if indexPath.row == self.packs.count - 1 {
            // Not from inside the table's own update.
            DispatchQueue.main.async { [weak self] in
                self?.loadMore()
            }
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let pack = self.packs[indexPath.row]
        let viewer = EmotionPackViewer(source: .pack(id: pack.id), title: pack.title, context: self.context)
        viewer.savedChanged = { [weak self] isSaved in
            guard let self, let index = self.packs.firstIndex(where: { $0.id == pack.id }) else {
                return
            }
            self.packs[index].isSaved = isSaved
            self.tableView.reloadData()
        }
        self.navigationController?.pushViewController(viewer, animated: true)
    }
}

private final class EmotionPackCell: UITableViewCell {
    static let height: CGFloat = 128.0
    private static let previewCount = 4

    private let titleLabel = UILabel()
    private let infoLabel = UILabel()
    private let previews = (0 ..< EmotionPackCell.previewCount).map { _ in EmotionStickerPictureView(cornerRadius: 10.0) }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        self.titleLabel.font = .systemFont(ofSize: 17.0, weight: .semibold)
        self.infoLabel.font = .systemFont(ofSize: 13.0)
        self.infoLabel.textColor = .secondaryLabel
        self.accessoryType = .disclosureIndicator
        let views: [UIView] = [self.titleLabel, self.infoLabel] + self.previews
        for view in views {
            self.contentView.addSubview(view)
        }
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        let width = self.contentView.bounds.width - 32.0
        self.titleLabel.frame = CGRect(x: 16.0, y: 10.0, width: width, height: 22.0)
        self.infoLabel.frame = CGRect(x: 16.0, y: 33.0, width: width, height: 18.0)
        for (index, preview) in self.previews.enumerated() {
            preview.frame = CGRect(x: 16.0 + CGFloat(index) * 66.0, y: 58.0, width: 58.0, height: 58.0)
        }
    }

    func show(_ pack: EmotionPackPage.Pack) {
        self.titleLabel.text = pack.title
        var info = pack.stickerCount == 1 ? "1 sticker" : "\(pack.stickerCount) stickers"
        if let creatorName = pack.creatorName, !creatorName.isEmpty {
            info += " · by \(creatorName)"
        }
        if pack.isSaved {
            info += " · Saved"
        }
        self.infoLabel.text = info
        for (index, preview) in self.previews.enumerated() {
            let hash = index < pack.previews.count ? pack.previews[index].hash : nil
            preview.isHidden = hash == nil
            preview.show(hash: hash)
        }
    }
}
