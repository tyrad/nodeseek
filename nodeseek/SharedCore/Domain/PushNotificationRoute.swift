import Foundation

/// APNs `type` + `url` 决定点进去去哪。未知类型只出横幅。
enum PushNotificationRoute: Equatable, Sendable {
    case reply(postID: String, page: Int, floor: String?, url: URL)
    case atMe(postID: String, page: Int, floor: String?, url: URL)
    case checkin
    case inbox
    case directMessage(peerID: Int, name: String?)
    case messageList
    case atMeList
    case replyList
    case webPage(url: URL, title: String)
    /// 小组件点按：进探针列表，或直接进某台服务器的详情。
    case probe(ProbeWidgetLink)
    case bannerOnly

    nonisolated init?(userInfo: [AnyHashable: Any]) {
        let type = stringValue(userInfo["type"])?.lowercased() ?? ""
        let postID = stringValue(userInfo["post_id"])
        let floor = stringValue(userInfo["floor"])
        let url = stringValue(userInfo["url"]).flatMap(URL.init(string:))
        let post = url.flatMap(Self.parsePostURL)
        let resolvedID = postID ?? post?.id
        let page = post?.page ?? Self.page(forFloor: floor)
        let resolvedURL = url ?? resolvedID.map { NodeSeekSite.postURL(id: $0, page: page) }

        // 通知列表链接优先进入原生 tab；带帖子信息的推送仍直达详情。
        let supportsNotificationList = ["reply", "at", "atme", "mention", "message", "dm", "inbox", "notification", "system"].contains(type)
        if supportsNotificationList, resolvedID == nil, let url,
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           NodeSeekSite.isNodeSeekHost(url), url.path == "/notification" {
            switch url.fragment {
            case "/message", "/message?mode=list":
                self = .messageList
                return
            case "/atMe":
                self = .atMeList
                return
            case "/reply":
                self = .replyList
                return
            default:
                break
            }
        }

        switch type {
        case "checkin":
            self = .checkin
        case "reply":
            guard let resolvedID, let resolvedURL else { return nil }
            self = .reply(postID: resolvedID, page: page, floor: floor, url: resolvedURL)
        case "at", "atme", "mention":
            if let resolvedID, let resolvedURL, post != nil || postID != nil {
                self = .atMe(postID: resolvedID, page: page, floor: floor, url: resolvedURL)
            } else if let url, NodeSeekSite.isNodeSeekHost(url) {
                self = .webPage(url: url, title: "提到我")
            } else {
                self = .bannerOnly
            }
        case "message", "dm", "inbox", "notification", "system", "other", "unknown":
            if let target = Self.talkTarget(url) {
                switch target {
                case let .peer(id):
                    self = .directMessage(peerID: id, name: stringValue(userInfo["author"]))
                case .unknownPeer:
                    self = .messageList
                }
            } else if type == "other" || type == "unknown" {
                self = .bannerOnly
            } else if let url, NodeSeekSite.isNodeSeekHost(url) {
                self = .webPage(url: url, title: Self.webTitle(for: url))
            } else if type == "message" || type == "dm" {
                self = .messageList
            } else {
                self = .inbox
            }
        default:
            self = .bannerOnly
        }
    }

    nonisolated enum DirectMessageTarget: Equatable, Sendable {
        /// 对话链接里的 `to` 是对方 UID，也就是发来私信的人。
        case peer(Int)
        /// 私信类推送但没有对话链接，认不出发送人。
        case unknownPeer
    }

    /// 识别私信推送。新版 ns-apns 标 `message`/`dm`，旧版标 `other` 但带对话链接；不是私信时返回 nil。
    nonisolated static func directMessageTarget(from userInfo: [AnyHashable: Any]) -> DirectMessageTarget? {
        let type = stringValue(userInfo["type"])?.lowercased() ?? ""
        let url = stringValue(userInfo["url"]).flatMap(URL.init(string:))
        if let target = talkTarget(url) { return target }
        return ["message", "dm"].contains(type) ? .unknownPeer : nil
    }

    private nonisolated static func talkTarget(_ url: URL?) -> DirectMessageTarget? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              NodeSeekSite.isNodeSeekHost(url), url.path == "/notification",
              let fragment = url.fragment, let components = URLComponents(string: fragment),
              components.path == "/message", let query = components.queryItems,
              query.contains(URLQueryItem(name: "mode", value: "talk")) else { return nil }
        guard let to = query.first(where: { $0.name == "to" })?.value,
              let id = Int(to), id > 0 else { return .unknownPeer }
        return .peer(id)
    }

    /// 预留解析推送载荷中的接收账号 UID，供后续 ns-apns 支持多账号推送时路由使用。
    nonisolated static func targetAccountUID(from userInfo: [AnyHashable: Any]) -> Int? {
        for key in ["account_uid", "uid", "member_id"] {
            if let raw = stringValue(userInfo[key]), let value = Int(raw), value > 0 {
                return value
            }
        }
        return nil
    }

    nonisolated static func parsePostURL(_ url: URL) -> (id: String, page: Int)? {
        let path = url.path
        guard let regex = try? NSRegularExpression(pattern: #"post-(\d+)(?:-(\d+))?"#) else {
            return nil
        }
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        guard let match = regex.firstMatch(in: path, range: range) else {
            return nil
        }
        guard let idRange = Range(match.range(at: 1), in: path) else { return nil }
        let page: Int
        if match.range(at: 2).location != NSNotFound, let pageRange = Range(match.range(at: 2), in: path) {
            page = max(1, Int(path[pageRange]) ?? 1)
        } else {
            page = 1
        }
        return (String(path[idRange]), page)
    }

    private nonisolated static func webTitle(for url: URL) -> String {
        let fragment = url.fragment ?? ""
        if fragment.contains("atMe") { return "提到我" }
        return "系统提醒"
    }

    private nonisolated static func page(forFloor floor: String?) -> Int {
        guard let floor, let value = Int(floor) else { return 1 }
        return max(1, (value + 9) / 10)
    }
}

private nonisolated func stringValue(_ raw: Any?) -> String? {
    switch raw {
    case let value as String:
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    case let value as Int:
        return String(value)
    case let value as Int64:
        return String(value)
    default:
        return nil
    }
}
