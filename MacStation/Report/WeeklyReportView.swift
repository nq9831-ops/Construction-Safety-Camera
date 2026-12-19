import CSCore
import SwiftUI

// MARK: - 报告工厂（v1：《安全工作周报》）

/// 选备份包 + 日期范围 → 生成《安全工作周报》PDF。
/// 统计与明细直接从激活包的只读库快照聚合；企业抬头是可配置的占位字段。
struct WeeklyReportView: View {
    @EnvironmentObject private var store: PackageLibraryStore

    // 区间
    @State private var startDate = Calendar.current.date(byAdding: .day, value: -7, to: .now) ?? .now
    @State private var endDate = Date.now

    // 抬头占位字段（持久化）
    @AppStorage("csc.macstation.report.companyName") private var companyName = ""
    @AppStorage("csc.macstation.report.projectName") private var projectName = ""
    @AppStorage("csc.macstation.report.editor") private var editor = ""
    @AppStorage("csc.macstation.report.reviewer") private var reviewer = ""

    // 结果反馈
    @State private var lastSavedURL: URL?
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if store.activePayload == nil {
                    emptyState
                } else {
                    form
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(MSToken.bg)
        .frame(minWidth: 720, minHeight: 600)
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text.below.magazine")
                .foregroundStyle(MSToken.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("报告工厂")
                    .font(.headline)
                    .foregroundStyle(MSToken.text)
                Text(store.activePackage.map { "数据源：\($0.displayName)" } ?? "未导入备份包")
                    .font(.caption)
                    .foregroundStyle(MSToken.text2)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: 空态

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 44))
                .foregroundStyle(MSToken.text2)
            Text("还没有可用的数据源")
                .font(.headline)
                .foregroundStyle(MSToken.text)
            Text("在台账管理台导入备份包并激活后，回到这里生成周报。")
                .font(.callout)
                .foregroundStyle(MSToken.text2)
                .multilineTextAlignment(.center)
        }
        .padding(40)
    }

    // MARK: 表单

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                statsPreview

                // 日期范围
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("统计区间")
                            .font(.subheadline.weight(.semibold))
                        HStack {
                            DatePicker("从", selection: $startDate, displayedComponents: [.date])
                            DatePicker("到", selection: $endDate, in: startDate..., displayedComponents: [.date])
                        }
                        HStack(spacing: 8) {
                            preset("最近 7 天", days: -7)
                            preset("最近 30 天", days: -30)
                            preset("最近 90 天", days: -90)
                        }
                    }
                    .padding(4)
                }

                // 抬头占位字段
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("企业抬头（占位字段，交付前请补齐）")
                            .font(.subheadline.weight(.semibold))
                        LabeledField(label: "企业名称") {
                            TextField("如：××建设集团有限公司", text: $companyName)
                        }
                        LabeledField(label: "项目名称") {
                            TextField("留空则报表画占位线", text: $projectName)
                        }
                        HStack(spacing: 14) {
                            LabeledField(label: "编制人") {
                                TextField("姓名", text: $editor)
                                    .frame(width: 140)
                            }
                            LabeledField(label: "审核人") {
                                TextField("姓名", text: $reviewer)
                                    .frame(width: 140)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(4)
                }

                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.octagon.fill")
                        .font(.callout)
                        .foregroundStyle(MSToken.danger)
                }

                generateButton

                if let lastSavedURL {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(MSToken.success)
                        Text("已生成：\(lastSavedURL.lastPathComponent)")
                            .font(.callout)
                            .foregroundStyle(MSToken.text)
                            .lineLimit(1)
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([lastSavedURL])
                        }
                        .buttonStyle(.link)
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(MSToken.success.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(20)
        }
    }

    private func preset(_ title: String, days: Int) -> some View {
        Button(title) {
            let calendar = Calendar.current
            startDate = calendar.date(byAdding: .day, value: days, to: .now) ?? .now
            endDate = .now
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: 统计预览

    /// 生成前先看口径：统计卡 + 隐患数。区间/换包即时重算。
    private var statsPreview: some View {
        let stats = currentStats
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("统计预览")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(MSFormat.day(stats.interval.start)) — \(MSFormat.day(stats.interval.end))")
                        .font(.caption)
                        .foregroundStyle(MSToken.text2)
                }
                HStack(spacing: 12) {
                    statCard("总记录数", "\(stats.totalRecords)", color: MSToken.accent)
                    statCard("隐患记录", "\(stats.hazardCount)", color: MSToken.danger)
                    statCard("覆盖栏目", "\(stats.coveredCategories) / 9", color: MSToken.success)
                }
                if stats.totalRecords == 0 {
                    Text("区间内没有记录——生成的周报统计为零、明细为空表，请确认区间。")
                        .font(.caption)
                        .foregroundStyle(MSToken.amber)
                }
            }
            .padding(4)
        }
    }

    private func statCard(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title2.weight(.semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.caption)
                .foregroundStyle(MSToken.text2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 当前表单条件下的聚合结果。
    private var currentStats: WeeklyReportBuilder.WeeklyStats {
        let payload = store.activePayload ?? VerificationEngine.emptyPayload
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: startDate)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: endDate)) ?? endDate
        let interval = DateInterval(start: start, end: end)
        // 扩展字段视图随激活包走：有分包商数据时明细表自动加「分包商」列。
        return WeeklyReportBuilder.aggregate(
            payload: payload,
            interval: interval,
            extended: store.activeExtended
        )
    }

    // MARK: 生成

    private var generateButton: some View {
        Button {
            generate()
        } label: {
            Label("生成《安全工作周报》PDF", systemImage: "doc.badge.plus")
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    private func generate() {
        lastSavedURL = nil
        errorText = nil
        let stats = currentStats
        let header = WeeklyReportPDF.HeaderInfo(
            companyName: companyName,
            projectName: projectName,
            editor: editor,
            reviewer: reviewer
        )
        let packageName = store.activePackage?.displayName ?? ""
        // 排版在后台（大库的明细页可能多），不卡界面。
        Task.detached(priority: .userInitiated) {
            let data = WeeklyReportPDF.build(stats: stats, header: header, packageName: packageName)
            await MainActor.run {
                guard !data.isEmpty else {
                    errorText = "PDF 生成失败（画布初始化失败）。"
                    return
                }
                let range = "\(MSFormat.day(stats.interval.start))_\(MSFormat.day(stats.interval.end))"
                guard let url = MSPanel.savePDF(suggestedName: "安全工作周报-\(range).pdf") else { return }
                do {
                    try data.write(to: url, options: .atomic)
                    lastSavedURL = url
                } catch {
                    errorText = "保存 PDF 失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - 带标签的输入行

struct LabeledField<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    init(label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.callout)
                .foregroundStyle(MSToken.text2)
                .frame(width: 68, alignment: .leading)
            content
        }
    }
}
