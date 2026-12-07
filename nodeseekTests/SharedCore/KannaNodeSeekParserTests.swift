//
//  KannaNodeSeekParserTests.swift
//  nodeseekTests
//
//  Created by Codex on 2026/4/27.
//

import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import NodeSeekCore
#else
@testable import nodeseek
#endif

private final class FixtureToken {}

enum FixtureLoader {
    static func html(named name: String) throws -> String {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        let url = try #require(bundle.url(forResource: name, withExtension: "html", subdirectory: "Fixtures"))
        #else
        let bundle = Bundle(for: FixtureToken.self)
        let url = try #require(bundle.url(forResource: name, withExtension: "html"))
        #endif
        return try String(contentsOf: url, encoding: .utf8)
    }
}

struct KannaNodeSeekParserTests {
    @Test func hidesWebsiteBlockedRowsAndKeepsDirectLinksAndFloorNumbers() throws {
        let parser = KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
        let hidden = "<li class='blocked-post post-list-item'><a class='post-title' href='/post-7-1'>隐藏</a></li>"
        let visible = "<li class='post-list-item'><a class='post-title' href='/post-8-1'>可见</a></li>"
        #expect(try parser.parsePostList(html: hidden + visible).map(\.id) == ["8"])
        #expect(try parser.parsePostList(html: hidden + "<aside><a href='/post-9-1'>侧栏</a></aside>").isEmpty)
        let detail = try parser.parsePostDetail(html: """
        <div class="nsk-post"><div class="post-title"><h1>主题</h1></div>
        <div class="content-item"><article class="post-content">直接访问的正文</article></div>
        <ul class="comments">
          <li class="content-item blocked-comment" id="1"><a class="author-name">隐藏作者</a><article class="post-content">隐藏的回复</article></li>
          <li class="content-item" id="2"><a class="author-name">可见作者</a><a class="floor-link">#2</a><article class="post-content">可见回复</article></li>
        </ul></div>
        """, url: NodeSeekSite.postURL(id: "7", page: 1))
        #expect(detail.contentHTML.contains("直接访问的正文"))
        #expect(detail.comments.map(\.floorText) == ["#2"])
    }

