import Foundation

/// 安装包能否使用官方推送证书。
nonisolated enum PushSignatureVerdict: Equatable, Sendable {
    /// 没发现问题。App Store 和 TestFlight 包没有描述文件，无法进一步确认来源。
    case noIssue
    case mismatched
    case missingPushEntitlement
}

nonisolated struct PushSignature: Equatable, Sendable {
    let verdict: PushSignatureVerdict
    /// 描述文件写明的推送环境；没有描述文件时按正式环境处理。
    let environment: APNsEnvironment

    init(bundleID: String?, provisioningProfile: Data?) {
        let profile = provisioningProfile.flatMap(Self.parse)
        let entitlements = profile?["Entitlements"] as? [String: Any]
        let apsEnvironment = entitlements?["aps-environment"] as? String
        environment = apsEnvironment == "development" ? .sandbox : .production

        if bundleID != APNsCredentials.topic {
            verdict = .mismatched
        } else if let teams = profile?["TeamIdentifier"] as? [String], !teams.contains(APNsCredentials.teamID) {
            verdict = .mismatched
        } else if entitlements != nil, apsEnvironment == nil {
            verdict = .missingPushEntitlement
        } else {
            verdict = .noIssue
        }
    }

    /// 描述文件是带签名的二进制，中间嵌着一段 plist 明文。
    private static func parse(_ data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plist = data.subdata(in: start.lowerBound..<end.upperBound)
        return (try? PropertyListSerialization.propertyList(from: plist, format: nil)) as? [String: Any]
    }
}

/// 测试推送携带的唯一编号，用来确认收到的就是刚发的那一条。
nonisolated enum PushTestMessage {
    static let key = "ns_push_test"

    static func payload(id: String, title: String, body: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "aps": ["alert": ["title": title, "body": body], "sound": "default"],
            key: id
        ])
    }

    static func id(in userInfo: [AnyHashable: Any]) -> String? {
        userInfo[key] as? String
    }
}

nonisolated enum PushTestRejection: Equatable, Sendable {
    case badToken
    case signatureMismatch
    case clockWrong
    case credentialInvalid
    /// 苹果限流或服务异常，不能说明手机有问题。
    case serviceBusy
    case other(String)

    init(reason: String, status: Int) {
        switch reason {
        case "BadDeviceToken", "Unregistered", "ExpiredToken":
            self = .badToken
        case "DeviceTokenNotForTopic", "TopicDisallowed", "BadTopic":
            self = .signatureMismatch
        case "ExpiredProviderToken":
            // 鉴权用手机时间签发，手机时间偏快或偏慢超过一小时都会得到这个结果。
            self = .clockWrong
        case "InvalidProviderToken":
            self = .credentialInvalid
        case _ where status == 429 || status >= 500:
            self = .serviceBusy
        default:
            self = .other(reason)
        }
    }
}
