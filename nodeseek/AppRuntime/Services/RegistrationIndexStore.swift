import UIKit

/// 缓存文件把 ETag 和原始响应绑在一起，不能用旧标签请求另一份索引。
private nonisolated struct RegistrationSnapshot: Sendable {
    private struct Cache: Codable {
        let data: Data
        let tag: String?
    }

    let index: RegistrationIndex
    let tag: String?

    static func restore(seed: URL?, file: URL?) -> Self? {
        let bundled = seed.flatMap { try? Data(contentsOf: $0) }.flatMap { try? RegistrationIndex(data: $0) }
        if let file, let data = try? Data(contentsOf: file), data.count <= 2 * RegistrationIndex.byteLimit,
           let cache = try? JSONDecoder().decode(Cache.self, from: data),
           let disk = try? RegistrationIndex(data: cache.data),
           disk.updatedAt <= Date().addingTimeInterval(300),
           bundled.map({ disk == $0 || disk.supersedes($0) }) ?? true {
            return Self(index: disk, tag: cache.tag)
        }
        return bundled.map { Self(index: $0, tag: nil) }
    }

    @concurrent
    static func update(_ current: Self?, file: URL?, loader: RegistrationIndexStore.Loader) async throws -> Self {
        var request = URLRequest(url: URL(string: "https://ns-ruling.mistj.dev/v1/registration-index")!)
        request.setValue(current?.tag, forHTTPHeaderField: "If-None-Match")
        request.httpShouldHandleCookies = false
        try Task.checkCancellation()
        let (data, response) = try await loader(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 304 {
            // 只有本次请求带了对应快照的标签，304 才能确认本地数据仍有效。
            guard let current, let tag = current.tag, !tag.isEmpty,
                  http.value(forHTTPHeaderField: "ETag").map({ $0 == tag }) ?? true else {
                throw URLError(.badServerResponse)
            }
            return current
        }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let index = try RegistrationIndex(data: data)
        guard index.updatedAt <= Date().addingTimeInterval(300),
              current.map({ index == $0.index || index.supersedes($0.index) }) ?? true else {
            throw URLError(.cannotParseResponse)
        }
        try Task.checkCancellation()
        let tag = http.value(forHTTPHeaderField: "ETag")
        // 存储空间不足等原因写不进缓存时，本次运行仍用新索引；旧缓存和旧标签保持成对。
        if let file, let cache = try? JSONEncoder().encode(Cache(data: data, tag: tag)) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? cache.write(to: file, options: .atomic)
        }
        return Self(index: index, tag: tag)
    }
}

@MainActor
final class RegistrationIndexStore: NSObject {
    typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    static let shared = RegistrationIndexStore()
    static let didChange = Notification.Name("RegistrationIndexStore.didChange")
    private static let enabledKey = "accountAge.enabled"
    private static let nextCheckKey = "accountAge.nextCheckAt"

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }

    private nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config)
    }()

    private let defaults: UserDefaults
    private let seed: URL?
    private let file: URL?
    private let loader: Loader
    private let now: () -> Date
    private var snapshot: RegistrationSnapshot?
    private var midnight: Timer?
    private(set) var refresh: Task<Void, Never>?
    private(set) var enabled: Bool
    var index: RegistrationIndex? { enabled ? snapshot?.index : nil }

    init(defaults: UserDefaults = .standard,
         seed: URL? = Bundle.main.url(forResource: "registration-index", withExtension: "json"),
         file: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("registration-index.cache"),
         now: @escaping () -> Date = Date.init,
         loader: Loader? = nil) {
        self.defaults = defaults
        self.seed = seed
        self.file = file
        self.now = now
        self.loader = loader ?? { try await RegistrationIndexStore.session.data(for: $0) }
        enabled = Self.isEnabled(in: defaults)
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(stopTimer),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
        if enabled {
            becameActive()
        } else {
            stopTimer()
            refresh?.cancel()
            refresh = nil
            notify()
        }
    }

    func becameActive() {
        guard enabled else { return }
        scheduleMidnight()
        notify()
        guard refresh == nil else { return }
        refresh = Task { [seed, file] in
            defer { if !Task.isCancelled { refresh = nil } }
            if snapshot == nil {
                let restored = await Task.detached(priority: .utility) {
                    RegistrationSnapshot.restore(seed: seed, file: file)
                }.value
                guard !Task.isCancelled else { return }
                snapshot = restored
                if restored != nil { notify() }
            }
            guard !Task.isCancelled else { return }
            if let deadline = defaults.object(forKey: Self.nextCheckKey) as? Date {
                let remaining = deadline.timeIntervalSince(now())
                if remaining > 0 && remaining <= 24 * 3600 { return }
            }
            do {
                let next = try await RegistrationSnapshot.update(snapshot, file: file, loader: loader)
                try Task.checkCancellation()
                defaults.set(now().addingTimeInterval(24 * 3600), forKey: Self.nextCheckKey)
                let changed = snapshot?.index.updatedAt != next.index.updatedAt
                snapshot = next
                if changed { notify() }
            } catch {
                // 关闭开关取消的旧任务不能影响重新开启后的下一次检查。
                guard !Task.isCancelled else { return }
                defaults.set(now().addingTimeInterval(3600), forKey: Self.nextCheckKey)
            }
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    @objc private func stopTimer() {
        midnight?.invalidate()
        midnight = nil
    }

    private func scheduleMidnight() {
        stopTimer()
        guard let next = RegistrationIndex.calendar.dateInterval(of: .day, for: Date())?.end else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.enabled, self.midnight != nil else { return }
                self.scheduleMidnight()
                self.notify()
            }
        }
        midnight = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}