    @Test func laterPageReadsOwnerFromPostConfigAndKeepsFirstReplySeparate() throws {
        let html = """
        <script id="nodeseek-captured-config" type="application/json">
          {"postData":{"op":{"uid":9,"name":"酒神"}}}
        </script>
        <div class="nsk-post">
          <div class="post-title"><a class="post-title-link">对邀请码发放机制的调整总结</a></div>
          <ul class="comments"><li class="content-item" data-comment-id="12147134">
            <a class="author-name" href="/space/32">又是熟悉的旋律</a>
            <a class="floor-link">#11</a><article class="post-content">回复</article>
          </li></ul>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
        let detail = try parser.parsePostDetail(html: html, url: NodeSeekSite.postURL(id: "893437", page: 2))

        #expect(detail.title == "对邀请码发放机制的调整总结")
        #expect(detail.authorName == "酒神")
        #expect(detail.authorProfileURL?.path == "/space/9")
        #expect(detail.contentHTML.isEmpty)
        #expect(detail.comments.first?.authorName == "又是熟悉的旋律")
        #expect(detail.comments.first?.floorText == "#11")
    }

    @Test func parsesAuthorStatusBadgesForPostAndComments() throws {
        let html = """
        <div class="nsk-post-wrapper"><div class="nsk-post">
          <div class="post-title"><h1>作者状态标签</h1></div>
          <div id="0" class="content-item"><div class="author-info">
            <a class="author-name" href="/space/1">Neutralize</a>
            <span class="is-poster role-tag nsk-badge">楼主</span>
            <span class="role-tag nsk-badge"><svg><use href="#alarm"></use></svg><span>临时禁言</span></span>
            <span class="role-tag"> 新身份 </span>
            <span class="nsk-badge">临时禁言</span><span class="role-tag"> </span>
          </div><article class="post-content"><p>正文</p></article></div>
        </div><ul class="comments">
          <li id="3" data-comment-id="3" class="content-item"><div class="author-info">
            <a class="author-name" href="/space/3">评论作者</a>
            <span class="role-tag nsk-badge"><span>临时禁言</span></span>
            <span class="nsk-badge">Dev</span>
          </div><article class="post-content"><p>评论</p></article></li>
          <li id="4" data-comment-id="4" class="content-item"><div class="author-info">
            <a class="author-name" href="/space/1">Neutralize</a>
            <span class="is-poster role-tag nsk-badge">楼主</span>
            <span class="nsk-badge">临时禁言</span>
          </div><article class="post-content"><p>楼主回复</p></article></li>
        </ul></div>
        """
        let detail = try KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL).parsePostDetail(
            html: html, url: NodeSeekSite.postURL(id: "956253", page: 1)
        )
        #expect(detail.authorBadgeTexts == ["临时禁言", "新身份"])
        #expect(detail.comments.map(\.authorBadgeTexts) == [["临时禁言", "Dev"], ["临时禁言"]])
        #expect(detail.comments.last?.isPoster == true)
        let updatedDetails = [
            detail.updatingFavoriteState(count: 2, isCollected: true),
            detail.updatingPostLikeState(count: 2, isClicked: true),
            detail.updatingPostChickenLegState(count: 2, isClicked: true),
            detail.updatingPostOpposeState(count: 2, isClicked: true),
            detail.updatingCommentLikeState(commentID: "3", count: 2, isClicked: true),
            detail.updatingCommentChickenLegState(commentID: "3", count: 2, isClicked: true),
            detail.updatingCommentOpposeState(commentID: "3", count: 2, isClicked: true)
        ]
        for updated in updatedDetails {
            #expect(updated.authorBadgeTexts == detail.authorBadgeTexts)
            #expect(updated.comments.map(\.authorBadgeTexts) == detail.comments.map(\.authorBadgeTexts))
        }
        let unbadged = try KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL).parsePostDetail(
            html: "<div class='post-title'><h1>无作者标签</h1></div>",
            url: NodeSeekSite.postURL(id: "2", page: 1)
        )
        #expect(unbadged.authorBadgeTexts.isEmpty)
    }

    @Test(arguments: ["trade", "carpool", "daily"])
    func lowLevelWarningUsesOriginalPosterFromConfig(category: String) throws {
        let payload = Data("{\"postData\":{\"category\":\"\(category)\",\"rank\":0,\"op\":{\"uid\":70925},\"comments\":[{\"uid\":999,\"rank\":0}]}}".utf8).base64EncodedString()
        let html = """
        <div class="post-title"><h1>测试帖子</h1></div>
        <script id="temp-script">\(payload)</script>
        """
        let detail = try KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL).parsePostDetail(
            html: html, url: NodeSeekSite.postURL(id: "975028", page: 2)
        )
        #expect(detail.lowLevelWarningAuthorID == (category == "daily" ? nil : 70925))
        #expect(detail.updatingFavoriteState(count: 2, isCollected: true).lowLevelWarningAuthorID == detail.lowLevelWarningAuthorID)
    }

    @Test(arguments: [(31037, true), (999, false)])
    func ownPostComparesOriginalPosterWithLoggedInUser(memberID: Int, isOwn: Bool) throws {
        let payload = Data("{\"user\":{\"member_id\":\(memberID)},\"postData\":{\"category\":\"review\",\"op\":{\"uid\":31037}}}".utf8).base64EncodedString()
        let html = """
        <div class="post-title"><h1>测试</h1></div>
        <script id="temp-script">\(payload)</script>
        """
        let parser = KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
        let detail = try parser.parsePostDetail(html: html, url: NodeSeekSite.postURL(id: "1016685", page: 2))
        #expect(detail.isOwnPost == isOwn)

        let loggedOut = try parser.parsePostDetail(
            html: "<div class=\"post-title\"><h1>测试</h1></div>",
            url: NodeSeekSite.postURL(id: "1016685", page: 1)
        )
        #expect(loggedOut.isOwnPost == false)
    }

    @Test func ownCommentsMatchCommentPosterWithLoggedInUser() throws {
        let config = #"{"user":{"member_id":31037},"postData":{"op":{"uid":1},"comments":[{"commentId":13684177,"floorIndex":0,"poster":{"uid":1}},{"commentId":13684926,"floorIndex":1,"poster":{"uid":31037}},{"commentId":13684999,"floorIndex":2,"poster":{"uid":999}}]}}"#
        let payload = Data(config.utf8).base64EncodedString()
        let html = """
        <div class="post-title"><h1>测试</h1></div>
        <div class="nsk-post"><div class="content-item" id="0" data-comment-id="13684177">
          <a class="author-name" href="/space/1">楼主</a><article class="post-content">正文</article>
        </div><ul class="comments">
          <li class="content-item" id="1" data-comment-id="13684926"><a class="author-name" href="/space/31037">我</a><article class="post-content">你好</article></li>
          <li class="content-item" id="2" data-comment-id="13684999"><a class="author-name" href="/space/999">别人</a><article class="post-content">路过</article></li>
        </ul></div>
        <script id="temp-script">\(payload)</script>
        """
        let parser = KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
        let detail = try parser.parsePostDetail(html: html, url: NodeSeekSite.postURL(id: "1016685", page: 1))

        #expect(detail.comments.map(\.isOwnComment) == [true, false])
        #expect(detail.isOwnPost == false)
    }

    @Test func commentsCarrySourceMarkdownAndEditedTimeFromPageConfig() throws {
        let config = #"{"postData":{"comments":[{"commentId":13684926,"floorIndex":1,"markdown":"第一行\n\n第二行","time":{"editedDateFormated":"2026-10-29 15:08:30"}},{"commentId":13684999,"floorIndex":2,"markdown":"路过","time":{}}]}}"#
        let payload = Data(config.utf8).base64EncodedString()
        let html = """
        <div class="post-title"><h1>测试</h1></div>
        <div class="nsk-post"><ul class="comments">
          <li class="content-item" id="1" data-comment-id="13684926"><a class="author-name" href="/space/31037">我</a><article class="post-content">你好</article></li>
          <li class="content-item" id="2" data-comment-id="13684999"><a class="author-name" href="/space/999">别人</a><article class="post-content">路过</article></li>
          <li class="content-item" id="3" data-comment-id="1"><a class="author-name" href="/space/1">热评</a><article class="post-content">其他页</article></li>
        </ul></div>
        <script id="temp-script">\(payload)</script>
        """
        let parser = KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
        let detail = try parser.parsePostDetail(html: html, url: NodeSeekSite.postURL(id: "1016685", page: 1))

        #expect(detail.comments.map(\.markdown) == ["第一行\n\n第二行", "路过", nil])
        #expect(detail.comments.map(\.editedAtTitleText) == ["2026-10-29 15:08:30", nil, nil])
    }

    @Test func lowLevelWarningFallsBackToBodyAuthorWithoutUsingCommentAuthor() throws {
        let html = """
        <div class="post-title"><h1>测试帖子</h1></div>
        <div class="nsk-post"><div class="content-item">
          <a class="author-name" href="/space/70925">楼主</a>
          <span class="content-category"><a href="/categories/trade">交易</a></span>
          <article class="post-content">正文</article>
        </div><ul class="comments"><li class="content-item">
          <a class="author-name" href="/space/999">回帖用户</a>
          <span class="content-category"><a href="/categories/carpool">拼车</a></span>
        </li></ul></div>
        """
        let parser = KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
        let detail = try parser.parsePostDetail(html: html, url: NodeSeekSite.postURL(id: "975028", page: 1))
        #expect(detail.lowLevelWarningAuthorID == 70925)
        let ordinary = try parser.parsePostDetail(
            html: html.replacingOccurrences(of: "/categories/trade", with: "/categories/daily"),
            url: NodeSeekSite.postURL(id: "975028", page: 1)
        )
        #expect(ordinary.lowLevelWarningAuthorID == nil)
    }

    @Test func parsesAccountFromRightPanelUserCard() throws {
        let html = """
        <header>
            <div id="nsk-head" class="nsk-container">
                <ul class="nav-menu">
                    <li class="right-button-group">
                        <a href="/notification">
                            <svg class="iconpark-icon" style="color:rgb(243, 17, 17)">
                                <use href="#remind"></use>
                            </svg>
                        </a>
                    </li>
                </ul>
            </div>
        </header>
        <div id="nsk-right-panel-container">
            <div class="user-card">
                <div class="user-head">
                    <a title="缭雾" href="/space/31037">
                        <img src="/avatar/31037.png" alt="缭雾" class="avatar-normal skeleton">
                    </a>
                    <div class="menu">
                        <a href="/space/31037" class="Username">缭雾</a>
                    </div>
                </div>
                <div class="user-stat">
                    <div class="stat-block">
                        <div><a href="/progress"><span>等级 Lv 1</span></a></div>
                        <div><a href="/credit"><span>鸡腿 306</span></a></div>
                        <div><a href="/stardust/list?member_id=31037"><span>星辰 2</span></a></div>
                    </div>
                </div>
            </div>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let account = try parser.parseAccount(html: html)

        #expect(account.isLoggedIn)
        #expect(account.displayName == "缭雾")
        #expect(account.avatarURL?.absoluteString == "https://www.nodeseek.com/avatar/31037.png")
        #expect(account.profileURL?.absoluteString == "https://www.nodeseek.com/space/31037")
        #expect(account.stats == ["等级 Lv 1", "鸡腿 306", "星辰 2"])
        #expect(account.notification?.url.absoluteString == "https://www.nodeseek.com/notification")
        #expect(account.notification?.iconColorCSS == "rgb(243, 17, 17)")
    }

    @Test func parsesNotificationEntryWithoutUnreadColor() throws {
        let html = """
        <header>
            <div id="nsk-head" class="nsk-container">
                <ul class="nav-menu">
                    <li class="right-button-group">
                        <a href="/notification">
                            <svg class="iconpark-icon"><use href="#remind"></use></svg>
                        </a>
                    </li>
                </ul>
            </div>
        </header>
        <script id="nodeseek-captured-config" type="application/json">
        {
          "user": {
            "member_id": 31037,
            "member_name": "缭雾"
          }
        }
        </script>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let account = try parser.parseAccount(html: html)

        #expect(account.notification?.url.absoluteString == "https://www.nodeseek.com/notification")
        #expect(account.notification?.iconColorCSS == nil)
    }

    @Test func parsesGuestAccountWhenRightPanelHasNoUserCard() throws {
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let account = try parser.parseAccount(html: "<div id=\"nsk-right-panel-container\"></div>")

        #expect(!account.isLoggedIn)
        #expect(account.displayName == "游客")
        #expect(account.avatarURL == nil)
        #expect(account.stats.isEmpty)
    }

    @Test func parsesAccountFromTempScriptWhenRightPanelIsSkeleton() throws {
        let accountJSON = """
        {
          "user": {
            "member_id": 31037,
            "member_name": "缭雾",
            "rank": 1,
            "coin": 330,
            "stardust": 2
          }
        }
        """
        let payload = Data(accountJSON.utf8).base64EncodedString()
        let html = """
        <div id="nsk-right-panel-container">
            <div id="usercard-me" class="skeleton" style="height: 146px; margin-bottom: 10px"></div>
        </div>
        <script id="temp-script" type="application/json">\(payload)</script>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let account = try parser.parseAccount(html: html)

        #expect(account.isLoggedIn)
        #expect(account.displayName == "缭雾")
        #expect(account.avatarURL?.absoluteString == "https://www.nodeseek.com/avatar/31037.png")
        #expect(account.profileURL?.absoluteString == "https://www.nodeseek.com/space/31037")
        #expect(account.stats == ["等级 Lv 1", "鸡腿 330", "星辰 2"])
    }

