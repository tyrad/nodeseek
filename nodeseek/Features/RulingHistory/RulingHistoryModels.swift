import Foundation

// 管理记录功能整体放在 Features/RulingHistory，详情页只保留一个入口；删除功能时移除本目录和入口即可。

/// 管理记录查询服务返回的近 90 天记录。
nonisolated struct RulingHistoryResponse: Decodable, Equatable, Sendable {
    let items: [RulingRecord]
    /// 实际可查的最早时间：收录起点与 90 天窗口取较晚者。
    let coverageSince: Date?
    let updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case items
        case coverageSince = "coverage_since"
        case updatedAt = "updated_at"
    }

    static func decode(_ data: Data) throws -> RulingHistoryResponse {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = RulingHistoryDate.parse(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid date \(text)")
            }
            return date
        }
        return try decoder.decode(RulingHistoryResponse.self, from: data)
    }
}

nonisolated struct RulingRecord: Decodable, Equatable, Sendable {
    let id: Int
    let createdAt: Date
    let admin: String
    let actionSummary: String
    let postID: Int?
    let floor: Int?
    let reason: String?
    let coinDiff: Int?
    let stardustDiff: Int?
    /// 大于 0 为禁言天数，0 为解除禁言，nil 表示本条不涉及禁言。
    let suspendDays: Int?

    enum CodingKeys: String, CodingKey {
        case id, admin, floor, reason
        case createdAt = "created_at"
        case actionSummary = "action_summary"
        case postID = "post_id"
        case coinDiff = "coin_diff"
        case stardustDiff = "stardust_diff"
        case suspendDays = "suspend_days"
    }

    enum Chip: Equatable, Sendable {
        case suspend(days: Int)
        case unsuspend
        case coin(Int)
        case stardust(Int)
    }

    var chips: [Chip] {
        var chips: [Chip] = []
        if let suspendDays { chips.append(suspendDays > 0 ? .suspend(days: suspendDays) : .unsuspend) }
        // 变动为 0 时不显示，避免禁言记录旁多出「鸡腿 0」。
        if let coinDiff, coinDiff != 0 { chips.append(.coin(coinDiff)) }
        if let stardustDiff, stardustDiff != 0 { chips.append(.stardust(stardustDiff)) }
        return chips
    }

    /// 处理摘要里理由、鸡腿和禁言已经单独展示，只留下其余动作，例如隐藏内容。
    var extraActions: [String] {
        actionSummary
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                guard !line.isEmpty else { return false }
                if reason != nil, line.hasPrefix("因") { return false }
                if suspendDays != nil, line.range(of: #"^用户被(取消禁言|禁言\d+天)$"#, options: .regularExpression) != nil {
                    return false
                }
                return true
            }
    }

    /// 指向处理所在楼层；楼层页码与网页规则一致。
    var postURL: URL? {
        guard let postID, postID > 0 else { return nil }
        let floor = floor ?? 0
        // 与 CommentComposerContentBuilder.commentPage 相同：0 楼在第 1 页，其余每 10 楼一页。
        let page = floor <= 0 ? 1 : (floor - 1) / 10 + 1
        let url = NodeSeekSite.postURL(id: String(postID), page: page)
        guard floor > 0, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = String(floor)
        return components.url ?? url
    }
}

nonisolated enum RulingHistoryDate {
    static func parse(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
