import Foundation

extension HotListEntry {
    var postURL: URL {
        URL(string: "/post-\(postID)-1", relativeTo: NodeSeekSite.baseURL)!.absoluteURL
    }

    var avatarURL: URL? {
        authorID.flatMap { URL(string: "/avatar/\($0).png", relativeTo: NodeSeekSite.baseURL)?.absoluteURL }
    }

    var authorProfileURL: URL? {
        authorID.flatMap { URL(string: "/space/\($0)", relativeTo: NodeSeekSite.baseURL)?.absoluteURL }
    }

    var categoryTitle: String? {
        categorySlug.flatMap { DiscussionCategory(rawValue: $0)?.title }
    }

    var postSummary: PostSummary {
        PostSummary(
            id: String(postID),
            title: title,
            url: postURL,
            authorName: authorName,
            nodeName: categoryTitle,
            replyCount: commentCount,
            viewCount: viewCount,
            lastActivityText: nil,
            avatarURL: avatarURL,
            authorProfileURL: authorProfileURL
        )
    }
}