    @Test func parsesAccountFromTempScriptWithoutSkeletonUserCard() throws {
        let accountJSON = """
        {
          "user": {
            "member_id": 31037,
            "member_name": "缭雾",
            "rank": 1,
            "coin": 330,
            "stardust": 2
          }
        }
        """
        let payload = Data(accountJSON.utf8).base64EncodedString()
        let html = """
        <div id="nsk-right-panel-container"></div>
        <script id="temp-script" type="application/json">\(payload)</script>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let account = try parser.parseAccount(html: html)

        #expect(account.isLoggedIn)
        #expect(account.displayName == "缭雾")
        #expect(account.avatarURL?.absoluteString == "https://www.nodeseek.com/avatar/31037.png")
        #expect(account.profileURL?.absoluteString == "https://www.nodeseek.com/space/31037")
        #expect(account.stats == ["等级 Lv 1", "鸡腿 330", "星辰 2"])
    }

    @Test func parsesAccountFromCapturedWebViewConfig() throws {
        let html = """
        <script id="nodeseek-captured-config" type="application/json">
        {
          "user": {
            "member_id": 31037,
            "member_name": "缭雾",
            "rank": 1,
            "coin": 330,
            "stardust": 2
          }
        }
        </script>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let account = try parser.parseAccount(html: html)

        #expect(account.isLoggedIn)
        #expect(account.displayName == "缭雾")
        #expect(account.avatarURL?.absoluteString == "https://www.nodeseek.com/avatar/31037.png")
        #expect(account.profileURL?.absoluteString == "https://www.nodeseek.com/space/31037")
        #expect(account.stats == ["等级 Lv 1", "鸡腿 330", "星辰 2"])
    }

    @Test func parsesPostListFixture() throws {
        let html = try FixtureLoader.html(named: "post-list-basic")
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let posts = try parser.parsePostList(html: html)

        let post = try #require(posts.first)
        #expect(posts.count == 1)
        #expect(post.id == "123")
        #expect(post.title == "测试帖子")
        #expect(post.url.absoluteString == "https://www.nodeseek.com/post-123")
        #expect(post.authorName == "mist")
        #expect(post.nodeName == "VPS")
        #expect(post.replyCount == 2)
        #expect(post.lastActivityText == "1 分钟前")
        #expect(post.avatarURL == nil)
    }

    @Test func parsesPostListFromPostLinksWhenClassNamesChange() throws {
        let html = try FixtureLoader.html(named: "post-list-link-fallback")
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let posts = try parser.parsePostList(html: html)

        let post = try #require(posts.first)
        #expect(posts.count == 1)
        #expect(post.id == "456")
        #expect(post.title == "没有标准 class 的标题")
        #expect(post.url.absoluteString == "https://www.nodeseek.com/post-456")
        #expect(post.authorName == "alice")
        #expect(post.nodeName == "日常")
        #expect(post.replyCount == 12)
        #expect(post.lastActivityText == "2 小时前")
        #expect(post.avatarURL == nil)
    }

    @Test func ignoresFooterPromotionLinksWhenStandardPostListExists() throws {
        let html = """
        <main>
            <article class="post-item">
                <a class="post-title" href="/post-123">测试帖子</a>
                <a class="post-author" href="/user/mist">mist</a>
                <a class="post-node" href="/go/vps">VPS</a>
                <span class="reply-count">2</span>
                <span class="last-active">1 分钟前</span>
            </article>
        </main>
        <footer>
            <div class="group-head-link">商业推广</div>
            <ul>
                <a href="/post-6797-1"><li>商家申请规则</li></a>
                <a href="/post-6800-1"><li>Premium Provider</li></a>
                <a href="/post-361666-1"><li>广告合作</li></a>
            </ul>
        </footer>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let posts = try parser.parsePostList(html: html)

        #expect(posts.map(\.id) == ["123"])
        #expect(posts.map(\.title) == ["测试帖子"])
    }

    @Test func ignoresFooterPromotionLinksWhenUsingPostLinkFallback() throws {
        let html = """
        <section class="topic-list">
            <div class="topic-row">
                <a href="/post-456">没有标准 class 的标题</a>
                <a href="/space/alice">alice</a>
                <a href="/go/daily">日常</a>
                <span>12 回复</span>
                <time>2 小时前</time>
            </div>
        </section>
        <footer>
            <div class="group-head-link">商业推广</div>
            <ul>
                <a href="/post-6797-1"><li>商家申请规则</li></a>
                <a href="/post-6800-1"><li>Premium Provider</li></a>
                <a href="/post-361666-1"><li>广告合作</li></a>
            </ul>
        </footer>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let posts = try parser.parsePostList(html: html)

        #expect(posts.map(\.id) == ["456"])
        #expect(posts.map(\.title) == ["没有标准 class 的标题"])
    }

    @Test func parsesCommentReactionCountsFromDetailCommentMenuDOM() throws {
        let html = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-1">测试详情</a></h1></div>
            <div id="0" data-comment-id="100" class="content-item">
                <div class="author-info"><a class="author-name" href="/space/1">楼主</a></div>
                <article class="post-content"><p>正文</p></article>
            </div>
            <ul class="comments">
                <li id="1" data-comment-id="101" class="content-item">
                    <div class="author-info"><a class="author-name" href="/space/2">alice</a></div>
                    <article class="post-content"><p>评论</p></article>
                    <div class="comment-menu-mount">
                        <div data-v-254da704 class="comment-menu">
                            <div data-v-254da704 title="点赞" class="menu-item">
                                <svg data-v-254da704 class="iconpark-icon"></svg>
                                <span data-v-254da704>0</span>
                            </div>
                            <div data-v-254da704 title="加鸡腿" class="menu-item clicked">
                                <svg data-v-254da704 class="iconpark-icon"></svg>
                                <span data-v-254da704>1</span>
                            </div>
                            <div data-v-254da704 title="反对" class="menu-item clicked">
                                <svg data-v-254da704 class="iconpark-icon">
                                    <use data-v-254da704 href="#bad-one"></use>
                                </svg>
                                <span data-v-254da704>0</span>
                            </div>
                        </div>
                    </div>
                </li>
            </ul>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-1-1")!)

        let comment = try #require(detail.comments.first)
        #expect(comment.likeCount == 0)
        #expect(comment.chickenLegCount == 1)
        #expect(comment.isChickenLegClicked == true)
        #expect(comment.opposeCount == 0)
        #expect(comment.isOpposeClicked == true)
    }

