import UIKit

enum DirectMessageRouter {
    static func open(
        peerID: Int,
        name: String?,
        from source: UIViewController,
        identity: DirectMessageIdentity? = nil,
        accountStore: CurrentAccountStore = .shared,
        notifications: NodeSeekNotificationClientProtocol? = nil,
        client: DirectMessageLoading? = nil
    ) {
        guard peerID > 0, !AccountSwitchCoordinator.shared.isTransitioning,
              let navigationController = activeNavigation(from: source) else {
            AppLog.warning(.service, "私信会话未打开 peer=\(peerID), switching=\(AccountSwitchCoordinator.shared.isTransitioning), hasNavigation=\(source.navigationController != nil)")
            return
        }
        AppLog.info(.service, "打开私信会话 peer=\(peerID)")
        let conversation = DirectMessageViewController(peerID: peerID, name: name, identity: identity,
                                                       accountStore: accountStore, client: client, notifications: notifications)
        if let previous = navigationController.topViewController {
            conversation.configureBackButton(from: previous)
        }
        navigationController.pushViewController(conversation, animated: true)
    }

    static func activeNavigation(from source: UIViewController) -> UINavigationController? {
        guard let navigation = source.navigationController, let top = navigation.topViewController else { return nil }
        var controller = source
        while controller !== top {
            guard let parent = controller.parent else { return nil }
            // 多 Tab 布局把选中的页面嵌在栈顶控制器里。
            if let tabs = parent as? UITabBarController, tabs.selectedViewController !== controller { return nil }
            controller = parent
        }
        return navigation
    }
}
