@testable import nodeseek
import Testing
import UIKit

@MainActor
struct BottomToastTests {
    /// Tab 栏控制器放在外层导航栈里：进入详情时 Tab 栏离开窗口，提示不应失去竖直位置跑到顶部。
    @Test func toastStaysAtBottomAfterTabBarIsPushedAway() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let page = UIViewController()
        let tabBarController = UITabBarController()
        tabBarController.viewControllers = [page]
        let navigationController = UINavigationController(rootViewController: tabBarController)
        window.rootViewController = navigationController
        window.makeKeyAndVisible()
        window.layoutIfNeeded()

        let toast = BottomToast.show("正在标记已读…", style: .progress, in: page.view)
        window.layoutIfNeeded()
        let tabBarTop = tabBarController.tabBar.convert(tabBarController.tabBar.bounds, to: window).minY
        #expect(abs(toast.frame.maxY - (tabBarTop - 12)) < 1)

        navigationController.pushViewController(UIViewController(), animated: false)
        window.layoutIfNeeded()

        #expect(toast.superview === window)
        #expect(toast.frame.maxY > window.bounds.height / 2)
        #expect(toast.frame.maxY <= window.bounds.height - window.safeAreaInsets.bottom)
        window.isHidden = true
    }
}
