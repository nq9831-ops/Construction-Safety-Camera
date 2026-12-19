import CSCore
import SwiftUI

/// 重大事故隐患判定表（853号令第17条）：勾选判定 + 条目维护合一的一张表单。
///
/// 法规原文「建质规〔2024〕5号」在当前环境下无法核实到可信来源，目录**从空列表开始**——
/// 用户按真实依据自行添加条目，`sourceNote` 默认写「待核对」提醒这一条还没有对过原文。
///
/// 勾中条目只做「建议按重大隐患管理」的提示，**不自动定性**；是否真的判定为重大隐患仍由
/// 人在本页点「确认判定为重大隐患」完成——与「程序不自动认定，由人确认」的既定分工一致。
struct MajorHazardCriteriaSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    let hazard: Hazard
    /// 确认后回调：把勾中的条目 id 集合交给调用方，调用方负责真正的状态流转与留痕写入。
    var onConfirm: (Set<String>) -> Void

    @State private var criteria: [MajorHazardCriterion] = []
    @State private var checkedIds: Set<String> = []
    @State private var showEditor = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("重大隐患不应由系统自动认定——下面的勾选只作参考提示，最终判定仍需你人工确认。")
                        .font(.footnote)
                        .foregroundStyle(CSToken.text2)
                }

                Section("判定表条目") {
                    if criteria.isEmpty {
                        Text("尚未添加判定条目。点右上角「维护条目」先按真实依据添加。")
                            .font(.footnote)
                            .foregroundStyle(CSToken.text2)
                    } else {
                        ForEach(criteria, id: \.id) { criterion in
                            criterionRow(criterion)
                        }
                    }
                }

                if !checkedIds.isEmpty {
                    Section {
                        Label(
                            "已勾选 \(checkedIds.count) 项，建议按重大隐患管理",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CSToken.amber)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        onConfirm(checkedIds)
                        dismiss()
                    } label: {
                        Text("确认判定为重大隐患")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityIdentifier("hazard.majorCriteria.confirm")
                }
            }
            .navigationTitle("重大隐患判定表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("维护条目") { showEditor = true }
                        .accessibilityIdentifier("hazard.majorCriteria.manage")
                }
            }
            .onAppear {
                criteria = env.majorHazardCriteria()
                checkedIds = Set(hazard.majorCriteriaChecked)
            }
            .sheet(isPresented: $showEditor, onDismiss: { criteria = env.majorHazardCriteria() }) {
                MajorHazardCriteriaEditor().environmentObject(env)
            }
        }
    }

    private func criterionRow(_ criterion: MajorHazardCriterion) -> some View {
        Button {
            toggle(criterion.id)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: checkedIds.contains(criterion.id) ? "checkmark.square.fill" : "square")
                    .font(.system(size: 17))
                    .foregroundStyle(checkedIds.contains(criterion.id) ? CSToken.accent : CSToken.text2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(criterion.text)
                        .font(.system(size: 14))
                        .foregroundStyle(CSToken.text)
                        .multilineTextAlignment(.leading)
                    Text("出处：\(criterion.sourceNote)")
                        .font(.system(size: 11))
                        .foregroundStyle(criterion.sourceNote == "待核对" ? CSToken.amber : CSToken.text2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hazard.majorCriteria.item.\(criterion.id)")
    }

    private func toggle(_ id: String) {
        if checkedIds.contains(id) {
            checkedIds.remove(id)
        } else {
            checkedIds.insert(id)
        }
    }
}

// MARK: - 判定条目维护

/// 判定表条目的增删改。目录从空开始，这里是用户唯一的录入入口（既可从判定流程里弹出，
/// 也可在设置页「工程与地点」分组单独进去先录好）。
struct MajorHazardCriteriaEditor: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var criteria: [MajorHazardCriterion] = []
    @State private var newText = ""
    @State private var newSourceNote = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("判定条目描述", text: $newText, axis: .vertical)
                        .accessibilityIdentifier("majorCriteria.newText")
                    TextField("出处（留空按「待核对」）", text: $newSourceNote)
                        .accessibilityIdentifier("majorCriteria.newSource")
                    Button("添加") {
                        if env.addMajorHazardCriterion(text: newText, sourceNote: newSourceNote) {
                            newText = ""
                            newSourceNote = ""
                            refresh()
                        }
                    }
                    .disabled(newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("majorCriteria.add")
                } header: {
                    Text("添加条目")
                } footer: {
                    Text("法规原文暂时无法核实，出处留空会标「待核对」；核实后请回这里把出处改成具体条款号。")
                }

                Section("已添加（\(criteria.count)）") {
                    if criteria.isEmpty {
                        Text("暂无条目")
                            .font(.footnote)
                            .foregroundStyle(CSToken.text2)
                    } else {
                        ForEach(criteria, id: \.id) { criterion in
                            row(criterion)
                        }
                        .onDelete(perform: delete)
                    }
                }
            }
            .navigationTitle("判定表维护")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("majorCriteria.done")
                }
            }
            .onAppear { refresh() }
        }
    }

    private func row(_ criterion: MajorHazardCriterion) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("条目描述", text: textBinding(criterion, \.text), axis: .vertical)
                .font(.system(size: 14))
            HStack(spacing: 6) {
                Text("出处：")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                TextField("待核对", text: textBinding(criterion, \.sourceNote))
                    .font(.system(size: 12))
            }
        }
        .padding(.vertical, 2)
    }

    private func textBinding(
        _ criterion: MajorHazardCriterion,
        _ keyPath: ReferenceWritableKeyPath<MajorHazardCriterion, String>
    ) -> Binding<String> {
        Binding(
            get: { criterion[keyPath: keyPath] },
            set: { newValue in
                criterion[keyPath: keyPath] = newValue
                env.save()
            }
        )
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            env.deleteMajorHazardCriterion(criteria[index])
        }
        refresh()
    }

    private func refresh() {
        criteria = env.majorHazardCriteria()
    }
}
