#if DEBUG
import UIKit

/// 复现末楼图片点击时，刷新和重新进入都使用同一份楼层数据。
final class FiveFloorImageDebugInteractor: PostDetailInteractor {
    static func makeViewController() -> UIViewController {
        let interactor = FiveFloorImageDebugInteractor()
        let router = PostDetailRouter()
        let presenter = PostDetailPresenter(interactor: interactor, router: router)
        let view = PostDetailViewController(presenter: presenter, sourcePostURL: NodeSeekSite.postURL(id: "1105281", page: 1))
        interactor.presenter = presenter
        presenter.setView(view)
        router.viewController = view
        return view
    }

    override func loadPostDetail(page: Int) {
        presenter?.didLoadPostDetail(PostDetailResponse(detail: Self.snapshot))
    }

    private static let snapshot = PostDetail(
        id: "1105281",
        title: "小豆免费10t容量",
        authorName: "linek",
        avatarURL: URL(string: "https://www.nodeseek.com/avatar/59852.png"),
        authorProfileURL: URL(string: "https://www.nodeseek.com/space/59852"),
        metadataText: "16min ago · 日常",
        contentHTML: #"<p><img src="https://cdn.nodeimage.com/i/OEA1BnaNkcEZaThqlBzMy89qPrX7wC3G.webp" alt="OEA1BnaNkcEZaThqlBzMy89qPrX7wC3G.webp">可以用openlist挂载出来使用，但是貌似半个小时不用它就会自动关闭容器，有没有大佬能研究出来保活的？ <img class="sticker" src="/static/image/sticker/xhj/001.png" loading="lazy" alt="xhj001"></p>"#,
        visibleMarkdown: "![OEA1BnaNkcEZaThqlBzMy89qPrX7wC3G.webp](https://cdn.nodeimage.com/i/OEA1BnaNkcEZaThqlBzMy89qPrX7wC3G.webp)可以用openlist挂载出来使用，但是貌似半个小时不用它就会自动关闭容器，有没有大佬能研究出来保活的？ :xhj001:",
        likeCount: 0, chickenLegCount: 0, opposeCount: 0, favoriteCount: 0,
        comments: [
            comment(
                floor: 1, id: "14717523", author: "Hoo9527", uid: 37571, time: "15min ago",
                html: #"<p>求邀请</p>"#,
                markdown: "求邀请"
            ),
            comment(
                floor: 2, id: "14717552", author: "linek", uid: 59852, time: "14min ago",
                html: #"<p><a href="/member?t=Hoo9527">@Hoo9527</a> <a href="/post-1105281-1#1">#1</a> 邀请码不是论坛里面随便找一个都可以用吗？</p>"#,
                markdown: "@Hoo9527 [#1](https://www.nodeseek.com/post-1105281-1#1) 邀请码不是论坛里面随便找一个都可以用吗？"
            ),
            comment(
                floor: 3, id: "14717582", author: "bocai-33-", uid: 16514, time: "14min ago",
                html: #"<p>这是啥盘</p>"#,
                markdown: "这是啥盘"
            ),
            comment(
                floor: 4, id: "14717599", author: "Hoo9527", uid: 37571, time: "13min ago",
                html: #"<p><a href="/member?t=linek">@linek</a> <a href="/post-1105281-1#2">#2</a> 是嘛 我找找看</p>"#,
                markdown: "@linek [#2](/post-1105281-1#2) 是嘛 我找找看"
            ),
            comment(
                floor: 5, id: "14717749", author: "linek", uid: 59852, time: "8min ago",
                html: #"<p><a href="/member?t=bocai-33-">@bocai-33-</a> <a href="/post-1105281-1#3">#3</a> 小豆会给分配一个容器，容器里面有一个目录下是这个10T的一个存储空间<br> <img src="https://cdn.nodeimage.com/i/2i3Yq4CGin2FcMq0rWTrMRjy4KdLGZf1.webp" alt="2i3Yq4CGin2FcMq0rWTrMRjy4KdLGZf1.webp"></p>"#,
                markdown: "@bocai-33- [#3](https://www.nodeseek.com/post-1105281-1#3) 小豆会给分配一个容器，容器里面有一个目录下是这个10T的一个存储空间\n![2i3Yq4CGin2FcMq0rWTrMRjy4KdLGZf1.webp](https://cdn.nodeimage.com/i/2i3Yq4CGin2FcMq0rWTrMRjy4KdLGZf1.webp)"
            )
        ],
        totalPages: 1
    )

    private static func comment(floor: Int, id: String, author: String, uid: Int, time: String,
                                html: String, markdown: String) -> Comment {
        Comment(
            id: id, anchorID: String(floor), authorName: author, isPoster: uid == 59852,
            avatarURL: URL(string: "https://www.nodeseek.com/avatar/\(uid).png"),
            authorProfileURL: URL(string: "https://www.nodeseek.com/space/\(uid)"),
            floorText: "#\(floor)", createdAtText: time, contentHTML: html,
            likeCount: 0, chickenLegCount: 0, opposeCount: 0,
            markdown: markdown, hasVisibleMarkdown: true
        )
    }
}
#endif
