import UIKit

extension ProbeLatency.Level {
    // 浅色背景使用深金黄和深绿，保证小字号数值的对比度。
    var color: UIColor {
        switch self {
        case .normal: return UIColor(named: "ProbeLatencyGreen") ?? .systemGreen
        case .warning: return UIColor(named: "ProbeLatencyYellow") ?? .systemYellow
        case .critical: return UIColor(named: "ProbeLatencyRed") ?? .systemRed
        }
    }
}
