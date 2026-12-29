import UIKit

/// 只覆盖现有空位，不参与楼层高度、作者名和状态标签的排版。
final class AccountAgeView: UIView {
    private let label = UILabel()
    private var profile: URL?
    private var gap: CGFloat = 0
    private var placement: [NSLayoutConstraint] = []
    private let store: RegistrationIndexStore

    init(store: RegistrationIndexStore? = nil) {
        self.store = store ?? .shared
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.textColor = .secondaryLabel
        label.accessibilityIdentifier = "detail-account-age"
        label.isHidden = true
        addSubview(label)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: RegistrationIndexStore.didChange, object: self.store)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 只用身份标签之后的空位，放不下就隐藏。
    func configure(profile: URL?, author: String, space: UIView, alignedTo name: UILabel, spacing: CGFloat) {
        self.profile = AuthorDisplayPolicy.isDisplayable(author) ? profile : nil
        label.font = AppTypography.font(basePointSize: 12, weight: .regular)
        gap = max(0, 6 - spacing)
        if placement.first?.secondItem !== space || placement.last?.secondItem !== name {
            NSLayoutConstraint.deactivate(placement)
            placement = [
                leadingAnchor.constraint(equalTo: space.leadingAnchor),
                trailingAnchor.constraint(equalTo: space.trailingAnchor),
                topAnchor.constraint(equalTo: name.topAnchor),
                bottomAnchor.constraint(equalTo: name.bottomAnchor),
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: gap),
                label.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor)
            ]
            NSLayoutConstraint.activate(placement)
        }
        refresh()
    }

    func reset() {
        profile = nil
        label.text = nil
        label.accessibilityLabel = nil
        label.isHidden = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    @objc private func refresh() {
        label.isHidden = true
        guard window != nil, let profile, let index = store.index,
              profile.scheme == nil || (profile.host != nil && ["http", "https"].contains(profile.scheme?.lowercased() ?? "")),
              let uid = UserProfileRouter.nativeUID(for: profile),
              let age = index.age(uid: uid, on: Date()) else {
            label.text = nil
            label.accessibilityLabel = nil
            return
        }
        let text = Self.text(age)
        label.text = text
        label.accessibilityLabel = text
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard label.text != nil else { return }
        let size = label.intrinsicContentSize
        label.isHidden = gap + ceil(size.width) > bounds.width || ceil(size.height) > ceil(bounds.height)
    }

    static func text(_ age: AccountAge) -> String {
        switch age {
        case .thisWeek: return DetailListStrings.text("joined-this-week")
        case .lastWeek: return DetailListStrings.text("joined-last-week")
        case .recent: return DetailListStrings.text("joined-recently")
        case .weeks(let count):
            return String.localizedStringWithFormat(DetailListStrings.text("joined-weeks"), count)
        case .months(let count):
            return String.localizedStringWithFormat(DetailListStrings.text(count == 1 ? "joined-one-month" : "joined-months"), count)
        case .joined(let year, let month):
            let calendar = RegistrationIndex.calendar
            let date = calendar.date(from: DateComponents(year: year, month: month))!
            return String(format: DetailListStrings.text("joined-year-month"), monthFormatter.string(from: date))
        }
    }

    private static let monthFormatter = makeMonthFormatter(language: AppL10n.language)

    static func makeMonthFormatter(language: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.calendar = RegistrationIndex.calendar
        formatter.timeZone = RegistrationIndex.calendar.timeZone
        // 中文用两位年份，跟在昵称后更省空间；英文缩成「May 25」会像日期，保留四位。
        if language.hasPrefix("zh") {
            formatter.dateFormat = "yy年M月"
        } else {
            formatter.setLocalizedDateFormatFromTemplate("yMMM")
        }
        return formatter
    }
}
