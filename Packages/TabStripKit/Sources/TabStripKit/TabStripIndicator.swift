import UIKit

extension TabStrip {
    public enum IndicatorStyle { case fixed, sliding }
}

final class TabStripIndicator: UIView {
    private var edges: [NSLayoutConstraint] = []

    func install(in container: UIView) {
        isUserInteractionEnabled = false
        backgroundColor = .label
        layer.cornerRadius = 1
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self)
        NSLayoutConstraint.activate([
            bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -1),
            heightAnchor.constraint(equalToConstant: 3)
        ])
    }

    func align(to button: UIButton?) {
        NSLayoutConstraint.deactivate(edges)
        edges.removeAll()
        isHidden = button == nil
        guard let button else { return }
        edges = [
            leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 1),
            trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -1)
        ]
        NSLayoutConstraint.activate(edges)
    }

    func move(to button: UIButton, in strip: TabStrip, animated: Bool) {
        align(to: button)
        // 尚未挂到窗口时，从标签栏根视图触发布局，才能同时更新滚动内容和下划线。
        strip.setNeedsLayout()
        guard animated else {
            strip.layoutIfNeeded()
            return
        }
        UIView.animate(
            withDuration: 0.18,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
        ) {
            strip.layoutIfNeeded()
        }
    }
}
