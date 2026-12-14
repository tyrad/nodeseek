import UIKit

@MainActor
protocol TableStateBackgroundPresenting: AnyObject {
    var tableView: UITableView { get }
    var keyboardDismissCoordinator: KeyboardDismissCoordinator? { get }
}

extension TableStateBackgroundPresenting {
    func setStateBackground(_ background: UIView?) {
        if let old = tableView.backgroundView {
            keyboardDismissCoordinator?.unregister(old)
        }
        tableView.backgroundView = background
        if let background {
            keyboardDismissCoordinator?.register(background)
        }
    }
}
