import UIKit

@MainActor
final class DetailVoteView: UIView {
    /// 同一楼层可重复引用同一投票。保留投票状态，视图随单元格复用释放。
    @MainActor
    final class State {
        let model: VoteViewModel
        fileprivate let cards = NSHashTable<DetailVoteView>.weakObjects()

        init(id: Int, service: NodeSeekVoteServing?) {
            model = VoteViewModel(id: id, service: service ?? NodeSeekVoteService.shared)
            model.onChange = { [weak self] in
                self?.cards.allObjects.forEach { $0.updateContent() }
            }
        }
    }

    private let state: State
    var model: VoteViewModel { state.model }
    private let stack = UIStackView()
    private let onHeightChanged: (CGFloat) -> Void
    private var lastHeight: CGFloat = 0
    private var confirming = false

    convenience init(id: Int, service: NodeSeekVoteServing? = nil, onHeightChanged: @escaping (CGFloat) -> Void) {
        self.init(state: State(id: id, service: service), onHeightChanged: onHeightChanged)
    }

    init(state: State, onHeightChanged: @escaping (CGFloat) -> Void) {
        self.state = state
        self.onHeightChanged = onHeightChanged
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 10
        clipsToBounds = true
        stack.axis = .vertical
        stack.spacing = 10
        addSubview(stack)
        accessibilityIdentifier = "detail-vote-\(model.id)"
        state.cards.add(self)
        updateContent()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        model.setVisible(state.cards.allObjects.contains { $0.window != nil })
    }

    func measuredHeight(width: CGFloat) -> CGFloat {
        let size = stack.systemLayoutSizeFitting(
            CGSize(width: max(1, width - 24), height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        )
        return ceil(size.height + 24)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 24 else { return }
        let height = measuredHeight(width: bounds.width)
        stack.frame = CGRect(x: 12, y: 12, width: bounds.width - 24, height: height - 24)
        if abs(lastHeight - height) > 0.5 {
            lastHeight = height
            onHeightChanged(height)
        }
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = AppTypography.font(style, compatibleWith: traitCollection)
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    private func button(_ title: String, identifier: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.plain()
        config.title = title
        config.titleLineBreakMode = .byWordWrapping
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8)
        let font = AppTypography.font(.body, compatibleWith: traitCollection)
        config.setTitleFont(font)
        button.configuration = config
        button.contentHorizontalAlignment = .leading
        button.accessibilityIdentifier = identifier
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func updateContent() {
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        stack.addArrangedSubview(label(model.vote?.title ?? AppL10n.format("投票 #%@", model.id), style: .headline))
        if let vote = model.vote {
            let mode = "\(vote.isPublic ? AppL10n.text("公开") : AppL10n.text("匿名")) · \(vote.multiple ? AppL10n.text("多选") : AppL10n.text("单选"))"
            stack.addArrangedSubview(label(mode + (vote.locked ? AppL10n.text(" · 已锁定") : ""), style: .caption1, color: .secondaryLabel))
            for item in vote.items {
                let selected = model.selected.contains(item.vote_item_id)
                let option = button(item.text, identifier: "vote-option-\(item.vote_item_id)") { [weak self] in
                    self?.model.select(item.vote_item_id)
                }
                let symbol = vote.multiple ? (selected ? "checkmark.square.fill" : "square") : (selected ? "largecircle.fill.circle" : "circle")
                option.configuration?.image = UIImage(systemName: symbol)
                option.configuration?.imagePadding = 10
                option.configuration?.baseForegroundColor = .label
                // 已投票的选项仍保持可读，不采用禁用按钮的浅色文字。
                option.isUserInteractionEnabled = !model.viewerIsGuest && !model.busy && !model.requiresRefresh && vote.canSubmit
                option.accessibilityTraits = selected ? [.button, .selected] : [.button]
                if !option.isUserInteractionEnabled { option.accessibilityTraits.insert(.notEnabled) }
                stack.addArrangedSubview(option)
                if vote.hasVoted, let count = item.count {
                    stack.addArrangedSubview(label(AppL10n.format("%@ 票", count), style: .caption1, color: .secondaryLabel))
                }
            }
            if vote.canSubmit && !model.viewerIsGuest {
                stack.addArrangedSubview(label(vote.isPublic ? AppL10n.text("公开投票，选择可被他人查看。提交后不可修改。") : AppL10n.text("提交后不可修改。"), style: .caption1, color: .secondaryLabel))
                let submit = button(AppL10n.text("提交投票"), identifier: "vote-submit") { [weak self] in self?.confirmSubmission() }
                submit.configuration?.background.backgroundColor = .tertiarySystemFill
                submit.contentHorizontalAlignment = .center
                submit.isEnabled = model.canSubmit && !confirming
                stack.addArrangedSubview(submit)
            }
        }
        let showsLoginHint = model.viewerIsGuest && model.vote?.locked != true && model.vote?.hasVoted != true
        let message = showsLoginHint ? VoteAuthenticationError.loginRequired.localizedDescription : model.message
        let isLoading = model.busy && model.vote == nil
        if let message = message ?? (isLoading ? AppL10n.text("正在加载投票…") : (model.vote?.hasVoted == true ? AppL10n.text("已投票") : nil)) {
            let status = label(message, style: .footnote, color: .secondaryLabel)
            status.accessibilityIdentifier = "vote-status"
            stack.addArrangedSubview(status)
        }
        setNeedsLayout()
    }

    private func confirmSubmission() {
        guard !confirming, model.canSubmit, let vote = model.vote,
              let controller = owningViewController(), controller.presentedViewController == nil else { return }
        confirming = true
        let choices = vote.items.filter { model.selected.contains($0.vote_item_id) }.map(\.text).joined(separator: AppL10n.text("、"))
        let alert = UIAlertController(title: AppL10n.text("确认提交投票？"), message: AppL10n.format("已选择：%1$@\n%2$@提交后不可修改。", choices, vote.isPublic ? AppL10n.text("公开投票，选择可被他人查看。") : ""), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: AppL10n.text("取消"), style: .cancel) { [weak self] _ in
            self?.confirming = false
            self?.updateContent()
        })
        alert.addAction(UIAlertAction(title: AppL10n.text("提交"), style: .default) { [weak self] _ in
            guard let self else { return }
            self.confirming = false
            Task { await self.model.submit() }
        })
        controller.present(alert, animated: true)
        updateContent()
    }

    private func owningViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }

}
