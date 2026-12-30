import CryptoKit
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

struct PushDiagnosisTests {
    private let token = String(repeating: "0a1b2c3d", count: 8)

    private func profile(team: String, apsEnvironment: String?) throws -> Data {
        var entitlements: [String: Any] = ["application-identifier": "\(team).com.mistj.nodeseek"]
        entitlements["aps-environment"] = apsEnvironment
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["TeamIdentifier": [team], "Entitlements": entitlements], format: .xml, options: 0)
        // 真实描述文件前后都有签名数据。
        return Data([0x30, 0x82, 0xFF, 0x00]) + plist + Data([0x00, 0xA0, 0x82])
    }

    @Test func signatureWithoutProfileIsNotReportedAsProblem() {
        let signature = PushSignature(bundleID: "com.mistj.nodeseek", provisioningProfile: nil)
        #expect(signature.verdict == .noIssue)
        #expect(signature.environment == .production)
    }

    @Test func signatureReadsTeamAndEnvironmentFromProfile() throws {
        let development = PushSignature(bundleID: "com.mistj.nodeseek",
                                        provisioningProfile: try profile(team: "Z9K94479DQ", apsEnvironment: "development"))
        #expect(development.verdict == .noIssue)
        #expect(development.environment == .sandbox)

        let resigned = PushSignature(bundleID: "com.mistj.nodeseek",
                                     provisioningProfile: try profile(team: "ABCDE12345", apsEnvironment: "production"))
        #expect(resigned.verdict == .mismatched)

        let free = PushSignature(bundleID: "com.mistj.nodeseek",
                                 provisioningProfile: try profile(team: "Z9K94479DQ", apsEnvironment: nil))
        #expect(free.verdict == .missingPushEntitlement)

        #expect(PushSignature(bundleID: "com.someone.nodeseek", provisioningProfile: nil).verdict == .mismatched)
    }

    @Test func rejectionReasonsMapToAdvice() {
        #expect(PushTestRejection(reason: "BadDeviceToken", status: 400) == .badToken)
        #expect(PushTestRejection(reason: "DeviceTokenNotForTopic", status: 400) == .signatureMismatch)
        #expect(PushTestRejection(reason: "ExpiredProviderToken", status: 403) == .clockWrong)
        #expect(PushTestRejection(reason: "InvalidProviderToken", status: 403) == .credentialInvalid)
        #expect(PushTestRejection(reason: "TooManyRequests", status: 429) == .serviceBusy)
        #expect(PushTestRejection(reason: "InternalServerError", status: 500) == .serviceBusy)
        #expect(PushTestRejection(reason: "PayloadEmpty", status: 400) == .other("PayloadEmpty"))
    }

    @Test func payloadCarriesTestID() throws {
        let data = try PushTestMessage.payload(id: "abc", title: "标题", body: "正文")
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(PushTestMessage.id(in: object) == "abc")
        #expect(PushTestMessage.id(in: ["type": "reply"]) == nil)
        let alert = (object["aps"] as? [String: Any])?["alert"] as? [String: String]
        #expect(alert == ["title": "标题", "body": "正文"])
    }

    @Test func providerTokenIsSignedWithBundledKey() throws {
        let parts = try APNsDirectClient.makeProviderToken(issuedAt: Date(timeIntervalSince1970: 1_700_000_000))
            .split(separator: ".").map(String.init)
        #expect(parts.count == 3)
        func decode(_ text: String) -> Data? {
            let base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
        }
        let claims = try #require(decode(parts[1]).flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(claims["iat"] as? Int == 1_700_000_000)
        #expect(claims["iss"] as? String == "Z9K94479DQ")
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: #require(decode(parts[2])))
        let key = try P256.Signing.PrivateKey(pemRepresentation: APNsCredentials.privateKey)
        #expect(key.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test func clientFallsBackToOtherEnvironmentOnlyForBadToken() async throws {
        let log = RequestLog()
        let client = APNsDirectClient(transport: { request in
            await log.append(request)
            return request.url?.host == "api.push.apple.com"
                ? Self.response(request, status: 400, body: #"{"reason":"BadDeviceToken"}"#)
                : Self.response(request, status: 200, body: "")
        })
        #expect(try await client.send(payload: Data(), to: token, preferring: .production) == .accepted)
        let requests = await log.requests
        #expect(requests.map { $0.url?.host } == ["api.push.apple.com", "api.sandbox.push.apple.com"])
        #expect(requests.first?.url?.path == "/3/device/\(token)")
        #expect(requests.first?.value(forHTTPHeaderField: "apns-topic") == "com.mistj.nodeseek")
        #expect(requests.first?.value(forHTTPHeaderField: "apns-push-type") == "alert")
        // 鉴权 Token 要复用，频繁更换会被苹果限流。
        #expect(Set(requests.compactMap { $0.value(forHTTPHeaderField: "authorization") }).count == 1)

        let rejecting = RequestLog()
        let second = APNsDirectClient(transport: { request in
            await rejecting.append(request)
            return Self.response(request, status: 400, body: #"{"reason":"DeviceTokenNotForTopic"}"#)
        })
        #expect(try await second.send(payload: Data(), to: token, preferring: .sandbox)
            == .rejected(reason: "DeviceTokenNotForTopic", status: 400))
        #expect(await rejecting.requests.map { $0.url?.host } == ["api.sandbox.push.apple.com"])
    }

    private static func response(_ request: URLRequest, status: Int, body: String) -> (Data, URLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/2", headerFields: nil)!)
    }

    private actor RequestLog {
        private(set) var requests: [URLRequest] = []
        func append(_ request: URLRequest) { requests.append(request) }
    }
}