    @Test func parsesPostBodyReactionCountsFromDetailMenuDOM() throws {
        let html = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-1">测试详情</a></h1></div>
            <div id="0" data-comment-id="100" class="content-item">
                <div class="author-info"><a class="author-name" href="/space/1">楼主</a></div>
                <article class="post-content"><p>正文</p></article>
                <div data-v-254da704 class="comment-menu">
                    <div data-v-254da704 title="点赞" class="menu-item">
                        <svg data-v-254da704 class="iconpark-icon">
                            <use data-v-254da704 href="#good-one"></use>
                        </svg>
                        <span data-v-254da704>2</span>
                    </div>
                    <div data-v-254da704 title="加鸡腿" class="menu-item clicked">
                        <svg data-v-254da704 class="iconpark-icon">
                            <use data-v-254da704 href="#chicken-leg"></use>
                        </svg>
                        <span data-v-254da704>3</span>
                    </div>
                    <div data-v-254da704 title="反对" class="menu-item clicked">
                        <svg data-v-254da704 class="iconpark-icon">
                            <use data-v-254da704 href="#bad-one"></use>
                        </svg>
                        <span data-v-254da704>4</span>
                    </div>
                    <div data-v-254da704 title="收藏" class="menu-item clicked">
                        <svg data-v-254da704 class="iconpark-icon">
                            <use data-v-254da704 href="#star-6negdgdk"></use>
                        </svg>
                        <span data-v-254da704>5</span>
                    </div>
                </div>
            </div>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-1-1")!)

        #expect(detail.likeCount == 2)
        #expect(detail.chickenLegCount == 3)
        #expect(detail.isChickenLegClicked == true)
        #expect(detail.opposeCount == 4)
        #expect(detail.isOpposeClicked == true)
        #expect(detail.favoriteCount == 5)
        #expect(detail.isFavoriteCollected == true)
    }

    @Test func parsesPostBodyAndCommentSignaturesFromDetailDOM() throws {
        let html = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-1">测试详情</a></h1></div>
            <div id="0" data-comment-id="100" class="content-item">
                <div class="author-info"><a class="author-name" href="/space/1">楼主</a></div>
                <article class="post-content"><p>正文</p></article>
                <div class="signature">
                    <p><a href="https://github.com/chaos-zhu/easynode">✨webssh面板EasyNode</a> ｜ <a href="https://t.me/easynode_notify">✨TG频道</a></p>
                </div>
            </div>
            <ul class="comments">
                <li id="1" data-comment-id="101" class="content-item">
                    <div class="author-info"><a class="author-name" href="/space/2">alice</a></div>
                    <article class="post-content"><p>评论</p></article>
                    <div class="signature">
                        <h2>[★跳楼机★] | <a href="https://vps-jsq.xiaoge.de/">余值算器</a></h2>
                    </div>
                </li>
            </ul>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-1-1")!)

        #expect(detail.signatureHTML?.contains("webssh面板EasyNode") == true)
        #expect(detail.contentHTML.contains("webssh面板EasyNode") == false)
        let comment = try #require(detail.comments.first)
        #expect(comment.signatureHTML?.contains("余值算器") == true)
        #expect(comment.contentHTML.contains("余值算器") == false)
    }

    @Test func parsesRenderedPostBodyReactionCountsFromCurrentMenuDOM() throws {
        let html = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-1">测试详情</a></h1></div>
            <div id="0" data-comment-id="9908634" class="content-item" style="position: relative;">
                <div class="author-info"><a href="/space/31037" class="author-name">缭雾</a><span class="is-poster role-tag nsk-badge">楼主</span></div>
                <article class="post-content"><p>正文</p></article>
                <div data-v-254da704="" class="comment-menu">
                    <div data-v-254da704="" title="点赞" class="menu-item">
                        <svg data-v-254da704="" class="iconpark-icon"><use data-v-254da704="" href="#good-one"></use></svg>
                        <span data-v-254da704="">2</span>
                    </div>
                    <div data-v-254da704="" title="加鸡腿" class="menu-item">
                        <svg data-v-254da704="" class="iconpark-icon"><use data-v-254da704="" href="#chicken-leg"></use></svg>
                        <span data-v-254da704="">1</span>
                    </div>
                    <div data-v-254da704="" title="反对" class="menu-item">
                        <svg data-v-254da704="" class="iconpark-icon"><use data-v-254da704="" href="#bad-one"></use></svg>
                        <span data-v-254da704="">0</span>
                    </div>
                    <div data-v-254da704="" title="收藏" class="menu-item">
                        <svg data-v-254da704="" class="iconpark-icon"><use data-v-254da704="" href="#star-6negdgdk"></use></svg>
                        <span data-v-254da704="">10</span>
                    </div>
                    <div data-v-254da704="" class="menu-item">
                        <svg data-v-254da704="" class="iconpark-icon"><use data-v-254da704="" href="#quote"></use></svg>
                        <span data-v-254da704="">引用</span>
                    </div>
                </div>
            </div>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-1-1")!)

        #expect(detail.likeCount == 2)
        #expect(detail.chickenLegCount == 1)
        #expect(detail.opposeCount == 0)
        #expect(detail.favoriteCount == 10)
    }

    @Test func favoriteCountIgnoresEditorNameAndYearBeforeMenuIsMounted() throws {
        let url = URL(string: "https://www.nodeseek.com/post-1068729-1")!
        let parser = KannaNodeSeekParser(baseURL: url)
        for count in [nil, 0, 2026] as [Int?] {
            let config = count.map { "<script id='nodeseek-captured-config' type='application/json'>{\"postData\":{\"collectionCount\":\($0)}}</script>" } ?? ""
            let html = """
            <div class="nsk-post"><div class="post-title"><h1><a class="post-title-link">主题</a></h1></div>
            <div id="0" data-comment-id="1" class="content-item">
            <span class="date-updated" title="Edited 2026-11-20 22:06:19 by 珍宝收藏家">edited 8min ago</span>
            <article class="post-content"><a title="收藏教程 2019">第 2 章</a></article>
            <div class="comment-menu-mount"></div></div></div>\(config)
            """
            let detail = try parser.parsePostDetail(html: html, url: url)
            #expect(detail.favoriteCount == count)
        }
    }

    @Test func parsesFavoriteCountFromRenderedMenuBeforeGenericStarMatches() throws {
        let html = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-1">测试详情</a></h1></div>
            <div id="0" data-comment-id="9908634" class="content-item">
                <div class="author-info"><a href="/space/31037" class="author-name">缭雾</a></div>
                <article class="post-content"><p>正文</p></article>
                <span data-testid="star-debug" title="star 1"></span>
                <div data-v-254da704="" class="comment-menu">
                    <div data-v-254da704="" title="收藏" class="menu-item">
                        <svg data-v-254da704="" class="iconpark-icon"><use data-v-254da704="" href="#star-6negdgdk"></use></svg>
                        <span data-v-254da704="">10</span>
                    </div>
                </div>
            </div>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-1-1")!)

        #expect(detail.favoriteCount == 10)
    }

