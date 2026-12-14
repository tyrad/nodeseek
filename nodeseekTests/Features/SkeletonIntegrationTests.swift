import SkeletonKit
import UIKit
import XCTest
@testable import nodeseek

@MainActor
final class SkeletonIntegrationTests: XCTestCase {
    private func fittingHeight(_ view: UIView, width: CGFloat) -> CGFloat {
        view.systemLayoutSizeFitting(
            CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
    }

    private func skeleton(in view: UIView) -> SkeletonView? {
        if let skeleton = view as? SkeletonView { return skeleton }
        for child in view.subviews {
            if let result = skeleton(in: child) { return result }
        }
        return nil
    }

    func testListCellHeightsRemainStableAtDifferentWidths() throws {
        let cells: [(UITableViewCell, CGFloat)] = [
            (PostSummarySkeletonCell(style: .default, reuseIdentifier: nil), 64),
            (SeekMailSkeletonCell(style: .default, reuseIdentifier: nil), 79),
            (UserContentSkeletonCell(style: .default, reuseIdentifier: nil), 70)
        ]
        for (cell, height) in cells {
            for width: CGFloat in [320, 600] {
                XCTAssertEqual(fittingHeight(cell.contentView, width: width), height, accuracy: 0.5)
                cell.frame = CGRect(x: 0, y: 0, width: width, height: height)
                cell.layoutIfNeeded()
                let placeholder = try XCTUnwrap(skeleton(in: cell))
                let inset: CGFloat = cell is UserContentSkeletonCell ? 16 : 0
                XCTAssertEqual(placeholder.bounds.width, width - 2 * inset)
                XCTAssertFalse(placeholder.isUserInteractionEnabled)
            }
        }
    }

    func testFiveRowFootersFitAllRowsIncludingFinalLine() throws {
        let cases: [(UserListSkeletonView.Style, CGFloat)] = [(.member, 544), (.credit, 319), (.stardust, 479)]
        for (style, height) in cases {
            let footer = UserListSkeletonView(style: style)
            XCTAssertEqual(footer.intrinsicContentSize.height, height, accuracy: 0.5)
            footer.frame = CGRect(x: 0, y: 0, width: 320, height: height)
            footer.layoutIfNeeded()
            let placeholder = try XCTUnwrap(skeleton(in: footer))
            let rows = placeholder.layer.sublayers?.compactMap { $0 as? CAShapeLayer } ?? []
            XCTAssertEqual(rows.count, 5)
            let last = try XCTUnwrap(rows.last)
            let path = try XCTUnwrap(last.path)
            XCTAssertEqual(last.frame.minY + path.boundingBoxOfPath.maxY, placeholder.bounds.height, accuracy: 0.5)
        }
    }

    func testReusingDetailCellReplacesShapeAndPreservesFloorHeight() throws {
        let cell = DetailSkeletonListCell(frame: .zero)
        let cases: [(DetailSkeletonListCell.Kind, CGFloat, CGFloat)] = [
            (.header, 354, 20), (.comment, 136, 22), (.header, 354, 20)
        ]
        for (kind, height, inset) in cases {
            cell.prepareForReuse()
            cell.configure(kind)
            XCTAssertEqual(DetailSkeletonListCell.height(for: kind), height)
            cell.frame = CGRect(x: 0, y: 0, width: 375, height: height)
            cell.layoutIfNeeded()
            let placeholder = try XCTUnwrap(skeleton(in: cell))
            let shape = try XCTUnwrap(placeholder.layer.sublayers?.first as? CAShapeLayer)
            let box = try XCTUnwrap(shape.path?.boundingBoxOfPath)
            XCTAssertEqual(box.minY, inset)
            XCTAssertEqual(box.maxY, height - inset, accuracy: 0.01)
        }
    }

    func testBalancePlaceholderCoversOnlyMissingBalanceDuringLoading() throws {
        var balance: Int?
        let header = BalanceHistoryHeaderView(symbol: "", title: "", identifier: "test") {
            .init(balance: balance, accessibilityLabel: "balance", owner: nil)
        }
        header.update(loading: true)
        header.frame = CGRect(x: 0, y: 0, width: 320, height: fittingHeight(header, width: 320))
        header.layoutIfNeeded()
        let placeholder = try XCTUnwrap(skeleton(in: header))
        XCTAssertFalse(placeholder.isHidden)
        XCTAssertFalse(placeholder.bounds.isEmpty)
        XCTAssertEqual(placeholder.frame, placeholder.superview?.bounds)
        header.update(loading: false)
        XCTAssertTrue(placeholder.isHidden)
        balance = 42
        header.update(loading: true)
        XCTAssertTrue(placeholder.isHidden)
    }

    func testProfileAndMessagePlaceholdersRespectLoadingVisibilityAndAccessibility() throws {
        let profile = UserProfileSkeletonView()
        XCTAssertEqual(profile.intrinsicContentSize.height, 296)
        let placeholder = try XCTUnwrap(skeleton(in: profile))
        profile.isHidden = true
        XCTAssertTrue(placeholder.isHidden)
        profile.isHidden = false
        XCTAssertFalse(placeholder.isHidden)
        let message = DirectMessageSkeletonView.make()
        XCTAssertTrue(message.isAccessibilityElement)
        XCTAssertFalse(message.accessibilityLabel?.isEmpty ?? true)
        message.semanticContentAttribute = .forceLeftToRight
        message.frame = CGRect(x: 0, y: 0, width: 320, height: 50)
        message.layoutIfNeeded()
        let shape = try XCTUnwrap(message.layer.sublayers?.first as? CAShapeLayer)
        let box = try XCTUnwrap(shape.path?.boundingBoxOfPath)
        XCTAssertEqual(box.maxX, message.bounds.width - 12, accuracy: 0.5)
        message.semanticContentAttribute = .forceRightToLeft
        message.layoutIfNeeded()
        let mirrored = try XCTUnwrap(shape.path?.boundingBoxOfPath)
        XCTAssertEqual(mirrored.minX, 12, accuracy: 0.5)
        XCTAssertEqual(mirrored.width, box.width, accuracy: 0.5)
    }
}
