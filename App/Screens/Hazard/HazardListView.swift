import CSCore
import SwiftData
import SwiftUI

// MARK: - 状态的界面映射（列表/详情共用）

enum HazardStatusUI {

    /// 状态徽标文案。
    static func label(_ status: HazardStatus) -> String {
        switch status {
        case .open: "未整改"
        case .pendingReview: "待复查"
        case .closed: "已闭环"
        case .overdue: "超期"
        case .major: "重大"
        }
    }

    /// 徽标颜色。未整改琥珀、待复查蓝、闭环绿、超期红、重大紫。
    static func color(_ status: HazardStatus) -> Color {
        switch status {
        case .open: CSToken.amber
        case .pendingReview: CSToken.accent
        case .closed: CSToken.success
        case .overdue: CSToken.danger
        case .major: CSToken.iconPurple
        }
    }

    /// 「已超时限但状态还挂在未整改/待复查」的开窗超期：列表红标与筛选都看这里。
    static func isOverdueNow(_ hazard: Hazard, now: Date = .now) -> Bool {
        guard hazard.status == .open || hazard.status == .pendingReview else { return false }
        return hazard.isOverdue(now: now)
    }

    /// 时限的展示文案：「限于 12-21」；无限期「不限期」。
    static func deadlineText(_ deadline: Date?) -> String {
        guard let deadline else { return "不限期" }
        return "限于 \(CSFormat.monthDay(deadline))"
    }
}

// MARK: - 隐患台账

/// 隐患台账：图库工具栏入口 → 状态筛选 → 单据列表 → 详情（闭环操作）。
struct HazardListView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [SortDescriptor(\Hazard.createdAt, order: .reverse)])
    private var hazards: [Hazard]

    /// 状态筛选。
    private enum Filter: String, CaseIterable, Identifiable {
        case all, open, pendingReview, closed, overdue

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "全部"
            case .open: HazardStatusUI.label(.open)
            case .pendingReview: HazardStatusUI.label(.pendingReview)
            case .closed: HazardStatusUI.label(.closed)
            case .overdue: HazardStatusUI.label(.overdue)
            }
        }
    }

    @State private var filter: Filter = .all
    @State private var showLookback = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                filterBar
                if filtered.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(filtered, id: \.id) { hazard in
                            NavigationLink(value: hazard.id) {
                                row(hazard)
                            }
                            .listRowBackground(CSToken.panel)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("隐患台账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showLookback = true
                    } label: {
                        Label("倒查统计", systemImage: "chart.bar.doc.horizontal")
                    }
                    .accessibilityIdentifier("hazard.list.lookback")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("hazard.list.done")
                }
            }
            .sheet(isPresented: $showLookback) { MajorHazardLookbackView().environmentObject(env) }
            .navigationDestination(for: String.self) { hazardId in
                if let hazard = env.hazard(id: hazardId) {
                    HazardDetailView(hazard: hazard)
                }
            }
            .onAppear {
                // 台账入口是提醒排期的兜底同步点：时限改了、补改了、闭环了都重排。
                HazardReminderScheduler.shared.syncAll(hazards)
            }
        }
    }

    // MARK: 筛选

    private var filtered: [Hazard] {
        switch filter {
        case .all: return hazards
        case .open: return hazards.filter { $0.status == .open }
        case .pendingReview: return hazards.filter { $0.status == .pendingReview }
        case .closed: return hazards.filter { $0.status == .closed }
        case .overdue: return hazards.filter { HazardStatusUI.isOverdueNow($0) || $0.status == .overdue }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(Filter.allCases) { item in
                    let count = count(for: item)
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { filter = item }
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.title)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                            }
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(filter == item ? Color.white.opacity(0.95) : CSToken.text2)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .background(
                            filter == item
                                ? AnyShapeStyle(filter == .overdue ? CSToken.danger : CSToken.accent)
                                : AnyShapeStyle(CSToken.panel2),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.pressScale)
                    .accessibilityIdentifier("hazard.filter.\(item.rawValue)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    /// 各筛选的计数（不受当前筛选影响，跟图库 chips 同思路）。
    private func count(for item: Filter) -> Int {
        switch item {
        case .all: hazards.count
        case .open: hazards.filter { $0.status == .open }.count
        case .pendingReview: hazards.filter { $0.status == .pendingReview }.count
        case .closed: hazards.filter { $0.status == .closed }.count
        case .overdue: hazards.filter { HazardStatusUI.isOverdueNow($0) || $0.status == .overdue }.count
        }
    }

    private var emptyState: some View {
        ContentUnavailableView(
            filter == .all ? "还没有隐患单" : "该状态下暂无单据",
            systemImage: "checkmark.seal",
            description: Text(filter == .all ? "拍摄时选「隐患记录」或「整改前」栏目即可发起" : "")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 行

    private func row(_ hazard: Hazard) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(hazard.number)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(HazardStatusUI.isOverdueNow(hazard) ? CSToken.danger : CSToken.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                statusBadge(hazard)
                if hazard.isPlacardSupervised {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(CSToken.danger)
                        .accessibilityLabel("挂牌督办")
                }
                Spacer(minLength: 4)
            }
            Text(hazard.content)
                .font(.system(size: 13))
                .foregroundStyle(CSToken.text.opacity(0.9))
                .lineLimit(2)
            HStack(spacing: 10) {
                Label(hazard.subcontractor?.name ?? "未指派", systemImage: "building.2")
                Label(HazardStatusUI.deadlineText(hazard.deadline), systemImage: "clock")
                if let location = hazard.location, !location.isEmpty {
                    Label(location, systemImage: "mappin.and.ellipse")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(CSToken.text2)
            .lineLimit(1)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityIdentifier("hazard.row.\(hazard.id)")
    }

    @ViewBuilder
    private func statusBadge(_ hazard: Hazard) -> some View {
        let color = HazardStatusUI.isOverdueNow(hazard) ? CSToken.danger : HazardStatusUI.color(hazard.status)
        Text(HazardStatusUI.isOverdueNow(hazard) ? "超期" : HazardStatusUI.label(hazard.status))
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}
