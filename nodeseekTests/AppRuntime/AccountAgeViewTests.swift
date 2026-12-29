import UIKit
import XCTest
@testable import nodeseek

@MainActor
final class AccountAgeViewTests: XCTestCase {
    func testWidthChangesReuseAndOptOut() async throws {
        let suite = "accountAge.layout.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RegistrationIndexStore(defaults: defaults, seed: try RegistrationIndexFixture.url(), file: nil, loader: { _ in
            throw URLError(.notConnectedToInternet)
        })
        store.setEnabled(true)
        await store.refresh?.value
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 40))
        let authorLabel = UILabel(frame: CGRect(x: 0, y: 0, width: 70, height: 24))
        authorLabel.font = AppTypography.commentAuthorFont()
        authorLabel.text = "Alice"
        let space = UIView(frame: CGRect(x: 76, y: 0, width: 300, height: 24))
        window.addSubview(authorLabel)
        window.addSubview(space)
        let age = AccountAgeView(store: store)
        window.addSubview(age)
        let label = try XCTUnwrap(age.subviews.compactMap { $0 as? UILabel }.first)
        func bind(_ link: String?, author: String = "Alice") {
            age.configure(profile: link.flatMap { URL(string: $0) }, author: author, space: space,
                          alignedTo: authorLabel, spacing: 6)
            window.layoutIfNeeded()
            age.layoutIfNeeded()
        }
        bind("https://www.nodeseek.com/space/17007")
        XCTAssertFalse(label.isHidden)
        XCTAssertEqual(label.text, label.accessibilityLabel)
        XCTAssertEqual(label.font.pointSize, AppTypography.font(basePointSize: 12, weight: .regular).pointSize)
        XCTAssertEqual(label.accessibilityLabel, AccountAgeView.text(.joined(year: 2024, month: 6)))
        // 直接测量两段文字在同一坐标系中的首行基线，覆盖不同字号。
        func baseline(of text: UILabel) -> UILayoutGuide {
            let guide = UILayoutGuide()
            window.addLayoutGuide(guide)
            NSLayoutConstraint.activate([
                guide.leadingAnchor.constraint(equalTo: window.leadingAnchor),
                guide.topAnchor.constraint(equalTo: text.firstBaselineAnchor),
                guide.widthAnchor.constraint(equalToConstant: 1),
                guide.heightAnchor.constraint(equalToConstant: 1)
            ])
            return guide
        }
        let authorBaseline = baseline(of: authorLabel)
        let ageBaseline = baseline(of: label)
        window.layoutIfNeeded()
        XCTAssertGreaterThan(authorBaseline.layoutFrame.minY, 0)
        XCTAssertEqual(authorBaseline.layoutFrame.minY, ageBaseline.layoutFrame.minY, accuracy: 0.5)
        space.frame.size.width = 45
        window.layoutIfNeeded()
        XCTAssertTrue(label.isHidden)
        space.frame.size.width = 400
        window.layoutIfNeeded()
        XCTAssertFalse(label.isHidden)
        bind("https://example.org/space/17007")
        XCTAssertTrue(label.isHidden)
        bind("/space/17007", author: "未知用户")
        XCTAssertTrue(label.isHidden)
        bind(nil)
        XCTAssertNil(label.accessibilityLabel)
        bind("/space/17007")
        XCTAssertFalse(label.isHidden)
        XCTAssertEqual(authorLabel.text, "Alice")

        store.setEnabled(false)
        XCTAssertNil(label.text)
        XCTAssertTrue(label.isHidden)
    }

    func testChineseUsesTwoDigitYear() throws {
        let date = try XCTUnwrap(RegistrationIndex.calendar.date(from: DateComponents(year: 2025, month: 5)))
        XCTAssertEqual(AccountAgeView.makeMonthFormatter(language: "zh-Hans").string(from: date), "25年5月")
        XCTAssertEqual(AccountAgeView.makeMonthFormatter(language: "zh-Hant").string(from: date), "25年5月")
        XCTAssertEqual(AccountAgeView.makeMonthFormatter(language: "en").string(from: date), "May 2025")
    }

    func testMainPostMovesTimeToSecondLineOnlyWhenEnabled() throws {
        // 模拟器可能留着别的字号，高度按标准档比较。
        let previousOffset = AppTextSizeSettings.shared.pointOffset
        AppTextSizeSettings.shared.setPointOffset(0)
        defer { AppTextSizeSettings.shared.setPointOffset(previousOffset) }
        let cell = DetailFloorListCell(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        func configure(enabled: Bool, badges: [String] = [], profile: String? = "/space/17007") throws -> UILabel {
            cell.configureHeader(title: "主题", requiredLevel: nil, name: "Alice", badges: badges, time: "08:16 · 日常", floor: nil,
                                 ageProfileURL: profile.flatMap { URL(string: $0) }, showsAccountAge: enabled)
            cell.layoutIfNeeded()
            func find(_ view: UIView) -> UILabel? {
                if view.accessibilityIdentifier == "detail-floor-metadata" { return view as? UILabel }
                return view.subviews.lazy.compactMap(find).first
            }
            return try XCTUnwrap(find(cell.contentView))
        }
        // 关闭时保持原来的单行，读屏仍能读到发布信息。
        var time = try configure(enabled: false)
        XCTAssertEqual(cell.metadata.text, "Alice  · 08:16 · 日常")
        XCTAssertEqual(cell.metadata.accessibilityValue, "08:16 · 日常")
        XCTAssertTrue(time.isHidden)
        let height = cell.measuredHeight(width: 390)

        time = try configure(enabled: true)
        XCTAssertEqual(cell.metadata.text, "Alice")
        XCTAssertNil(cell.metadata.accessibilityValue)
        XCTAssertFalse(time.isHidden)
        XCTAssertEqual(time.text, "08:16 · 日常")
        XCTAssertGreaterThanOrEqual(time.convert(time.bounds, to: cell).minY, cell.metadata.convert(cell.metadata.bounds, to: cell).maxY)
        XCTAssertEqual(cell.measuredHeight(width: 390), height, accuracy: 0.5)

        // 发帖预览没有作者主页，不显示加入时间，仍用单行。
        time = try configure(enabled: true, profile: nil)
        XCTAssertTrue(time.isHidden)
        // 有状态标签时原本就是两行，不受开关影响。
        time = try configure(enabled: false, badges: ["Lv3"])
        XCTAssertFalse(time.isHidden)
        XCTAssertEqual(cell.metadata.text, "Alice")

        // 最大字号允许楼层变高，但两行不能重叠或超出楼层。
        AppTextSizeSettings.shared.setPointOffset(AppTextSizeSettings.maximumPointOffset)
        time = try configure(enabled: true)
        let timeFrame = time.convert(time.bounds, to: cell.stack)
        XCTAssertGreaterThanOrEqual(timeFrame.minY, cell.metadata.convert(cell.metadata.bounds, to: cell.stack).maxY)
        XCTAssertLessThanOrEqual(timeFrame.maxY, cell.measuredHeight(width: 390))
    }
}
