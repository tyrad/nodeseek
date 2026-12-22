import Foundation

@MainActor
final class VoteViewModel {
    let id: Int
    private let service: NodeSeekVoteServing
    private(set) var vote: NodeSeekVote?
    private(set) var selected: Set<Int> = []
    private(set) var busy = false
    private(set) var message: String?
    private(set) var viewerIsGuest = false
    private(set) var requiresRefresh = false
    var onChange: (() -> Void)?
    private var generation = 0
    private var isVisible = false

    init(id: Int, service: NodeSeekVoteServing) {
        self.id = id
        self.service = service
        NotificationCenter.default.addObserver(self, selector: #selector(sessionChanged), name: .nodeSeekLoginSessionDidClose, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(voteChanged(_:)), name: .nodeSeekVoteDidChange, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible { refreshIfIdle() }
    }

    private func refreshIfIdle() {
        guard isVisible, !busy else { return }
        Task { [weak self] in
            guard let self, self.isVisible else { return }
            await self.refresh()
        }
    }

    @objc private func sessionChanged() {
        resetSession()
        refreshIfIdle()
    }

    @objc private func voteChanged(_ notification: Notification) {
        guard notification.object as AnyObject? === service,
              notification.userInfo?["voteID"] as? Int == id else { return }
        // 读取中由服务处理失效；提交中本来就会回读，无需再排一次刷新。
        refreshIfIdle()
    }

    var canSubmit: Bool { !viewerIsGuest && !busy && !requiresRefresh && vote?.accepts(selected) == true }

    func select(_ itemID: Int) {
        guard !viewerIsGuest, !busy, !requiresRefresh, let vote, vote.canSubmit,
              vote.items.contains(where: { $0.vote_item_id == itemID }) else { return }
        if vote.multiple {
            if selected.contains(itemID) { selected.remove(itemID) } else { selected.insert(itemID) }
        } else { selected = [itemID] }
        onChange?()
    }

    func resetSession() {
        generation += 1
        viewerIsGuest = false
        vote = nil
        selected = []
        busy = false
        message = nil
        requiresRefresh = true
        onChange?()
    }

    func refresh() async {
        guard !busy else { return }
        let current = generation
        busy = true
        message = nil
        onChange?()
        async let read = service.load(id: id)
        let isGuest = await service.viewerIsGuest()
        do {
            let result = try await read
            guard current == generation else { return }
            viewerIsGuest = isGuest
            apply(result)
        } catch {
            guard current == generation else { return }
            viewerIsGuest = isGuest || error is VoteAuthenticationError
            requiresRefresh = true
            if viewerIsGuest {
                vote = nil
                selected = []
            }
            message = error is CancellationError ? AppL10n.text("登录状态已改变，请重新进入页面。") : error.localizedDescription
        }
        busy = false
        onChange?()
    }

    func submit() async {
        guard canSubmit else { return }
        let current = generation
        busy = true
        message = AppL10n.text("正在提交…")
        onChange?()
        var submissionError: Error?
        do { try await service.submit(id: id, ids: selected) }
        catch { submissionError = error }
        guard current == generation else { return }
        if submissionError is VoteAuthenticationError {
            viewerIsGuest = true
            selected = []
            requiresRefresh = true
            busy = false
            message = nil
            onChange?()
            return
        }
        // 写请求超时也可能已生效。重新读取完成前始终禁止再次提交。
        requiresRefresh = true
        do {
            let result = try await service.load(id: id)
            guard current == generation else { return }
            apply(result)
            message = result.hasVoted ? AppL10n.text("已投票") : (submissionError?.localizedDescription ?? AppL10n.text("已提交，请稍后重新进入页面确认结果。"))
            if submissionError == nil && !result.hasVoted { requiresRefresh = true }
        } catch is VoteAuthenticationError {
            guard current == generation else { return }
            viewerIsGuest = true
            selected = []
            message = nil
        } catch {
            guard current == generation else { return }
            message = AppL10n.text("提交结果尚未确认，请重新进入页面后查看。")
        }
        busy = false
        onChange?()
    }

    private func apply(_ result: NodeSeekVote) {
        vote = result
        selected = result.hasVoted ? result.selectedIDs : selected.intersection(Set(result.items.map(\.vote_item_id)))
        requiresRefresh = false
    }
}
