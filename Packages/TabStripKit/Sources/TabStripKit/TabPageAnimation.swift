import UIKit

/// 每次程序翻页独享一次等待。旧动画迟到的回调不能结束下一次转场。
@MainActor
final class TabPageAnimation {
    private weak var scroll: UIScrollView?
    private var completion: ((_ interrupted: Bool) -> Void)?

    init(scroll: UIScrollView, completion: @escaping (_ interrupted: Bool) -> Void) {
        self.scroll = scroll
        self.completion = completion
        // 页面移出窗口等情况下，UIKit 可能不再回调。超时只用于中止异常转场。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.interrupt()
        }
    }

    func pageDidFinish(_ finished: Bool) {
        guard completion != nil else { return }
        // UIPageViewController 有时会在底层滚动动画结束前报告成功。
        if #available(iOS 17.4, *), scroll?.isScrollAnimating == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
                self?.pageDidFinish(finished)
            }
            return
        }
        let resume = completion
        completion = nil
        resume?(!finished)
    }

    func interrupt() {
        guard let resume = completion else { return }
        // 停止滚动可能同步触发完成回调，先保证只收尾一次。
        completion = nil
        if #available(iOS 17.4, *), let scroll, scroll.isScrollAnimating {
            scroll.stopScrollingAndZooming()
        }
        resume(true)
    }
}
