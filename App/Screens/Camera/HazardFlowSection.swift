import CSCore
import SwiftData
import SwiftUI

/// 隐患流转的界面侧判定：哪些栏目进隐患闭环。
///
/// 语义钉死在 `hazard` / `rectify_before` 两个内置栏目 id（批次 A 迁移已锚定）；
/// 自定义栏目**不**触发流转（roadmap 批次 B：与语义钉死 id 对齐）。
enum HazardFlowUI {
    static func isFlowCategory(_ categoryId: String) -> Bool {
        categoryId == BuiltInCategory.hazard.rawValue
            || categoryId == BuiltInCategory.rectifyBefore.rawValue
    }
}

/// 确认页的隐患流转区：选 `hazard`/`rectify_before` 栏目时展开——
/// 选责任分包商（可设默认）+ 整改时限（默认 3 天可改）。
///
/// 只管收集两项输入；创建 `Hazard` 单据、编号、关系挂接都走
/// `HazardFlow.issue`（保存成功后由确认页调用），本区不碰库。
struct HazardFlowSection: View {
    @EnvironmentObject private var env: AppEnvironment

    /// 快门冻结的草稿（取 projectId 与拍摄时刻）。
    let draft: CaptureDraft
    @Binding var subcontractorId: String?
    @Binding var deadline: Date

    /// 该工程的分包商名录（在册/清退都列，清退的标注后缀；历史责任也要可选）。
    @Query private var subcontractors: [Subcontractor]

    init(
        draft: CaptureDraft,
        subcontractorId: Binding<String?>,
        deadline: Binding<Date>
    ) {
        self.draft = draft
        _subcontractorId = subcontractorId
        _deadline = deadline
        let projectId = draft.projectId
        _subcontractors = Query(
            filter: #Predicate<Subcontractor> { $0.project?.id == projectId },
            sort: [SortDescriptor(\Subcontractor.name)]
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.amber)
                Text("隐患流转")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                Text("保存即建单并自动编号")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                Spacer(minLength: 8)
                subcontractorMenu
            }
            deadlineRow
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("confirm.hazardFlow")
    }

    // MARK: 责任分包商

    private var selectedSubcontractor: Subcontractor? {
        subcontractors.first { $0.id == subcontractorId }
    }

    private var sortedSubcontractors: [Subcontractor] {
        subcontractors.sorted { lhs, rhs in
            if lhs.status != rhs.status { return lhs.status == .onRecord }
            return lhs.name < rhs.name
        }
    }

    private var isDefault: Bool {
        guard let subcontractorId else { return false }
        return env.defaultSubcontractorId(for: draft.projectId) == subcontractorId
    }

    private var subcontractorMenu: some View {
        Menu {
            Button {
                subcontractorId = nil
            } label: {
                Label(subcontractorId == nil ? "未指派" : "未指派（总包自查等）", systemImage: subcontractorId == nil ? "checkmark" : "circle.dashed")
            }
            ForEach(sortedSubcontractors) { item in
                Button {
                    subcontractorId = item.id
                } label: {
                    Label(
                        item.status == .onRecord ? item.name : "\(item.name)（已清退）",
                        systemImage: item.id == subcontractorId ? "checkmark" : "building.2"
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(selectedSubcontractor?.name ?? "选择分包商")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(minHeight: 32)
            .background(.black.opacity(0.35), in: Capsule())
        }
        .accessibilityIdentifier("confirm.hazard.subcontractor")
    }

    // MARK: 整改时限

    private var deadlineRow: some View {
        HStack(spacing: 8) {
            Text("整改时限")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            DatePicker(
                "",
                selection: $deadline,
                displayedComponents: [.date]
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            .tint(.white)
            .environment(\.colorScheme, .dark)
            .accessibilityIdentifier("confirm.hazard.deadline")
            Spacer(minLength: 8)
            ForEach([1, 3, 7], id: \.self) { days in
                quickChip(days)
            }
        }
    }

    /// 快捷时限：以拍摄时刻为基准第 N 天（与 `HazardFlow.defaultDeadline` 同口径）。
    private func quickChip(_ days: Int) -> some View {
        let chipDeadline = HazardFlow.defaultDeadline(from: draft.capturedAt, days: days, calendar: .current)
        let isSameDay = Calendar.current.isDate(chipDeadline, inSameDayAs: deadline)
        return Button {
            deadline = chipDeadline
        } label: {
            Text("\(days)天")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isSameDay ? .black : .white)
                .padding(.horizontal, 9)
                .frame(minHeight: 28)
                .background(
                    isSameDay ? AnyShapeStyle(Color.white) : AnyShapeStyle(.black.opacity(0.35)),
                    in: Capsule()
                )
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier("confirm.hazard.deadline\(days)")
    }
}
