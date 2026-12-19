import Foundation
import SwiftData
import CSCore

/// 工程 / 地点 / 分包商台账的查询与增删。
///
/// 纯 SwiftData 操作 + `UserDefaults`（默认分包商），不持有状态；
/// `context.save()`、默认工程/地点联动（`profile.defaultProjectId`、`currentSiteId`）
/// 由调用方（`AppEnvironment`）负责——这样本类型可以脱离 `AppEnvironment` 单独测试。
///
/// `@MainActor`：内部读写 SwiftData 主上下文，必须留在主线程。
@MainActor
struct ProjectDirectory {
    init() {}

    // MARK: 工程

    func projects(in context: ModelContext) -> [Project] {
        let descriptor = FetchDescriptor<Project>(sortBy: [SortDescriptor(\.createdAt)])
        return (try? context.fetch(descriptor)) ?? []
    }

    func project(id: String?, in context: ModelContext) -> Project? {
        guard let id else { return nil }
        let descriptor = FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })
        return (try? context.fetch(descriptor))?.first
    }

    /// 新建工程。首个工程自动设为默认（`profile.defaultProjectId`）。
    @discardableResult
    func createProject(name: String, defaultingFor profile: UserProfile, in context: ModelContext) -> Project {
        let project = Project(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        context.insert(project)
        if profile.defaultProjectId == nil {
            profile.defaultProjectId = project.id
        }
        return project
    }

    /// 单纯删除工程实体。孤儿记录重新归属、默认工程/当前地点重置均由调用方处理
    /// （那部分要跨 `CaptureEditingFacade`/`@Published currentSiteId`，留在 `AppEnvironment`）。
    func delete(_ project: Project, in context: ModelContext) {
        context.delete(project)
    }

    // MARK: 地点

    func sites(of projectId: String, in context: ModelContext) -> [Site] {
        let descriptor = FetchDescriptor<Site>(
            predicate: #Predicate { $0.project?.id == projectId },
            sortBy: [SortDescriptor(\.name)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    func site(id: String?, in context: ModelContext) -> Site? {
        guard let id else { return nil }
        let descriptor = FetchDescriptor<Site>(predicate: #Predicate { $0.id == id })
        return (try? context.fetch(descriptor))?.first
    }

    @discardableResult
    func createSite(name: String, lat: Double, lng: Double, in project: Project, context: ModelContext) -> Site {
        let site = Site(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            lat: lat,
            lng: lng,
            project: project
        )
        context.insert(site)
        return site
    }

    func delete(_ site: Site, in context: ModelContext) {
        context.delete(site)
    }

    // MARK: 分包商与隐患闭环（批次 B）

    /// 某工程名下的分包商（在册在前、清退在后，供隐患派单选择）。
    func subcontractors(of projectId: String?, in context: ModelContext) -> [Subcontractor] {
        guard let projectId else { return [] }
        let descriptor = FetchDescriptor<Subcontractor>(
            predicate: #Predicate { $0.project?.id == projectId },
            sortBy: [SortDescriptor(\.name)]
        )
        let all = (try? context.fetch(descriptor)) ?? []
        return all.sorted { lhs, rhs in
            if lhs.status != rhs.status { return lhs.status == .onRecord }
            return lhs.name < rhs.name
        }
    }

    func subcontractor(id: String?, in context: ModelContext) -> Subcontractor? {
        guard let id else { return nil }
        var descriptor = FetchDescriptor<Subcontractor>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    /// 工程的默认责任分包商（界面选择状态，存 UserDefaults 不进库）。
    func defaultSubcontractorId(for projectId: String?) -> String? {
        guard let projectId else { return nil }
        return UserDefaults.standard.string(forKey: Self.defaultSubcontractorKey(projectId))
    }

    /// 设默认责任分包商（`nil` = 清除）。
    func setDefaultSubcontractorId(_ id: String?, for projectId: String?) {
        guard let projectId else { return }
        let key = Self.defaultSubcontractorKey(projectId)
        if let id {
            UserDefaults.standard.set(id, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private static func defaultSubcontractorKey(_ projectId: String) -> String {
        "cscamera.defaultSubcontractorId.\(projectId)"
    }
}
