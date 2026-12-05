import Foundation
import Combine

struct CheckInIdentity: Equatable, Sendable {
    let uid: Int
    let session: UUID
}

extension CurrentAccountStore {
    func checkInIdentity() -> CheckInIdentity? {
        guard let sessionID, let account = snapshot()?.account, account.isLoggedIn,
              let uid = account.nodeSeekUID else { return nil }
        return CheckInIdentity(uid: uid, session: sessionID)
    }
}

@MainActor
final class CheckInStatisticsModel: ObservableObject {
    // 同一会话的多个入口共享分页和在途请求；切号后重新绑定。
    private static var current: CheckInStatisticsModel?
    static func shared(for identity: CheckInIdentity) -> CheckInStatisticsModel {
        if let current, current.identity == identity { return current }
        let model = CheckInStatisticsModel(identity: identity)
        current = model
        return model
    }

    private struct PendingRequest {
        let start: Date
        let end: Date
        let forceRefresh: Bool
    }

    let identity: CheckInIdentity
    @Published private(set) var ledger: CheckInLedger
    @Published private(set) var ledgerRevision = 0
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    private var pendingRequest: PendingRequest?
    private var requiresRefresh = false
    private var requiresRebuild = false
    private let fetchPage: (Int) async throws -> UserCreditPage
    private let activeIdentity: () async -> CheckInIdentity?
    private let clock: () -> Date
    private let cacheURL: URL

    init(
        identity: CheckInIdentity,
        cacheDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CheckInStatistics", isDirectory: true),
        clock: @escaping () -> Date = Date.init,
        fetchPage: ((Int) async throws -> UserCreditPage)? = nil,
        activeIdentity: (() async -> CheckInIdentity?)? = nil
    ) {
        self.identity = identity
        self.clock = clock
        self.fetchPage = fetchPage ?? NodeSeekUserContentClient().loadCredits(page:)
        self.activeIdentity = activeIdentity ?? { await CurrentAccountStore.shared.checkInIdentity() }
        cacheURL = cacheDirectory
            .appendingPathComponent("checkin-ledger-v1-\(identity.uid).json")
        ledger = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode(CheckInLedger.self, from: $0) } ?? CheckInLedger()
    }

    func load(since start: Date, before end: Date = .distantFuture, onOpen: Bool = false, forceRefresh: Bool = false) async {
        // 正在加载时若用户切到其他周期，暂存最新目标区间并在当前批次结束后接续补拉。
        if loading {
            if !onOpen || forceRefresh {
                pendingRequest = PendingRequest(start: start, end: end, forceRefresh: forceRefresh)
            }
            return
        }
        guard (ledger.cooldown ?? .distantPast) <= clock() else { return }

        loading = true
        defer {
            pendingRequest = nil
            loading = false
        }

        var target = (start: start, end: end, onOpen: onOpen, forceRefresh: forceRefresh)
        while true {
            let now = clock()
            guard (ledger.cooldown ?? .distantPast) <= now else { break }
            let checkedToday = ledger.refreshedAt.map { CheckInLedger.calendar.isDate($0, inSameDayAs: now) } ?? false
            let checkInTime = AutoCheckInStateStore.shared.state(forUID: identity.uid).lastSuccessfulAt
            let newCheckIn = (checkInTime ?? .distantPast) > (ledger.refreshedAt ?? .distantPast)
            let needsHead = target.end > now && (!checkedToday || newCheckIn)
            var refresh = target.forceRefresh || requiresRefresh || ledger.total == nil || needsHead

            if !refresh && (target.onOpen || ledger.covers(target.start, before: target.end)) {
                guard let next = takePendingRequest() else { break }
                target = (next.start, next.end, false, next.forceRefresh)
                continue
            }

            error = nil
            var shouldContinuePending = false
            do {
                for _ in 0..<3 {
                    try Task.checkCancellation()
                    guard await activeIdentity() == identity else { return }
                    guard let number = refresh ? 1 : ledger.missingPage(since: target.start, before: target.end), number <= 100 else { break }
                    let page = try await fetchPage(number)
                    try Task.checkCancellation()
                    guard await activeIdentity() == identity else { return }
                    try ledger.accept(page, number: number, at: clock(), rebuilding: requiresRebuild)
                    ledgerRevision += 1
                    requiresRebuild = false
                    requiresRefresh = false
                    refresh = false
                    save()
                }
                shouldContinuePending = true
            } catch let limit as CreditRateLimit {
                guard await activeIdentity() == identity else { return }
                requiresRefresh = refresh
                ledger.cooldown = limit.until
                ledgerRevision += 1
                save()
            } catch CheckInLedger.PagingError.changed {
                requiresRebuild = true
                requiresRefresh = true
                error = UserContentL10n.text("流水已变动，请刷新")
            } catch {
                if !Task.isCancelled {
                    requiresRefresh = refresh
                    self.error = error.localizedDescription
                }
            }

            if shouldContinuePending, !Task.isCancelled, let next = takePendingRequest() {
                target = (next.start, next.end, false, next.forceRefresh)
                continue
            }
            break
        }
    }

    private func takePendingRequest() -> PendingRequest? {
        defer { pendingRequest = nil }
        return pendingRequest
    }

    private func save() {
        do {
            let directory = cacheURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(ledger).write(to: cacheURL, options: .atomic)
        } catch {
            AppLog.error(.autoCheckIn, "签到历史保存失败：\(error.localizedDescription)")
        }
    }
}
