import UIKit

final class MeProfileAvatarView: UIImageView {
    private struct AvatarReference: Equatable {
        let accountID: String
        let url: URL?

        init(account: AccountResponse) {
            accountID = account.nodeSeekUID.map(String.init) ?? account.profileURL?.absoluteString ?? account.displayName
            url = account.avatarURL
        }
    }

    private static let guestImage = UIImage(
        systemName: "person",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .regular)
    )

    private let loadAvatar: @MainActor (URL?, Bool) async -> UIImage?
    nonisolated private let notificationCenter: NotificationCenter
    private var reference: AvatarReference?
    private var loadTask: Task<Void, Never>?
    private var hasLoadedAvatar = false
    nonisolated(unsafe) private var updateObserver: NSObjectProtocol?

    init(
        notificationCenter: NotificationCenter? = nil,
        loadAvatar: @escaping @MainActor (URL?, Bool) async -> UIImage? = {
            await AvatarImageLoader.shared.avatarImage(from: $0, refreshFromOrigin: $1)
        }
    ) {
        let resolvedCenter = notificationCenter ?? AvatarImageLoader.shared.notificationCenter
        self.notificationCenter = resolvedCenter
        self.loadAvatar = loadAvatar
        super.init(frame: .zero)
        contentMode = .scaleAspectFill
        clipsToBounds = true
        accessibilityIdentifier = "me-profile-avatar"
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        backgroundColor = .tertiarySystemFill
        tintColor = .tertiaryLabel
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        updateObserver = resolvedCenter.addObserver(
            forName: AvatarImageLoader.didUpdateAvatarNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let event = notification.userInfo?[AvatarImageLoader.updateEventUserInfoKey] as? AvatarImageLoader.UpdateEvent else {
                return
            }
            MainActor.assumeIsolated {
                self?.applyAvatarUpdateIfMatching(event)
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
        if let updateObserver {
            notificationCenter.removeObserver(updateObserver)
        }
    }

    func render(for account: AccountResponse?) {
        guard let account else {
            cancelLoad()
            reference = nil
            hasLoadedAvatar = false
            image = Self.guestImage
            return
        }

        let nextReference = AvatarReference(account: account)
        guard nextReference != reference else { return }
        cancelLoad()
        if nextReference.accountID != reference?.accountID {
            image = AvatarPlaceholderImage.image
        }
        AvatarDimOverlayView.install(on: self)
        reference = nextReference
        hasLoadedAvatar = false
        retryIfNeeded()
    }

    func retryIfNeeded() {
        guard let reference, reference.url != nil, !hasLoadedAvatar, loadTask == nil else { return }
        requestImage(for: reference, refreshFromOrigin: false)
    }

    func refresh() async {
        guard let reference else { return }
        await requestImage(for: reference, refreshFromOrigin: true).value
    }

    func showUploadedAvatar(_ image: UIImage, for account: AccountResponse) {
        guard reference == AvatarReference(account: account) else { return }
        cancelLoad()
        hasLoadedAvatar = true
        self.image = image
    }

    private func applyAvatarUpdateIfMatching(_ event: AvatarImageLoader.UpdateEvent) {
        guard let currentURL = ImageURLResolver.resolve(reference?.url), currentURL == event.url else { return }
        hasLoadedAvatar = true
        image = event.image
    }

    private func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    @discardableResult
    private func requestImage(for reference: AvatarReference, refreshFromOrigin: Bool) -> Task<Void, Never> {
        loadTask?.cancel()
        let task = Task { [weak self, loadAvatar] in
            defer {
                if !Task.isCancelled { self?.loadTask = nil }
            }
            guard let newImage = await loadAvatar(reference.url, refreshFromOrigin),
                  !Task.isCancelled, let self else { return }
            hasLoadedAvatar = true
            image = newImage
        }
        loadTask = task
        return task
    }
}
