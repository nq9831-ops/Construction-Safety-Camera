import CSCore
import SwiftUI

/// 月检报告：选工程选月份生成未签字预览版，查看台账、签字固化、分享 PDF（853号令第19条）。
struct MonthlyReportSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProjectId: String?
    @State private var pickedMonth: Date = .now
    @State private var reports: [MonthlyInspectionReport] = []
    @State private var isGenerating = false
    @State private var errorText: String?
    @State private var signingReport: MonthlyInspectionReport?
    @State private var signerName = ""
    @State private var shareURL: URL?

    var body: some View {
        NavigationStack {
            List {
                Section("生成报告") {
                    Picker("工程", selection: $selectedProjectId) {
                        Text("全部工程").tag(String?.none)
                        ForEach(env.projects(), id: \.id) { project in
                            Text(project.name).tag(Optional(project.id))
                        }
                    }
                    DatePicker(
                        "检查月份", selection: $pickedMonth,
                        displayedComponents: .date
                    )
                    Button {
                        generate()
                    } label: {
                        if isGenerating {
                            ProgressView()
                        } else {
                            Text("生成 \(CSFormat.yearMonth(pickedMonth)) 报告（预览版）")
                        }
                    }
                    .disabled(isGenerating)
                    .accessibilityIdentifier("monthlyReport.generate")
                }

                if let shareURL {
                    Section {
                        ShareLink(item: shareURL) {
                            Label("分享报告 PDF", systemImage: "square.and.arrow.up")
                        }
                        .onDisappear { self.shareURL = nil }
                        .accessibilityIdentifier("monthlyReport.shareLink")
                    }
                }

                Section("已生成报告") {
                    if reports.isEmpty {
                        Text("该工程暂无报告")
                            .font(.footnote)
                            .foregroundStyle(CSToken.text2)
                    } else {
                        ForEach(reports, id: \.id) { report in
                            reportRow(report)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("月检报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("monthlyReport.done")
                }
            }
            .onAppear { refresh() }
            .onChange(of: selectedProjectId) { _, _ in refresh() }
            .alert("操作失败", isPresented: Binding(
                get: { errorText != nil }, set: { if !$0 { errorText = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
            .alert("签字确认", isPresented: Binding(
                get: { signingReport != nil }, set: { if !$0 { signingReport = nil } }
            )) {
                TextField("签字人姓名", text: $signerName)
                Button("取消", role: .cancel) { signerName = "" }
                Button("确认签字") { sign() }
            } message: {
                Text("签字即以姓名 + 当前时间戳确认本报告内容如实、完整，固化后不可更改。")
            }
        }
    }

    // MARK: 行

    private func reportRow(_ report: MonthlyInspectionReport) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(CSFormat.yearMonth(report.periodStart))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                signedBadge(report)
            }
            Text("生成于 \(CSFormat.minuteTimestamp(report.generatedAt))")
                .font(.system(size: 12))
                .foregroundStyle(CSToken.text2)
            // 853号令要求留存不少于3年；这里只做留存提示，不做自动删除。
            Text("留存提示：请保留本报告原件/备份至少 3 年")
                .font(.system(size: 11))
                .foregroundStyle(CSToken.amber)
            HStack(spacing: 14) {
                Button("分享") { share(report) }
                    .font(.system(size: 13, weight: .semibold))
                if !report.isSigned {
                    Button("签字") {
                        signerName = env.profile().inspectorName
                        signingReport = report
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CSToken.accent)
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 3)
        .accessibilityIdentifier("monthlyReport.row.\(report.id)")
    }

    @ViewBuilder
    private func signedBadge(_ report: MonthlyInspectionReport) -> some View {
        let isSigned = report.isSigned
        Text(isSigned ? "已签字" : "预览版")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(isSigned ? CSToken.success : CSToken.text2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((isSigned ? CSToken.success : CSToken.text2).opacity(0.14), in: Capsule())
    }

    // MARK: 动作

    private func refresh() {
        reports = env.monthlyReports(projectId: selectedProjectId)
    }

    private func generate() {
        guard let interval = Calendar.current.dateInterval(of: .month, for: pickedMonth) else { return }
        // dateInterval 的 end 是下月 1 日 00:00，往回退 1 秒落在本月最后一刻，和模型注释的
        // 「月末 23:59:59」同一个意思。
        let periodStart = interval.start
        let periodEnd = interval.end.addingTimeInterval(-1)
        isGenerating = true
        defer { isGenerating = false }
        do {
            try env.generateMonthlyReport(projectId: selectedProjectId, periodStart: periodStart, periodEnd: periodEnd)
            refresh()
        } catch MonthlyReportGenerator.GeneratorError.alreadySigned {
            errorText = "该月报告已签字固化，不能重新生成；如需修正请走台账编辑留痕。"
        } catch {
            errorText = "生成失败：\(error.localizedDescription)"
        }
    }

    private func sign() {
        guard let report = signingReport else { return }
        let trimmed = signerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorText = "请填写签字人姓名。"
            return
        }
        do {
            try env.signMonthlyReport(report, signerName: trimmed)
            refresh()
        } catch {
            errorText = "签字失败：\(error.localizedDescription)"
        }
        signerName = ""
        signingReport = nil
    }

    private func share(_ report: MonthlyInspectionReport) {
        guard let data = env.monthlyReportPDFData(report) else {
            errorText = "报告文件读取失败。"
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("月检报告_\(CSFormat.yearMonth(report.periodStart)).pdf")
        do {
            try data.write(to: url, options: .atomic)
            shareURL = url
        } catch {
            errorText = "导出失败：\(error.localizedDescription)"
        }
    }
}
