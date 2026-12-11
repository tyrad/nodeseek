import Foundation
import FirebaseCore
import FirebaseCrashlytics

/// SDK 自动保存崩溃并在后续启动时上传，不转发普通文件日志。
@MainActor
enum CrashReportService {
    static func configure() {
        // 单测宿主不启动采集，避免把测试故障混入正式报告。
        guard NSClassFromString("XCTestCase") == nil else { return }
        if FirebaseApp.app() == nil { FirebaseApp.configure() }
        _ = Crashlytics.crashlytics()
    }

    /// 仅记录不含用户身份的技术诊断字段，便于定位签名与 CloudKit 权限状态。
    static func setCloudSyncDiagnostics(enabled: Bool, status: String, hasEmbeddedProfile: Bool, environments: [String]) {
        guard NSClassFromString("XCTestCase") == nil, FirebaseApp.app() != nil else { return }
        let crashlytics = Crashlytics.crashlytics()
        crashlytics.setCustomValue(enabled, forKey: "cloud_sync_enabled")
        crashlytics.setCustomValue(status, forKey: "cloud_signing_status")
        crashlytics.setCustomValue(hasEmbeddedProfile, forKey: "cloud_has_embedded_profile")
        crashlytics.setCustomValue(environments.isEmpty ? "none" : environments.joined(separator: ","), forKey: "cloud_env_values")
    }
}
