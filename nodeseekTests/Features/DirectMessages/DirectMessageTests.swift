import Foundation
import Testing
import UIKit
@testable import nodeseek

@MainActor
@Suite(.serialized)
struct DirectMessageTests {
    @Test func attachmentBorderFollowsLightAndDarkAppearance() async throws {
        let strip = DirectMessageAttachmentStrip()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 200))
        window.overrideUserInterfaceStyle = .light
        window.addSubview(strip)
        strip.frame = CGRect(x: 0, y: 0, width: 390, height: 80)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        strip.render([.init(id: "photo", thumbnail: UIImage(systemName: "photo"), state: .uploading)])
        let preview = try #require(strip.firstView(identifier: "direct-message-attachment-preview"))
        func expected(_ style: UIUserInterfaceStyle) -> CGColor {
            UIColor.separator.withAlphaComponent(0.32)
                .resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).cgColor
        }
        #expect(preview.layer.borderColor == expected(.light))

        window.overrideUserInterfaceStyle = .dark
        window.layoutIfNeeded()
        strip.layoutIfNeeded()
        #expect(preview.layer.borderColor == expected(.dark))
    }

    @Test func historyMergesByIDAndKeepsEarlierWindowAfterRefresh() throws {
        func message(_ id: Int, body: String = "示例") throws -> DirectMessage {
            try JSONDecoder().decode(DirectMessage.self, from: Data("""
            {"id":\(id),"sender_id":2,"receiver_id":1,"content":"\(body)","created_at":0,"viewed":0,"is_markdown":0}
            """.utf8))
        }

        var timeline = DirectMessageTimeline(pageSize: 2)
        timeline.merge(try [message(3), message(1), message(2), message(2)])
        #expect(timeline.visibleMessages.map(\.id) == [2, 3])
        #expect(timeline.hasEarlier)
        timeline.showEarlier()
        timeline.merge(try [message(2, body: "更新"), message(4)])
        #expect(timeline.visibleMessages.map(\.id) == [1, 2, 3, 4])
        #expect(timeline.visibleMessages.first(where: { $0.id == 2 })?.content == "更新")
        #expect(!timeline.hasEarlier)
    }

    @Test func refreshIntervalDefaultsToWebsiteAndNeverGoesBelowMinimum() throws {
        let suite = "DirectMessageRefreshIntervalTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(DirectMessageRefreshInterval.seconds(in: defaults) == 10)
        DirectMessageRefreshInterval.set(20, in: defaults)
        #expect(DirectMessageRefreshInterval.seconds(in: defaults) == 20)
        DirectMessageRefreshInterval.set(1, in: defaults)
        #expect(DirectMessageRefreshInterval.seconds(in: defaults) == 4)
        #expect(DirectMessageRefreshInterval.options.allSatisfy { $0 >= DirectMessageRefreshInterval.minimum })
    }

    @Test func draftKeepsFailedTextAndGuardsAgainstDuplicateSends() throws {
        let drafts = DirectMessageDrafts()
        let key = DirectMessageDrafts.Key(owner: 1, peer: 2)
        let other = DirectMessageDrafts.Key(owner: 3, peer: 2)
        drafts.edit("中文\n第二行", for: key)
        let first = try #require(drafts.beginSending(key))
        #expect(first.content == "中文\n第二行")
        #expect(drafts.beginSending(key) == nil)
        drafts.finishSending(key, submission: first, delivery: .failed("试试重发"))
        #expect(drafts[key].text == "中文\n第二行")
        #expect(drafts[other].text.isEmpty)
        let retry = try #require(drafts.beginSending(key))
        #expect(retry.content == "中文\n第二行")
        drafts.edit("下一条草稿", for: key)
        drafts.finishSending(key, submission: retry, delivery: .idle)
        #expect(drafts[key].text == "下一条草稿")
    }

    @Test func attachmentsStayOutOfInputAndOnlyTheSentAttachmentsClear() throws {
        let drafts = DirectMessageDrafts()
        let key = DirectMessageDrafts.Key(owner: 1, peer: 2)
        let other = DirectMessageDrafts.Key(owner: 3, peer: 2)
        let first = try #require(URL(string: "https://fixture.invalid/one.png"))
        let second = try #require(URL(string: "https://fixture.invalid/two.png"))
        drafts.edit("正文", for: key)
        drafts.addAttachment(.init(id: "first", thumbnail: nil, state: .uploading), for: key)
        #expect(drafts.beginSending(key) == nil)
        drafts.updateAttachment("first", state: .ready(first), for: key)
        drafts.addAttachment(.init(id: "removed", thumbnail: nil, state: .ready(second)), for: key)
        drafts.removeAttachment("removed", from: key)
        drafts.updateAttachment("removed", state: .ready(second), for: key)
        #expect(drafts[key].text == "正文")
        #expect(drafts[other].attachments.isEmpty)

        let submission = try #require(drafts.beginSending(key))
        #expect(submission.content == "正文\n\n![图片](https://fixture.invalid/one.png)")
        drafts.finishSending(key, submission: submission, delivery: .failed("失败"))
        #expect(drafts[key].attachments.map(\.id) == ["first"])

        let retry = try #require(drafts.beginSending(key))
        drafts.addAttachment(.init(id: "second", thumbnail: nil, state: .ready(second)), for: key)
        drafts.finishSending(key, submission: retry, delivery: .idle)
        #expect(drafts[key].text.isEmpty)
        #expect(drafts[key].attachments.map(\.id) == ["second"])
        #expect(drafts.beginSending(key)?.content == "![图片](https://fixture.invalid/two.png)")
    }

    @Test func sendsMarkdownJSONWithSameOriginAndPreservesNewlines() async throws {
        let (client, _, identity) = try await makeClient()
        DirectMessageURLProtocol.response = (200, #"{"success":true}"#)
        let text = "中文\n第二行 & +\n\n![图片](https://fixture.invalid/example.png)"
        try await client.send(text, to: 2, as: identity)
        let request = try #require(DirectMessageURLProtocol.request)
        #expect(request.url?.path == "/api/notification/message/send")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Origin") == "https://fixture.invalid")
        let data = try #require(DirectMessageURLProtocol.body)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["receiverUid"] as? Int == 2)
        #expect(json["content"] as? String == text)
        #expect(json["markdown"] as? Bool == true)
    }

    @Test func rendersAnImageInsertedByThePostEditorAsAnInteractiveThumbnail() throws {
        let url = try #require(URL(string: "https://fixture.invalid/image.png"))
        let original = "测试图片"
        let edit = MarkdownSnippetInserter.apply(
            .image(url: url.absoluteString),
            to: original, selection: NSRange(location: (original as NSString).length, length: 0)
        )
        let cell = DirectMessageCell(style: .default, reuseIdentifier: nil)
        let message = DirectMessage(id: 1, senderID: 2, receiverID: 1, content: edit.text, createdAt: .now, viewed: 0, isMarkdown: 1)
        let appearance = DirectMessageCell.appearance(listWidth: 390, traits: cell.traitCollection)
        let blocks = DetailFloorRenderer().layoutMessage(message.content, markdown: true, appearance: appearance)
        var openedImage: URL?
        cell.configure(message, fromCurrentUser: false, showDate: false,
                       isContinuation: false, showAvatar: false, senderName: "林舟",
                       appearance: appearance, blocks: blocks, textOffset: 0,
                       openURL: { _ in Issue.record("图片应使用原生预览") },
                       openImage: { openedImage = $0 }, openSender: {})
        let body = try #require(child(of: DetailBlockStack.self, in: cell))
        let preview = try #require(body.arrangedSubviews.compactMap { $0 as? DirectMessageImageThumbnail }.first)
        #expect(child(of: DetailSelectableTextView.self, in: body)?.snapshot.string.contains(original) == true)
        preview.sendActions(for: .touchUpInside)
        #expect(openedImage == url)
    }

    @Test func messageBodyUsesSelectableTextKitAndPreservesInlineLinksAndOldPlainText() throws {
        let cell = DirectMessageCell(style: .default, reuseIdentifier: nil)
        let appearance = DirectMessageCell.appearance(listWidth: 390, traits: cell.traitCollection)
        let body = try #require(child(of: DetailBlockStack.self, in: cell))
        let sample = "**你好**，[示例](https://example.invalid)\n下一行"
        for markdown in [true, false] {
            let message = DirectMessage(id: 1, senderID: 2, receiverID: 1, content: sample, createdAt: .now, viewed: 0,
                                        isMarkdown: markdown ? 1 : 0)
            cell.configure(message, fromCurrentUser: false, showDate: false, isContinuation: false,
                           showAvatar: false, senderName: "林舟", appearance: appearance,
                           blocks: DetailFloorRenderer().layoutMessage(sample, markdown: markdown, appearance: appearance),
                           textOffset: 0,
                           openURL: { _ in }, openImage: { _ in }, openSender: {})
            let text = try #require(child(of: DetailSelectableTextView.self, in: body))
            text.selectAll(nil)
            let range = try #require(text.selectedTextRange)
            #expect(text.text(in: range) == (markdown ? "你好，示例\n下一行" : sample))
            #expect(text.snapshot.characters.contains { $0.link?.host == "example.invalid" } == markdown)
        }
    }

    @Test func textKitBubbleRelayoutUsesAppFontAdjustment() throws {
        let settings = AppTextSizeSettings.shared
        let oldValue = settings.pointOffset
        defer { settings.setPointOffset(oldValue) }
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        let sample = "用于检查私信缩放和换行的多行示例。\n第二行。"
        settings.setPointOffset(0)
        let ordinary = DirectMessageCell.appearance(listWidth: 390, traits: traits)
        settings.setPointOffset(8)
        let large = DirectMessageCell.appearance(listWidth: 390, traits: traits)
        #expect(large.pointSize == ordinary.pointSize + 8)
        func height(_ appearance: DetailTextAppearance) -> CGFloat? {
            guard case .text(let snapshot) = DetailFloorRenderer().layoutMessage(sample, markdown: true, appearance: appearance).first else {
                return nil
            }
            return snapshot.size.height
        }
        let ordinaryHeight = try #require(height(ordinary))
        let largeHeight = try #require(height(large))
        #expect(largeHeight > ordinaryHeight)
    }

    @Test(arguments: ["333", "实时", "哈耶", "Ag", "第一行\n第二行"])
    func messageBubbleCentersVisibleText(_ text: String) throws {
        let cell = DirectMessageCell(style: .default, reuseIdentifier: nil)
        cell.overrideUserInterfaceStyle = .light
        let appearance = DetailTextAppearance(width: 268, pointSize: 20, scale: 3, dark: false, compactWidth: true)
        let blocks = DetailFloorRenderer().layoutMessage(text, markdown: false, appearance: appearance)
        let message = DirectMessage(id: 1, senderID: 1, receiverID: 1, content: text, createdAt: .now, viewed: 1, isMarkdown: 0)
        cell.configure(message, fromCurrentUser: true, showDate: false, isContinuation: false,
                       showAvatar: false, senderName: "林舟", appearance: appearance, blocks: blocks,
                       textOffset: DirectMessageCell.textAlignmentOffset(in: blocks, pointSize: appearance.pointSize),
                       openURL: { _ in }, openImage: { _ in }, openSender: {})
        cell.frame.size.width = 390
        let fit = cell.contentView.systemLayoutSizeFitting(
            CGSize(width: 390, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        cell.frame.size.height = fit.height
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
        let bubble = try #require(child(of: DetailBlockStack.self, in: cell)?.superview)
        let format = UIGraphicsImageRendererFormat()
        format.scale = appearance.scale
        let rendered = UIGraphicsImageRenderer(bounds: bubble.bounds, format: format).image { context in
            UIColor.white.setFill()
            context.fill(bubble.bounds)
            bubble.layer.render(in: context.cgContext)
        }
        let image = try #require(rendered.cgImage)
        let width = image.width
        let height = image.height
        let rgba = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        rgba.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = try #require(rgba.data).assumingMemoryBound(to: UInt8.self)
        let rows = (0..<height).filter { y in
            (0..<width).contains { x in
                let index = y * rgba.bytesPerRow + x * 4
                return max(bytes[index], bytes[index + 1], bytes[index + 2]) < 100
            }
        }
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        let offset = CGFloat(first + last + 1 - height) / (2 * appearance.scale)
        #expect(abs(offset) <= 0.75, "visible text offset: \(offset) pt")
    }

    private func child<T: UIView>(of type: T.Type, in view: UIView) -> T? {
        if let view = view as? T { return view }
        return view.subviews.lazy.compactMap { child(of: type, in: $0) }.first
    }

    @Test func startsAnEmptyConversationWhenPeerExists() async throws {
        let (client, _, identity) = try await makeClient()
        DirectMessageURLProtocol.response = (200, #"{"success":true,"talkTo":{"member_id":2,"member_name":"林舟"},"msgArray":[]}"#)
        let history = try await client.load(peerID: 2, as: identity)
        #expect(history.peer.name == "林舟")
        #expect(history.messages.isEmpty)
        #expect(DirectMessageURLProtocol.request?.url?.path == "/api/notification/message/with/2")
    }

    @Test func loadsAndSendsMessagesToCurrentAccount() async throws {
        let (client, _, identity) = try await makeClient()
        DirectMessageURLProtocol.response = (200, """
        {"success":true,"talkTo":{"member_id":1,"member_name":"我"},"msgArray":[
            {"id":1,"sender_id":1,"receiver_id":1,"content":"示例","created_at":"2026-12-05T00:00:00Z","viewed":1,"is_markdown":1}
        ]}
        """)
        let history = try await client.load(peerID: identity.userID, as: identity)
        #expect(history.messages.map(\.content) == ["示例"])
        #expect(DirectMessageURLProtocol.request?.url?.path == "/api/notification/message/with/1")

        DirectMessageURLProtocol.response = (200, #"{"success":true}"#)
        try await client.send("自聊示例", to: identity.userID, as: identity)
        let data = try #require(DirectMessageURLProtocol.body)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["receiverUid"] as? Int == identity.userID)
    }

    @Test func distinguishesLoginExpiryAndUnconfirmedDelivery() async throws {
        let (client, store, identity) = try await makeClient()
        DirectMessageURLProtocol.response = (500, #"{"success":false,"status":404,"message":"USER NOT FOUND"}"#)
        await #expect(throws: DirectMessageError.loginRequired) {
            try await client.load(peerID: 2, as: identity)
        }
        DirectMessageURLProtocol.response = (503, #"{"success":false}"#)
        await #expect(throws: DirectMessageError.unconfirmed) {
            try await client.send("示例", to: 2, as: identity)
        }
        DirectMessageURLProtocol.response = (200, #"{"success":false,"message":"用户等级过低"}"#)
        await #expect(throws: DirectMessageError.rejected("用户等级过低")) {
            try await client.send("示例", to: 2, as: identity)
        }
        _ = await store.rotateSessionID()
        DirectMessageURLProtocol.request = nil
        await #expect(throws: DirectMessageError.sessionChanged) {
            try await client.send("示例", to: 2, as: identity)
        }
        #expect(DirectMessageURLProtocol.request == nil)
    }

    @Test func retriesHistoryOnceWhenConnectionDropsButNeverResendsMessages() async throws {
        let (client, _, identity) = try await makeClient()
        defer { DirectMessageURLProtocol.droppedConnections = 0 }
        DirectMessageURLProtocol.response = (200, #"{"success":true,"talkTo":{"member_id":2,"member_name":"林舟"},"msgArray":[]}"#)
        DirectMessageURLProtocol.droppedConnections = 1
        let history = try await client.load(peerID: 2, as: identity)
        #expect(history.peer.name == "林舟")

        DirectMessageURLProtocol.droppedConnections = 2
        await #expect(throws: URLError.self) {
            try await client.load(peerID: 2, as: identity)
        }

        DirectMessageURLProtocol.response = (200, #"{"success":true}"#)
        DirectMessageURLProtocol.droppedConnections = 1
        await #expect(throws: DirectMessageError.unconfirmed) {
            try await client.send("示例", to: 2, as: identity)
        }
    }

    private func makeClient() async throws -> (DirectMessageClient, CurrentAccountStore, DirectMessageIdentity) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DirectMessageURLProtocol.self]
        let session = URLSession(configuration: config)
        let store = CurrentAccountStore(storageKey: "direct-message-tests-\(UUID())")
        await store.save(AccountResponse(displayName: "我", isLoggedIn: true, profileURL: URL(string: "https://www.nodeseek.com/space/1")))
        let identity = try #require(await store.directMessageIdentity())
        return (DirectMessageClient(accountStore: store, session: session, baseURL: URL(string: "https://fixture.invalid")!,
                                    prepareCookies: {}), store, identity)
    }
}

private nonisolated final class DirectMessageURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var request: URLRequest?
    nonisolated(unsafe) static var body: Data?
    nonisolated(unsafe) static var response = (200, "")
    /// 接下来几次请求按「网络连接已中断」失败。
    nonisolated(unsafe) static var droppedConnections = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.request = request
        if Self.droppedConnections > 0 {
            Self.droppedConnections -= 1
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1_024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            Self.body = data
        } else {
            Self.body = request.httpBody
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.response.0, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.response.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private extension UIView {
    func firstView(identifier: String) -> UIView? {
        if accessibilityIdentifier == identifier { return self }
        for subview in subviews {
            if let match = subview.firstView(identifier: identifier) { return match }
        }
        return nil
    }
}
