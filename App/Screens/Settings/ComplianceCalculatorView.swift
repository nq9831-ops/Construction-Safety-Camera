import CSCore
import SwiftData
import SwiftUI

// MARK: - 合规配备计算器

/// 双标准专职安全员配备计算器（建质规〔2025〕3号现行口径为默认，91号文对比）。
///
/// 输入面积/合同价/分包人数等 → 新办法应配数 + 旧办法对比 + 安全总监判定；
/// 判定与 `ProjectScale` 联动：触线即建议把工程档位提到「大型」。
/// 口径全部在 CSCore `StaffingCalculator`（纯函数、带条文号注释），本页只收输入画结果。
struct ComplianceCalculatorView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Query(sort: [SortDescriptor(\Project.createdAt)]) private var projects: [Project]

    // MARK: 输入状态

    @State private var projectId: String?
    @State private var areaText = ""
    @State private var priceWanText = ""   // 合同价按「万元」输入（现场习惯）
    @State private var subcontractorWorkersText = ""
    @State private var peakWorkersText = ""
    @State private var gradeChoice: GradeChoice = .none
    @State private var hasCrane = false

    /// 企业资质口径的界面选项（none = 不按企业口径算）。
    private enum GradeChoice: String, CaseIterable, Identifiable {
        case none, special, first, secondOrBelow, labor
        var id: String { rawValue }

        var title: String {
            switch self {
            case .none: "不计算企业档"
            case .special: "总承包特级"
            case .first: "总承包一级"
            case .secondOrBelow: "总承包二级及以下"
            case .labor: "劳务分包企业"
            }
        }
    }

    // MARK: 派生

    private var input: StaffingInput {
        var value = StaffingInput(
            hasCraneMachinery: hasCrane,
            subcontractorWorkerCount: Int(subcontractorWorkersText) ?? 0
        )
        if let area = Double(areaText), area > 0 { value.buildingAreaSqm = area }
        if let wan = Double(priceWanText), wan > 0 { value.contractPriceYuan = wan * 10_000 }
        if let peak = Int(peakWorkersText), peak > 0 { value.peakWorkers = peak }
        switch gradeChoice {
        case .none:
            break
        case .labor:
            value.isLaborSubcontractor = true
        case .special:
            value.contractorGrade = .special
        case .first:
            value.contractorGrade = .first
        case .secondOrBelow:
            value.contractorGrade = .secondOrBelow
        }
        return value
    }

    private var newAssessment: StaffingAssessment {
        StaffingCalculator.assess(input, standard: .rule2025No3)
    }

    private var oldAssessment: StaffingAssessment {
        StaffingCalculator.assess(input, standard: .rule2008No91)
    }

    private var selectedProject: Project? {
        projects.first { $0.id == projectId } ?? env.currentProject
    }

    var body: some View {
        List {
            inputSection
            newResultSection
            oldResultSection
            scaleSection
            footnoteSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(CSToken.bg.ignoresSafeArea())
        .navigationTitle("合规配备")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if projectId == nil {
                projectId = env.profile().defaultProjectId ?? projects.first?.id
            }
        }
    }

    // MARK: 输入

    private var inputSection: some View {
        Section("工程与规模输入") {
            Picker("工程", selection: $projectId) {
                Text("（默认工程）").tag(String?.none)
                ForEach(projects) { project in
                    Text(project.name).tag(String?.some(project.id))
                }
            }
            numberField("建筑面积（㎡）", text: $areaText, placeholder: "如 35000")
            numberField("合同价（万元）", text: $priceWanText, placeholder: "如 8000")
            numberField("分包施工人数", text: $subcontractorWorkersText, placeholder: "如 120")
            numberField("现场峰值人数", text: $peakWorkersText, placeholder: "安全总监判据，如 600")
            Picker("企业资质", selection: $gradeChoice) {
                ForEach(GradeChoice.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            Toggle(isOn: $hasCrane) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("有起重机械作业")
                    Text("现行办法要求企业另配 1 名机械类专职安全员")
                        .font(.footnote)
                        .foregroundStyle(CSToken.text2)
                }
            }
        }
    }

    private func numberField(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            TextField(placeholder, text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(CSToken.text)
                .frame(width: 140)
        }
    }

    // MARK: 结果（新办法，现行）

    private var newResultSection: some View {
        Section {
            resultRows(newAssessment)
        } header: {
            Text("现行 · 建质规〔2025〕3号（2026-03-26 已生效）")
        }
    }

    // MARK: 结果（旧办法对比）

    private var oldResultSection: some View {
        Section {
            resultRows(oldAssessment)
        } header: {
            Text("对比 · 建质〔2008〕91号（已废止）")
        } footer: {
            Text("旧办法仅作对比查询；同一输入下新办法普遍更严（加配递增、机械类 +1、分包配比、安全总监）。")
        }
    }

    @ViewBuilder
    private func resultRows(_ assessment: StaffingAssessment) -> some View {
        HStack {
            Text("项目专职（面积口径）")
            Spacer()
            Text(officersText(assessment.projectOfficersByArea))
                .foregroundStyle(CSToken.text2)
                .monospacedDigit()
        }
        HStack {
            Text("项目专职（合同价口径）")
            Spacer()
            Text(officersText(assessment.projectOfficersByContractPrice))
                .foregroundStyle(CSToken.text2)
                .monospacedDigit()
        }
        HStack {
            Text("项目专职应配（取大）")
            Spacer()
            Text(officersText(assessment.projectOfficers))
                .font(.system(.body, weight: .bold))
                .foregroundStyle(CSToken.accent)
                .monospacedDigit()
        }
        HStack {
            Text("企业机构专职")
            Spacer()
            Text(officersText(assessment.enterpriseOfficers))
                .foregroundStyle(CSToken.text2)
                .monospacedDigit()
        }
        HStack {
            Text("分包专职")
            Spacer()
            Text(officersText(assessment.subcontractorOfficers))
                .foregroundStyle(CSToken.text2)
                .monospacedDigit()
        }
        HStack {
            Text("应配安全总监")
            Spacer()
            switch assessment.safetyDirectorRequired {
            case .some(true):
                Label("触发", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(CSToken.danger)
            case .some(false):
                Text("未触发").foregroundStyle(CSToken.text2)
            case .none:
                Text("旧办法无此职位").foregroundStyle(CSToken.text2)
            }
        }
        if !assessment.notes.isEmpty {
            ForEach(assessment.notes, id: \.self) { note in
                Text("· \(note)")
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
            }
        }
    }

    /// 应配数展示：nil = 输入未提供该维度（如实「未填」），不显示成 0。
    private func officersText(_ value: Int?) -> String {
        guard let value else { return "未填" }
        return "≥ \(value) 人"
    }

    // MARK: 规模档位联动（ProjectScale）

    private var scaleSection: some View {
        Section {
            if let project = selectedProject {
                HStack {
                    Text("当前档位")
                    Spacer()
                    Text(scaleLabel(project.scale))
                        .foregroundStyle(CSToken.text2)
                }
                let triggered = newAssessment.safetyDirectorRequired ?? false
                if triggered, project.scale == .small || project.scale == .medium {
                    Button {
                        project.scale = .large
                        env.save()
                    } label: {
                        Label("触线：设为大型（安全总监配备口径）", systemImage: "arrow.up.circle.fill")
                            .foregroundStyle(CSToken.danger)
                    }
                } else if !triggered, project.scale == .large || project.scale == .superLarge {
                    Button {
                        project.scale = .small
                        env.save()
                    } label: {
                        Label("未触线：降回未设定", systemImage: "arrow.down.circle")
                            .foregroundStyle(CSToken.text2)
                    }
                } else {
                    Text(triggered ? "已按安全总监口径设档" : "未触发安全总监线，档位无需调整")
                        .font(.footnote)
                        .foregroundStyle(CSToken.text2)
                }
            } else {
                Text("暂无工程，档位联动需要先建工程。")
                    .font(.footnote)
                    .foregroundStyle(CSToken.text2)
            }
        } header: {
            Text("工程规模档位（驱动职责矩阵与文书模板）")
        }
    }

    private func scaleLabel(_ scale: ProjectScale) -> String {
        switch scale {
        case .small: "未设定 / 判据以下"
        case .medium: "中型"
        case .large: "大型（≥安全总监线）"
        case .superLarge: "超大型"
        }
    }

    private var footnoteSection: some View {
        Section {
            Text("口径：建质规〔2025〕3号（企业专职 特级≥6/一级≥4/二级≥3，劳务≥2，起重机械另+1 机械类；项目 <1万㎡ 1人 / 1–5万 2人 / >5万 3人+每5万+1，或 <5000万 1人 / 5000万–2亿 2人 / >2亿 3人+每2亿+1；分包 <50人 1名 / 50–200人 2名 / ≥200人 max(3, 1%向上取整)；安全总监 >500人 / >10万㎡ / >4亿 / >4km 满足其一）。旧口径为建质〔2008〕91号。")
                .font(.caption)
                .foregroundStyle(CSToken.text2)
        }
    }
}