    @Test(arguments: [nil, 0, 7, 2026] as [Int?])
    func favoriteCountIgnoresYearInPostContent(configuredCount: Int?) throws {
        let config = configuredCount.map {
            #"<script id="nodeseek-captured-config" type="application/json">{"postData":{"collectionCount":\#($0),"collected":true}}</script>"#
        } ?? ""
        let html = """
        <div class="nsk-post">
          <div class="post-title"><h1>测试</h1></div>
          <div id="0" class="content-item">
            <article class="post-content"><a title="收藏列表">2026 年度书单</a></article>
            <div class="signature"><div class="comment-menu">
              <span class="menu-item \(configuredCount == nil ? "clicked" : "")" title="收藏">2026</span>
            </div></div>
          </div>
        </div>
        \(config)
        """
        let parser = KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
        let detail = try parser.parsePostDetail(html: html, url: NodeSeekSite.postURL(id: "1", page: 1))
        #expect(detail.favoriteCount == configuredCount)
        #expect(detail.isFavoriteCollected == (configuredCount != nil))
    }

    @Test(arguments: [("2026-11-20", nil), ("2026", 2026)] as [(String, Int?)])
    func legacyFavoriteButtonReadsOnlyStandaloneSiblingCounts(text: String, expected: Int?) throws {
        let html = """
        <div class="nsk-post"><div class="post-title"><h1>测试</h1></div>
          <div id="0" class="content-item"><article class="post-content">正文<span class="comment-menu-mount"></span></article>
            <button title="收藏"></button><span>\(text)</span>
          </div>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: NodeSeekSite.baseURL)
        let detail = try parser.parsePostDetail(html: html, url: NodeSeekSite.postURL(id: "1", page: 1))
        #expect(detail.favoriteCount == expected)
    }

    @Test func prefersRenderedReactionCountsOverStaleCapturedConfiguration() throws {
        let postJSON = """
        {
          "postData": {
            "collectionCount": 1,
            "collected": false,
            "comments": [
              {
                "commentId": 9908634,
                "floorIndex": 0,
                "likeCount": 1,
                "dislikeCount": 0,
                "upvoteCount": 1,
                "upvoted": true
              }
            ]
          }
        }
        """
        let html = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-1">测试详情</a></h1></div>
            <div id="0" data-comment-id="9908634" class="content-item">
                <div class="author-info"><a href="/space/31037" class="author-name">缭雾</a><span class="is-poster role-tag nsk-badge">楼主</span></div>
                <article class="post-content"><p>正文</p></article>
                <div data-v-254da704="" class="comment-menu">
                    <div data-v-254da704="" title="点赞" class="menu-item"><span data-v-254da704="">2</span></div>
                    <div data-v-254da704="" title="加鸡腿" class="menu-item"><span data-v-254da704="">1</span></div>
                    <div data-v-254da704="" title="反对" class="menu-item"><span data-v-254da704="">0</span></div>
                    <div data-v-254da704="" title="收藏" class="menu-item"><span data-v-254da704="">10</span></div>
                </div>
            </div>
        </div>
        <script id="nodeseek-captured-config" type="application/json">\(postJSON)</script>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-1-1")!)

        #expect(detail.likeCount == 2)
        #expect(!detail.isLikeClicked)
        #expect(detail.chickenLegCount == 1)
        #expect(detail.favoriteCount == 10)
    }

    @Test func usesCapturedPostConfigurationForReactionCountsBeforeMenuRenders() throws {
        let postJSON = """
        {
          "postData": {
            "postId": 1,
            "collectionCount": 17,
            "collected": true,
            "comments": [
              {
                "commentId": 100,
                "floorIndex": 0,
                "likeCount": 12,
                "dislikeCount": 2,
                "upvoted": false,
                "upvoteCount": 15
              },
              {
                "commentId": 101,
                "floorIndex": 1,
                "likeCount": 7,
                "dislikeCount": 1,
                "upvoted": true,
                "liked": false,
                "upvoteCount": 9
              }
            ]
          }
        }
        """
        let html = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-1">测试详情</a></h1></div>
            <div id="0" data-comment-id="100" class="content-item">
                <div class="author-info"><a class="author-name" href="/space/1">楼主</a></div>
                <article class="post-content"><p>正文</p></article>
                <div class="comment-menu-mount"></div>
            </div>
            <ul class="comments">
                <li id="1" data-comment-id="101" class="content-item">
                    <div class="author-info"><a class="author-name" href="/space/2">alice</a></div>
                    <article class="post-content"><p>评论</p></article>
                    <div class="comment-menu-mount"></div>
                </li>
            </ul>
        </div>
        <script id="nodeseek-captured-config" type="application/json">\(postJSON)</script>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-1-1")!)

        #expect(detail.likeCount == 15)
        #expect(!detail.isLikeClicked)
        #expect(detail.opposeCount == 2)
        #expect(detail.chickenLegCount == 12)
        #expect(detail.favoriteCount == 17)
        #expect(detail.isFavoriteCollected == true)

        let comment = try #require(detail.comments.first)
        #expect(comment.likeCount == 9)
        #expect(comment.isLikeClicked)
        #expect(comment.opposeCount == 1)
        #expect(comment.chickenLegCount == 7)
    }

    @Test func parsesMissingPostListAuthorAsEmpty() throws {
        let html = """
        <ul class="post-list">
            <li class="post-list-item">
                <div class="post-list-content">
                    <div role="heading" aria-level="3" class="post-title">
                        <a href="/post-789-1">缺少作者的帖子</a>
                    </div>
                    <div class="post-info">
                        <span class="info-item info-views"><span title="45 views">45</span></span>
                        <span title="3 comments" class="info-item info-comments-count"><span title="4 comments">3</span></span>
                        <a href="/post-789-1#3" class="info-item info-last-comment-time">
                            <time title="2026-04-29 13:46:24">32s ago</time>
                        </a>
                    </div>
                </div>
            </li>
        </ul>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let post = try #require(try parser.parsePostList(html: html).first)

        #expect(post.authorName.isEmpty)
        #expect(post.authorProfileURL == nil)
        #expect(post.avatarURL == nil)
    }

