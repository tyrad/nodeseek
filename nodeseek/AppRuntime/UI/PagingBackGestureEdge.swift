import UIKit

/// 保留导航返回的起滑区域，让屏幕边缘的触点避开分页滚动视图。
final class PagingBackGestureEdge: UIView {
    func install(over page: UIView) {
        guard superview == nil, let container = page.superview else { return }
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: container.leadingAnchor),
            topAnchor.constraint(equalTo: page.topAnchor),
            bottomAnchor.constraint(equalTo: page.bottomAnchor),
            widthAnchor.constraint(equalToConstant: 16)
        ])
    }
}
