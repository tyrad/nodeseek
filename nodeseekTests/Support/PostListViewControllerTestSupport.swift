import UIKit
@testable import nodeseek

@MainActor
func makePostListViewController(
    presenter: SpyPostListPresenter,
    layout: AppNavigationLayout = .reading,
    floatingPositionStore: FloatingControlPositionStoring? = nil,
    searchEntrySettings: PostListSearchEntrySettings = makePostListSearchEntrySettings(),
    sortPreferenceStore: PostListSortPreferenceStoring? = nil,
    autoCheckInRunner: @escaping @MainActor (UIViewController?, AutoCheckInTrigger) async -> Void = { _, _ in },
    detailTestURLProvider: @escaping () -> String = {
        UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string ?? ""
    }
) -> PostListViewController {
    PostListViewController(
        presenter: presenter,
        layout: layout,
        floatingPositionStore: floatingPositionStore ?? InMemoryPostListFloatingPositionStore(),
        searchEntrySettings: searchEntrySettings,
        sortPreferenceStore: sortPreferenceStore ?? InMemoryPostListSortPreferenceStore(),
        autoCheckInRunner: autoCheckInRunner,
        detailTestURLProvider: detailTestURLProvider
    )
}

func makePostListSearchEntrySettings() -> PostListSearchEntrySettings {
    let suiteName = "post-list-search-entry-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    return PostListSearchEntrySettings(userDefaults: defaults, storageKey: "shows-top-search-entry")
}

final class InMemoryPostListFloatingPositionStore: FloatingControlPositionStoring {
    private var positions: [String: FloatingControlPosition] = [:]

    func position(forKey key: String) -> FloatingControlPosition? {
        positions[key]
    }

    func save(_ position: FloatingControlPosition, forKey key: String) {
        positions[key] = position
    }
}

final class SpyPostListPresenter: PostListPresenterProtocol {
    private(set) var viewDidLoadCount = 0
    private(set) var viewWillAppearCount = 0
    private(set) var didEnterForegroundCount = 0
    private(set) var didReceiveNotificationReadStateChangeCount = 0
    private(set) var notificationUnreadCountUpdates: [NodeSeekNotificationUnreadCount] = []
    private(set) var didTapLoginCount = 0
    private(set) var didTapRecentVisitedCount = 0
    private(set) var didTapReadLaterCount = 0
    private(set) var didTapHotListCount = 0
    private(set) var didTapSearchCount = 0
    private(set) var didTapNewDiscussionCount = 0
    private(set) var didTapCheckInCount = 0
    private(set) var didTapUserDiscussionsCount = 0
    private(set) var didTapUserCommentsCount = 0
    private(set) var didTapUserCollectionsCount = 0
    private(set) var notificationURLs: [URL] = []
    private(set) var didTapSettingsCount = 0
    private(set) var didTapProbeCount = 0
    private(set) var didTapMailCount = 0
    private(set) var didTapCategoryPreferencesCount = 0
    private(set) var accountProfileURLs: [URL] = []
    private(set) var didTapLogFileCount = 0
    private(set) var didTapDetailTestCount = 0
    private(set) var submittedDetailTestURL: String?
    private(set) var selectedCategories: [PostListCategoryItem] = []
    private(set) var reselectedCategories: [PostListCategoryItem] = []

    func viewDidLoad() {
        viewDidLoadCount += 1
    }

    func viewWillAppear() {
        viewWillAppearCount += 1
    }

    func didEnterForeground() {
        didEnterForegroundCount += 1
    }

    func didReceiveNotificationReadStateChange() {
        didReceiveNotificationReadStateChangeCount += 1
    }

    func didReceiveNotificationUnreadCountUpdate(_ unreadCount: NodeSeekNotificationUnreadCount) {
        notificationUnreadCountUpdates.append(unreadCount)
    }

    func didSelectCategory(_ category: PostListCategoryItem) {
        selectedCategories.append(category)
    }

    func didReselectCategory(_ category: PostListCategoryItem) {
        reselectedCategories.append(category)
    }

    func didTapLogin() {
        didTapLoginCount += 1
    }

    func didTapReadLater() {
        didTapReadLaterCount += 1
    }

    func didTapRecentVisited() {
        didTapRecentVisitedCount += 1
    }

    func didTapHotList() {
        didTapHotListCount += 1
    }

    func didTapSearch() {
        didTapSearchCount += 1
    }

    func didTapSettings() {
        didTapSettingsCount += 1
    }

    func didTapProbe() {
        didTapProbeCount += 1
    }

    func didTapMail() {
        didTapMailCount += 1
    }

    func didTapCategoryPreferences() {
        didTapCategoryPreferencesCount += 1
    }

    func didTapNewDiscussion() {
        didTapNewDiscussionCount += 1
    }

    func didTapCheckIn() {
        didTapCheckInCount += 1
    }

    func didTapUserDiscussions() {
        didTapUserDiscussionsCount += 1
    }

    func didTapUserComments() {
        didTapUserCommentsCount += 1
    }

    func didTapUserCollections() {
        didTapUserCollectionsCount += 1
    }

    func didTapNotification(url: URL) {
        notificationURLs.append(url)
    }

    func didTapAccountProfile(profileURL: URL) {
        accountProfileURLs.append(profileURL)
    }

    func didTapLogFile() {
        didTapLogFileCount += 1
    }

    func didTapDetailTest() {
        didTapDetailTestCount += 1
    }

    func didSubmitDetailTestURL(_ rawURL: String) {
        submittedDetailTestURL = rawURL
    }

    func didSelectPost(_ post: PostSummary) {}
}

extension UIView {
    func postListSubview(accessibilityIdentifier: String) -> UIView? {
        if self.accessibilityIdentifier == accessibilityIdentifier {
            return self
        }

        for subview in subviews {
            if let matched = subview.postListSubview(accessibilityIdentifier: accessibilityIdentifier) {
                return matched
            }
        }

        return nil
    }
}

@MainActor
func waitForPostList(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping @MainActor () -> Bool
) async throws {
    let step: UInt64 = 25_000_000
    var waited: UInt64 = 0
    while waited < timeoutNanoseconds {
        if condition() {
            return
        }
        try await Task.sleep(nanoseconds: step)
        waited += step
    }
}