    @Test func parsesPinnedPostListItemFromTitleIcon() throws {
        let html = """
        <ul class="post-list">
            <li class="post-list-item">
                <div class="post-list-content">
                    <div role="heading" aria-level="3" class="post-title">
                        <a href="/post-1033-1" target="">[小白入门科普] 服务器行业黑话大全 持续更新中.......</a>
                        <a href="/award" title="推荐阅读">
                            <svg class="iconpark-icon award" style="width:15px;height:15px"><use href="#diamonds"></use></svg>
                        </a>
                        <span title="置顶">
                            <svg class="iconpark-icon pined circle-icon" style="width:15px;height:15px"><use href="#pin"></use></svg>
                        </span>
                    </div>
                    <div class="post-info">
                        <span class="info-item info-author"><a href="/space/1769">斯巴达</a></span>
                        <span class="info-item info-views"><span title="169842 views">169842</span></span>
                        <span title="2403 comments" class="info-item info-comments-count"><span title="2404 comments">2403</span></span>
                        <a href="/post-1033-241#2403" class="info-item info-last-comment-time">
                            <time title="2026-04-29 08:25:40" datetime="2026-04-29T00:25:40.000Z">7h 32min ago</time>
                        </a>
                        <a href="/categories/daily" class="info-item post-category">日常</a>
                    </div>
                </div>
            </li>
        </ul>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let posts = try parser.parsePostList(html: html)

        let post = try #require(posts.first)
        #expect(post.id == "1033")
        #expect(post.isPinned)
        #expect(!post.isLocked)
        #expect(post.title.contains("服务器行业黑话大全"))
        #expect(post.authorName == "斯巴达")
        #expect(post.authorProfileURL?.path == "/space/1769")
        #expect(post.nodeName == "日常")
        #expect(post.replyCount == 2403)
        #expect(post.viewCount == 169842)
        #expect(post.lastActivityText == "7h 32min ago")
    }

    @Test func parsesPostListRequiredReadingLevelFromLockBadge() throws {
        let html = """
        <ul class="post-list">
            <li class="post-list-item">
                <div class="post-list-content">
                    <div role="heading" aria-level="3" class="post-title">
                        <a href="/post-754777-1" target="">溢价750收，改邮搬瓦工MEGABOX PRO，95段IP</a>
                        <span style="color: rgb(255 152 152); font-family: sans-serif;">
                            <svg class="iconpark-icon" style="vertical-align: baseline"><use href="#lock"></use></svg>3
                        </span>
                    </div>
                    <div class="post-info">
                        <span class="info-item info-author"><a href="/space/48568">Jams</a></span>
                        <span class="info-item info-views"><span title="257 views">257</span></span>
                        <span title="16 comments" class="info-item info-comments-count"><span title="17 comments">16</span></span>
                        <a href="/post-754777-2#16" class="info-item info-last-comment-time">
                            <time title="2026-06-02 09:01:48" datetime="2026-06-02T01:01:48.000Z">3s ago</time>
                        </a>
                        <a href="/categories/trade" class="info-item post-category">交易</a>
                    </div>
                </div>
            </li>
        </ul>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let post = try #require(try parser.parsePostList(html: html).first)

        #expect(post.id == "754777")
        #expect(post.title == "溢价750收，改邮搬瓦工MEGABOX PRO，95段IP")
        #expect(post.isLocked)
        #expect(post.requiredReadingLevel == 3)
        #expect(post.authorName == "Jams")
        #expect(post.nodeName == "交易")
        #expect(post.replyCount == 16)
        #expect(post.viewCount == 257)
        #expect(post.lastActivityText == "3s ago")
    }

    @Test func parsesRealPageOneFixture() throws {
        let html = try FixtureLoader.html(named: "page-1")
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let posts = try parser.parsePostList(html: html)

        let first = try #require(posts.first)
        #expect(posts.count > 20)
        #expect(first.id == "703692")
        #expect(first.title.contains("115非VIP账号海外上传速度如何"))
        #expect(first.authorName == "橘子海")
        #expect(first.nodeName == "日常")
        #expect(first.replyCount == 4)
        #expect(first.viewCount == 39)
        #expect(first.isLocked)
        #expect(first.requiredReadingLevel == 1)
        #expect(first.lastActivityText == "24s ago")
        #expect(first.avatarURL?.path == "/avatar/17843.png")

        let unlockedPost = try #require(posts.dropFirst().first)
        #expect(unlockedPost.id == "703691")
        #expect(unlockedPost.viewCount == 45)
        #expect(!unlockedPost.isLocked)
        #expect(unlockedPost.requiredReadingLevel == nil)

        let titles = Set(posts.map(\.title))
        #expect(!titles.contains("商家申请规则"))
        #expect(!titles.contains("Premium Provider"))
        #expect(!titles.contains("广告合作"))
        #expect(!posts.contains { $0.id == "6797" || $0.id == "6800" || $0.id == "361666" })
    }

    @Test func parsesPostDetailFixture() throws {
        let html = try FixtureLoader.html(named: "post-703863-1")
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-703863-1")!
        )

