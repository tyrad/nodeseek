import AppIntents
import Foundation
import WidgetKit

// MARK: - 选探针

/// 长按编辑小组件时可选的探针。
struct ProbeScopeEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "探针"
    static let defaultQuery = ProbeScopeQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct ProbeScopeQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [ProbeScopeEntity] {
        await Self.all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ProbeScopeEntity] {
        await Self.all()
    }

    @MainActor
    private static func all() -> [ProbeScopeEntity] {
        ProbeWidgetSource.store.instances.map { ProbeScopeEntity(id: $0.id, name: $0.name) }
    }
}

struct ProbeScopeIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "选择探针"
    static let description = IntentDescription("不选时显示全部探针。")

    @Parameter(title: "探针")
    var probe: ProbeScopeEntity?

    @Parameter(title: "延迟监测", optionsProvider: ProbePanelTaskOptions())
    var latency: ProbeTaskEntity?

    // 两个小号总览也使用这个 Intent，仅中号「需要关注」提供线路选择。
    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .equalTo, .systemMedium) {
            Summary {
                \.$probe
                \.$latency
            }
        } otherwise: {
            Summary { \.$probe }
        }
    }
}

// MARK: - 选服务器

/// 长按编辑单台小组件时可选的服务器，来自 App 最近一次的缓存。
struct ProbeServerEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "服务器"
    static let defaultQuery = ProbeServerQuery()

    /// 形如 “探针 UUID/节点 ID”，与列表条目的 id 一致。
    let id: String
    let name: String
    let probeName: String
    let flag: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\([flag, name].compactMap { $0 }.joined(separator: " "))", subtitle: "\(probeName)")
    }

    var instanceID: UUID? { ProbeWidgetLink(entryID: id)?.instanceID }
}

struct ProbeServerQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ProbeServerEntity] {
        await Self.all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ProbeServerEntity] {
        let keyword = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = await Self.all()
        guard !keyword.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(keyword) || $0.probeName.localizedCaseInsensitiveContains(keyword) }
    }

    func suggestedEntities() async throws -> [ProbeServerEntity] {
        await Self.all()
    }

    @MainActor
    private static func all() -> [ProbeServerEntity] {
        let store = ProbeWidgetSource.store
        return store.instances.flatMap { instance -> [ProbeServerEntity] in
            guard instance.nezhaFailure == nil, let snapshot = store.snapshot(for: instance.id) else { return [] }
            return ProbeListEntry.entries(instance: instance, snapshot: snapshot, isStale: true).map {
                ProbeServerEntity(id: $0.id, name: $0.displayName, probeName: instance.name, flag: $0.flag)
            }
        }
    }
}

struct ProbeServerIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "选择服务器"
    static let description = IntentDescription("不选时显示第一台服务器。")

    @Parameter(title: "服务器")
    var server: ProbeServerEntity?

    @Parameter(title: "延迟监测", optionsProvider: ProbeServerTaskOptions())
    var latency: ProbeTaskEntity?

    static var parameterSummary: some ParameterSummary {
        When(\.$server, .hasAnyValue) {
            Summary {
                \.$server
                \.$latency
            }
        } otherwise: {
            Summary { \.$server }
        }
    }
}

// MARK: - 选延迟监测任务

struct ProbeTaskEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "延迟监测"
    static let defaultQuery = ProbeTaskQuery()
    static let disabled = ProbeTaskEntity(task: nil)

    let task: ProbeWidgetTask?
    var id: String { task?.id ?? "none" }

    var displayRepresentation: DisplayRepresentation {
        guard let task else { return DisplayRepresentation(title: "不显示") }
        let subtitle = [task.instanceName, task.type].compactMap { $0 }.joined(separator: " · ")
        return DisplayRepresentation(title: "\(task.name)", subtitle: "\(subtitle)")
    }
}

struct ProbeTaskQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ProbeTaskEntity] {
        // WidgetKit 恢复已有选择时不一定提供其他参数，按完整 ID 解析。
        await Self.options(scopes: [.panel, .server]).filter { identifiers.contains($0.id) }
    }

    enum Scope { case panel, server }

    @MainActor
    static func options(scopes: [Scope], instanceID: UUID? = nil, serverID: String? = nil) -> [ProbeTaskEntity] {
        let store = ProbeWidgetSource.store
        var options = [ProbeTaskEntity.disabled]
        for instance in store.instances where ["komari", "cfsm", "nezha"].contains(instance.adapterID) && instance.nezhaFailure == nil {
            if let instanceID, instanceID != instance.id { continue }
            guard let snapshot = store.snapshot(for: instance.id) else { continue }
            let entries = ProbeListEntry.entries(instance: instance, snapshot: snapshot, isStale: true)
                .filter { serverID == nil || $0.id == serverID }
            for scope in scopes {
                options += ProbeWidgetTask.options(in: entries, perServer: scope == .server, catalog: snapshot.pingTasks, nezha: snapshot.nezhaCatalog)
                    .map(ProbeTaskEntity.init)
            }
        }
        return options
    }
}

struct ProbePanelTaskOptions: DynamicOptionsProvider {
    @IntentParameterDependency<ProbeScopeIntent>(\.$probe)
    var intent

    func results() async throws -> [ProbeTaskEntity] {
        await ProbeTaskQuery.options(scopes: [.panel], instanceID: intent?.probe.id)
    }
}

struct ProbeServerTaskOptions: DynamicOptionsProvider {
    @IntentParameterDependency<ProbeServerIntent>(\.$server)
    var intent

    func results() async throws -> [ProbeTaskEntity] {
        guard let server = intent?.server else { return [.disabled] }
        return await ProbeTaskQuery.options(scopes: [.server], instanceID: server.instanceID, serverID: server.id)
    }
}
