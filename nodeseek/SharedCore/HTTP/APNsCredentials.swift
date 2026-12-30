import Foundation

/// 与公开的 ns-apns 仓库使用同一套凭据，更换时两边要同步。
/// 推送必须知道 Device Token 才能送达，Token 由用户自己保管，因此凭据按设计公开。
nonisolated enum APNsCredentials {
    static let keyID = "54GN6CDZTS"
    static let teamID = "Z9K94479DQ"
    static let topic = "com.mistj.nodeseek"
    static let privateKey = """
    -----BEGIN PRIVATE KEY-----
    MIGTAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBHkwdwIBAQQgTq80Es2VXroBGa3e
    x0TOBaoJA800lKCXRl+KdSi263agCgYIKoZIzj0DAQehRANCAATRywWv5MyQyDE7
    NrgITPpe40Y+tyqzhuY2Py2pT09iiF1sRI2P7zYN0pHG15q1zXWvdp5b7ZOxqAh3
    M7R7/fZM
    -----END PRIVATE KEY-----
    """
}