        #expect(detail.id == "703863")
        #expect(detail.title == "绿云抢鸡竞赛又要开始了，一波传家宝又要来袭")
        #expect(detail.authorName == "ipv4")
        #expect(detail.avatarURL?.path == "/avatar/34378.png")
        #expect(detail.authorProfileURL?.absoluteString == "https://www.nodeseek.com/space/34378#/general")
        #expect(detail.metadataText == "36min ago · 日常")
        #expect(detail.contentHTML.contains("cdn.nodeimage.com"))
        #expect(detail.contentHTML.contains("喊上你的五指小姐姐一起抢吧"))
        #expect(detail.comments.count == 10)
        #expect(detail.comments.first?.id == "9727591")
        #expect(detail.comments.first?.authorName == "ggbeng")
        #expect(detail.comments.first?.avatarURL?.path == "/avatar/24520.png")
        #expect(detail.comments.first?.authorProfileURL?.absoluteString == "https://www.nodeseek.com/space/24520#/general")
        #expect(detail.comments.first?.floorText == "#4")
        #expect(detail.comments.first?.createdAtText == "34min ago")
        #expect(detail.comments.first?.createdAtTitleText == "2026-04-27 15:58:51")
        #expect(detail.comments.first?.contentHTML.contains("CPU限制30%") == true)
        #expect(detail.isLastPage == false)
    }

    @Test func parsesLoginRequiredNoticeFromBodyLeftFallback() throws {
        let html = """
        <body class="bg1 light-layout">
            <header></header>
            <section id="nsk-frame">
                <div id="nsk-body" class="nsk-container">
                    <div id="nsk-body-left">
                        <div style="min-height:300px;display:flex;align-items:center;justify-content:center;font-size:2rem;">
                            <div style="line-height: 1.25;"> 本帖需要注册用户才能查看😭 </div>
                        </div>
                    </div>
                </div>
                <div id="search-panel-mount"></div>
            </section>
            <title>受限帖子 - NodeSeek</title>
        </body>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-704286-1")!
        )

        #expect(detail.id == "704286")
        #expect(detail.title == "受限帖子 - NodeSeek")
        #expect(detail.contentHTML == "本帖需要注册用户才能查看😭")
        #expect(detail.comments.isEmpty)
    }

    @Test func parsesReadingLevelRequiredNoticeFromBodyLeftFallback() throws {
        let html = """
        <html data-server-rendered="true">
        <head><title>NodeSeek</title></head>
        <body class="bg1 light-layout">
            <header></header>
            <section id="nsk-frame">
                <div id="nsk-body" class="nsk-container">
                    <div id="nsk-body-left">
                        <div style="min-height:300px;display:flex;align-items:center;justify-content:center;font-size:2rem;">
                            <div style="line-height: 1.25;"> 查看本帖需要Lv2，您的权限不足😑，请赚取🍗升级您的用户等级 </div>
                        </div>
                    </div>
                </div>
            </section>
        </body>
        </html>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-704286-1")!
        )

        #expect(detail.id == "704286")
        #expect(detail.title == "受限帖子")
        #expect(detail.isRestricted)
        #expect(detail.requiredReadingLevel == 2)
        #expect(detail.contentHTML == "查看本帖需要Lv2，您的权限不足😑，请赚取🍗升级您的用户等级")
        #expect(detail.comments.isEmpty)
    }

    @Test func parsesPrivatePostNoticeFromBodyLeftFallback() throws {
        let html = """
        <html data-server-rendered="true">
        <head><title>NodeSeek</title></head>
        <body class="bg1 light-layout">
            <section id="nsk-frame">
                <div id="nsk-body" class="nsk-container">
                    <div id="nsk-body-left">
                        <div style="min-height:300px;display:flex;align-items:center;justify-content:center;font-size:2rem;">
                            <div style="line-height: 1.25;">
                                本帖已经被用户设为私有，您没有阅读权限
                            </div>
                        </div>
                    </div>
                </div>
            </section>
        </body>
        </html>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-704286-1")!
        )

        #expect(detail.id == "704286")
        #expect(detail.title == "受限帖子")
        #expect(detail.isRestricted)
        #expect(detail.contentHTML == "本帖已经被用户设为私有，您没有阅读权限")
        #expect(detail.comments.isEmpty)
    }

    @Test(arguments: [
        ("404 Not Found😭", nil), ("请在 24 小时后重试", nil),
        ("403 权限不足，查看本帖需要 Lv. 2，您当前 Lv1", 2),
        ("您当前 Lv3，权限不足", nil), ("需要注册用户才能查看", nil)
    ] as [(String, Int?)])
    func onlyAnExplicitRequiredLevelProducesABadge(notice: String, level: Int?) throws {
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)
        let html = "<title>NodeSeek</title><div id='nsk-body'><div id='nsk-body-left'><p>\(notice)</p></div></div>"
        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-42-1")!)
        #expect(detail.requiredReadingLevel == level)
        #expect(detail.isRestricted)
        #expect(detail.visibleMarkdown == nil)
        #expect(detail.contentHTML == notice)
        if notice.hasPrefix("404") {
            #expect(detail.title == NSLocalizedString("帖子不存在", tableName: "DetailPrototype", comment: ""))
        }
    }

    @Test func ordinaryPostCanDiscuss404WithoutBecomingUnavailable() throws {
        let html = """
        <div id="nsk-body"><div id="nsk-body-left"><div class="nsk-post">
        <div class="post-title"><h1><a class="post-title-link">排查 404</a></h1></div>
        <div class="content-item"><article class="post-content"><p>404 Not Found😭</p></article></div>
        </div></div></div>
        """
        let url = URL(string: "https://www.nodeseek.com/post-42-1")!
        let detail = try KannaNodeSeekParser(baseURL: url).parsePostDetail(html: html, url: url)
        #expect(detail.title == "排查 404")
        #expect(!detail.isRestricted)
        #expect(detail.requiredReadingLevel == nil)
        #expect(detail.contentHTML.contains("404 Not Found"))
    }

    @Test func parsesUnknownNodeSeekEmptyStateNoticeFromBodyLeftFallback() throws {
        let html = """
        <html data-server-rendered="true">
        <head><title>NodeSeek</title></head>
        <body class="bg1 light-layout">
            <section id="nsk-frame">
                <div id="nsk-body" class="nsk-container">
                    <div id="nsk-left-panel-container">
                        <div class="nsk-panel category-list">所有版块</div>
                    </div>
                    <div id="nsk-body-left">
                        <div style="min-height:300px;display:flex;align-items:center;justify-content:center;font-size:2rem;">
                            <div style="line-height: 1.25;">帖子暂时无法查看，请稍后再试</div>
                        </div>
                    </div>
                    <div id="nsk-right-panel-container">
                        <div class="user-card">缭雾</div>
                    </div>
                </div>
            </section>
        </body>
        </html>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-704286-1")!
        )

        #expect(detail.id == "704286")
        #expect(detail.title == "受限帖子")
        #expect(detail.isRestricted)
        #expect(detail.contentHTML == "帖子暂时无法查看，请稍后再试")
        #expect(detail.comments.isEmpty)
    }

    @Test func parsesPostDetailTitleLinkBeforeRequiredReadingLevelBadge() throws {
        let html = """
        <div id="nsk-body" class="nsk-container">
            <div id="nsk-body-left">
                <div class="nsk-post-wrapper">
                    <div class="nsk-post">
                        <div class="post-title">
                            <h1>
                                <a href="/post-710379-1" class="post-title-link">闲置顶级亚太线路 成本价拼车 </a>
                                <span style="margin-left:5px;color: rgb(255 152 152);">
                                    <svg class="iconpark-icon" style="width: 14px;height: 14px;vertical-align: baseline;"></svg>
                                    <span style="font-size: 14px;font-family: sans-serif;"> 1 </span>
                                </span>
                            </h1>
                        </div>
                        <div class="content-item">
                            <a class="author-name" href="/space/1">mist</a>
                            <article class="post-content"><p>正文</p></article>
                        </div>
                    </div>
                </div>
            </div>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-710379-1")!
        )

        #expect(detail.title == "闲置顶级亚太线路 成本价拼车")
        #expect(detail.requiredReadingLevel == 1)
    }

    @Test(arguments: [true, false])
    func parsesPostDetailPaginationFromFixture(hasNextArrow: Bool) throws {
        let fixture = try FixtureLoader.html(named: "post-703863-1")
        let html = hasNextArrow ? fixture : fixture.replacingOccurrences(
            of: #"<a[^>]*class="pager-next"[^>]*>.*?</a>"#, with: "", options: .regularExpression
        )
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-703863-1")!
        )

        let pagination = try #require(detail.pagination)
        #expect(detail.page == 1)
        #expect(pagination.currentPage == 1)
        #expect(pagination.previousPage == nil)
        #expect(pagination.nextPage == 2)
        #expect(!detail.isLastPage)
        #expect(pagination.items.map(\.page) == [1, 2, 3, 4])
        #expect(pagination.items.first?.isCurrent == true)
        #expect(pagination.items.dropFirst().first?.isCurrent == false)
        #expect(pagination.items.dropFirst().first?.url?.path == "/post-703863-2")
    }

    @Test func parsesPostDetailLaterPageWithoutPostBody() throws {
        let html = """
        <div class="nsk-post-wrapper">
            <div class="nsk-post">
                <div class="post-title">
                    <h1><a href="/post-706714-1" class="post-title-link">一周内第五个龟壳到手，圣何塞区</a></h1>
                </div>
            </div>
            <div class="comment-container">
                <div class="nsk-pager post-top-pager">
                    <div role="navigation" aria-label="pagination">
                        <a href="/post-706714-1" rel="prev" class="pager-prev"><div class="triangle-left"></div></a>
                        <a href="/post-706714-1" aria-label="page1" class="pager-pos">1</a>
                        <span href="/post-706714-2" aria-label="page2" aria-current="page" class="pager-pos pager-cur">2</span>
                        <a href="/post-706714-3" aria-label="page3" class="pager-pos">3</a>
                        <a href="/post-706714-3" rel="next" class="pager-next"><div class="triangle-right"></div></a>
                    </div>
                </div>
                <ul class="comments">
                    <li data-comment-id="9765301" id="11" class="content-item">
                        <div class="nsk-content-meta-info">
                            <div class="avatar-wrapper"><a title="liuqin" href="/space/2077"><img src="/avatar/2077.png" alt="liuqin" class="avatar-normal"></a></div>
                            <div><div class="author-info"><a href="/space/2077" class="author-name">liuqin</a></div>
                            <div class="content-info"><span class="date-created"><time datetime="2026-04-29T07:36:40.000Z">1h 18min ago</time></span></div></div>
                            <div class="floor-link-wrapper"><a href="#11" class="floor-link">#11</a></div>
                        </div>
                        <article class="post-content"><p>有没搞错，5个龟壳，真离谱啊</p></article>
                    </li>
                </ul>
            </div>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-706714-2")!
        )

        #expect(detail.id == "706714")
        #expect(detail.title == "一周内第五个龟壳到手，圣何塞区")
        #expect(detail.page == 2)
        #expect(detail.contentHTML.isEmpty)
        #expect(detail.comments.count == 1)
        #expect(detail.comments.first?.authorName == "liuqin")
        let pagination = try #require(detail.pagination)
        #expect(pagination.currentPage == 2)
        #expect(pagination.previousPage == 1)
        #expect(pagination.nextPage == 3)
        #expect(pagination.items.map(\.page) == [1, 2, 3])
        #expect(pagination.items[1].isCurrent)
    }

    @Test func parsesPostDetailContentFromDivPostContentFallback() throws {
        let html = """
        <html>
        <head><title>测试详情</title></head>
        <body>
          <div class="nsk-post">
            <div class="content-item">
              <a class="author-name" href="/space/1">mist</a>
              <div class="post-content">
                <p>div 容器里的正文也要保留</p>
              </div>
            </div>
          </div>
        </body>
        </html>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-1-1")!
        )

        #expect(detail.contentHTML.contains("div 容器里的正文也要保留"))
    }

    @Test func parsesCommentsFromNonListCommentContainers() throws {
        let html = """
        <html>
        <head><title>测试详情</title></head>
        <body>
          <div class="nsk-post">
            <div class="content-item">
              <a class="author-name" href="/space/1">mist</a>
              <article class="post-content"><p>正文</p></article>
            </div>
          </div>
          <div class="comments">
            <div class="content-item" id="comment-1" data-comment-id="1">
              <a class="author-name" href="/space/2">alice</a>
              <article class="post-content"><p>非 ul/li 评论也要解析</p></article>
            </div>
          </div>
        </body>
        </html>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-1-1")!
        )

        #expect(detail.comments.count == 1)
        #expect(detail.comments.first?.contentHTML.contains("非 ul/li 评论也要解析") == true)
    }

    @Test func parsesHotCommentBadgeAndAuthorRoleBadges() throws {
        let html = """
        <div class="nsk-post-wrapper">
            <div class="nsk-post">
                <div class="post-title">
                    <h1><a href="/post-1-1" class="post-title-link">测试详情</a></h1>
                </div>
                <div id="0" data-comment-id="100" class="content-item">
                    <div class="author-info"><a href="/space/1" class="author-name">楼主</a></div>
                    <article class="post-content"><p>正文</p></article>
                </div>
            </div>
            <div class="comment-container">
                <ul class="comments">
                    <li data-comment-id="278265" id="326" class="content-item">
                        <div class="nsk-content-meta-info">
                            <div class="avatar-wrapper"></div>
                            <div>
                                <div class="author-info">
                                    <a href="/space/148" class="author-name">hostlocmjj</a>
                                    <span class="nsk-badge role-tag role-abandon">
                                        <span>已停用</span>
                                    </span>
                                </div>
                                <div class="content-info"></div>
                            </div>
                            <div class="floor-link-wrapper">
                                <div class="hot-badge">
                                    <a href="#326" class="floor-link">#326</a>
                                </div>
                            </div>
                        </div>
                        <article class="post-content"><p>热门评论</p></article>
                    </li>
                </ul>
            </div>
        </div>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(html: html, url: URL(string: "https://www.nodeseek.com/post-1-1")!)

        let comment = try #require(detail.comments.first)
        #expect(comment.floorText == "#326")
        #expect(comment.isHot)
        #expect(comment.authorBadgeTexts == ["已停用"])
    }

    @Test func parsesPosterBadgeFromCommentAuthorInfo() throws {
        let html = """
        <html>
        <head><title>测试详情</title></head>
        <body>
          <div class="nsk-post">
            <div class="content-item">
              <a class="author-name" href="/space/42974">大油桃</a>
              <article class="post-content"><p>正文</p></article>
            </div>
          </div>
          <ul class="comments">
            <li class="content-item" id="1" data-comment-id="100">
              <div class="author-info">
                <a href="/space/42974" class="author-name">大油桃</a>
                <span class="is-poster role-tag nsk-badge">楼主</span>
              </div>
              <div class="content-info">
                <span class="date-created">
                  <time title="2026-05-02 15:27:49" datetime="2026-05-02T07:27:49.000Z">1h 55min ago</time>
                </span>
              </div>
              <article class="post-content"><p>楼主回复</p></article>
            </li>
          </ul>
        </body>
        </html>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-1-1")!
        )

        let comment = try #require(detail.comments.first)
        #expect(comment.isPoster)
    }

    @Test func parsesAuthorProfileURLFromAvatarWrapperFallback() throws {
        let html = """
        <html>
        <head><title>测试详情</title></head>
        <body>
          <div class="nsk-post">
            <div class="content-item">
              <div class="avatar-wrapper"><a href="/space/1541"><img class="avatar-normal" src="/avatar/1541.png"></a></div>
              <a class="author-name">mist</a>
              <article class="post-content"><p>正文</p></article>
            </div>
          </div>
          <div class="comments">
            <div class="content-item" id="comment-1" data-comment-id="1">
              <div class="avatar-wrapper"><a href="/space/17851"><img class="avatar-normal" src="/avatar/17851.png"></a></div>
              <a class="author-name">luren</a>
              <article class="post-content"><p>评论</p></article>
            </div>
          </div>
        </body>
        </html>
        """
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-1-1")!
        )

        #expect(detail.authorProfileURL?.absoluteString == "https://www.nodeseek.com/space/1541#/general")
        #expect(detail.comments.first?.authorProfileURL?.absoluteString == "https://www.nodeseek.com/space/17851#/general")
    }

    @Test func parsesMagicTabsDetailFixtureWithANSIAndImageTabs() throws {
        let html = try FixtureLoader.html(named: "post-705039-1")
        let parser = KannaNodeSeekParser(baseURL: URL(string: "https://www.nodeseek.com")!)

        let detail = try parser.parsePostDetail(
            html: html,
            url: URL(string: "https://www.nodeseek.com/post-705039-1")!
        )

        #expect(detail.id == "705039")
        #expect(detail.contentHTML.contains("nsk-magic-tabs"))
        #expect(detail.contentHTML.contains("language-ansi"))
        #expect(detail.contentHTML.contains("https://i.111666.best/image/G9D5ncG5qndySgQtNwvFq4.webp"))
        #expect(detail.contentHTML.contains("https://i.111666.best/image/noEhdCSyuAeuREqqSWgdY5.webp"))
        #expect(detail.isLastPage)
    }

    @Test func parsesLastPageStateFromPagerNextLink() throws {
        let baseURL = URL(string: "https://www.nodeseek.com")!
        let parser = KannaNodeSeekParser(baseURL: baseURL)
        let htmlWithNext = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-1">标题</a></h1></div>
            <div class="content-item">
                <a class="author-name">作者</a>
                <article class="post-content"><p>正文</p></article>
            </div>
        </div>
        <div class="comment-container">
            <a href="/post-1-2" rel="next" class="pager-next"></a>
            <ul class="comments"></ul>
        </div>
        """
        let htmlWithoutNext = """
        <div class="nsk-post">
            <div class="post-title"><h1><a class="post-title-link" href="/post-1-2">标题</a></h1></div>
            <div class="content-item">
                <a class="author-name">作者</a>
                <article class="post-content"><p>正文</p></article>
            </div>
        </div>
        <div class="comment-container">
            <span class="pager-next" aria-disabled="true"></span>
            <ul class="comments"></ul>
        </div>
        """

        let firstPage = try parser.parsePostDetail(html: htmlWithNext, url: URL(string: "https://www.nodeseek.com/post-1-1")!)
        let lastPage = try parser.parsePostDetail(html: htmlWithoutNext, url: URL(string: "https://www.nodeseek.com/post-1-2")!)

        #expect(firstPage.isLastPage == false)
        #expect(lastPage.isLastPage)
    }
}
