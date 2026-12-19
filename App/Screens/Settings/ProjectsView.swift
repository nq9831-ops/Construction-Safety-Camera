import SwiftData
import SwiftUI
import CSCore

/// 工程与地点管理：工程列表（点按设为默认并进入地点列表）、新建、左滑删除。
///
/// 列表用 `@Query` 而不是 `env.projects()`：@Query 是活查询，新建/删除后
/// 列表立即刷新；裸 fetch 不会注册观察，界面会停在旧数据上。
struct ProjectsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Query(sort: [SortDescriptor(\Project.createdAt)]) private var projects: [Project]
    /// 全量地点表：各工程的地点数随新建/删除实时刷新。
    @Query(sort: [SortDescriptor(\Site.name)]) private var allSites: [Site]

    @State private var selectedProject: Project?
    @State private var newProjectName = ""
    @State private var showNewProject = false
    /// 待确认删除的工程（非 nil 时弹确认框）。
    @State private var pendingDelete: Project?

    var body: some View {
        List {
            // 合规配备入口（批次 C）：面积/合同价/分包人数 → 新办法应配 + 旧办法对比
            // + 安全总监判定（与工程规模档位联动）。
            Section {
                NavigationLink {
                    ComplianceCalculatorView()
                } label: {
                    SettingsRowLabel(color: CSToken.iconIndigo, symbol: "scalemass", title: "合规配备")
                }
                .accessibilityIdentifier("projects.compliance")
            }
            if projects.isEmpty {
                Section {
                    Text("暂无工程；点右上角「+」新建。")
                        .font(.footnote)
                        .foregroundStyle(CSToken.text2)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
            }
            Section {
                ForEach(projects) { project in
                    rowButton(project)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDelete = project
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(CSToken.bg.ignoresSafeArea())
        .navigationTitle("工程与地点")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    newProjectName = ""
                    showNewProject = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityIdentifier("settings.projects.add")
            }
        }
        .navigationDestination(item: $selectedProject) { project in
            SiteListView(project: project)
        }
        .alert("新建工程", isPresented: $showNewProject) {
            TextField("工程名称", text: $newProjectName)
            Button("创建") {
                let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                env.createProject(name: name)
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            "删除工程",
            isPresented: deleteDialogPresented,
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { project in
            Button("删除「\(project.name)」", role: .destructive) {
                env.deleteProject(project)
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { project in
            Text("「\(project.name)」下的地点将一并删除，挂在其下的记录改为未归档。")
        }
    }

    // MARK: 行

    private func rowButton(_ project: Project) -> some View {
        Button {
            // 点按即设为默认并进入地点列表；已是默认时不再重置当前地点。
            if env.profile().defaultProjectId != project.id {
                env.selectProject(project.id)
            }
            selectedProject = project
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(project.name)
                        .foregroundStyle(CSToken.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Text("\(siteCount(project)) 个地点")
                        .font(.footnote)
                        .foregroundStyle(CSToken.text2)
                }
                Spacer(minLength: 8)
                if env.profile().defaultProjectId == project.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(CSToken.accent)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.text2.opacity(0.6))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
    }

    private func siteCount(_ project: Project) -> Int {
        allSites.filter { $0.project?.id == project.id }.count
    }

    private var deleteDialogPresented: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }
}

// MARK: - 地点列表

/// 某个工程的地点列表：新建（尽力取当前定位，拿不到落 0,0）与左滑删除。
struct SiteListView: View {
    @EnvironmentObject private var env: AppEnvironment
    let project: Project

    @Query private var sites: [Site]
    @State private var newSiteName = ""
    @State private var showNewSite = false
    @State private var isLocating = false

    init(project: Project) {
        self.project = project
        // @Query 的谓词在 init 里按工程 id 固化，进入页面即只查该工程的地点。
        let projectId = project.id
        _sites = Query(
            filter: #Predicate<Site> { $0.project?.id == projectId },
            sort: [SortDescriptor(\Site.name)]
        )
    }

    var body: some View {
        List {
            if sites.isEmpty {
                Section {
                    Text("暂无地点；点右上角「+」新建。")
                        .font(.footnote)
                        .foregroundStyle(CSToken.text2)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
            }
            Section {
                ForEach(sites) { site in
                    row(site)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                env.deleteSite(site)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(CSToken.bg.ignoresSafeArea())
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    newSiteName = ""
                    showNewSite = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityIdentifier("settings.sites.add")
            }
        }
        .alert("新建地点", isPresented: $showNewSite) {
            TextField("地点名称", text: $newSiteName)
            Button("创建") { createSite() }
            Button("取消", role: .cancel) {}
        }
        .overlay(alignment: .bottom) {
            if isLocating {
                Label("正在获取定位…", systemImage: "location")
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
                    .padding(.bottom, 12)
            }
        }
    }

    // MARK: 行

    private func row(_ site: Site) -> some View {
        HStack(spacing: 12) {
            Text(site.name)
                .foregroundStyle(CSToken.text)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if env.profile().defaultProjectId == project.id,
               env.currentSiteId == site.id {
                Text("当前")
                    .font(.caption)
                    .foregroundStyle(CSToken.accent)
            }
        }
        .contentShape(Rectangle())
    }

    // MARK: 新建

    @MainActor
    private func createSite() {
        let name = newSiteName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        isLocating = true
        Task { @MainActor in
            // 坐标尽力而为：2 秒内拿不到定位就落 0,0（如实表示「未定位」，
            // 水印层会显示「定位不可用」，绝不编造位置）。
            let fix = await LocationProvider.shared.current(timeout: 2)
            env.createSite(name: name, lat: fix?.lat ?? 0, lng: fix?.lng ?? 0, in: project)
            isLocating = false
        }
    }
}
