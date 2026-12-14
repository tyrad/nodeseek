import SkeletonKit
import UIKit

final class PostSummarySkeletonCell: UITableViewCell {
    static let reuseIdentifier = "PostSummarySkeletonCell"

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        separatorInset = .zero
        accessibilityElementsHidden = true

        let inset = PostListCellStyle.Layout.verticalContentInset
        let avatar = PostListCellStyle.Avatar.skeletonSize
        let skeleton = SkeletonView()
        skeleton.rows(count: 1, height: avatar + 2 * inset) { row, _ in
            row.rect(x: 16, y: inset, width: avatar, height: avatar, cornerRadius: PostListCellStyle.Avatar.cornerRadius)
            let leading = 16 + avatar + PostListCellStyle.Layout.horizontalSpacing
            let width = row.width - leading - 12
            let top = (row.height - 18 - 8 - 13) / 2
            row.rect(x: leading, y: top, width: width * 0.78, height: 18, cornerRadius: 5)
            let metaY = top + 18 + 8
            row.bar(x: leading, y: metaY, width: width * 0.32, height: 13)
            row.bar(x: leading + width * 0.32 + 8, y: metaY, width: width * 0.22, height: 13)
        }
        skeleton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(skeleton)
        NSLayoutConstraint.activate([
            skeleton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            skeleton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            skeleton.topAnchor.constraint(equalTo: contentView.topAnchor),
            skeleton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
