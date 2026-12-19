import CSCore
import SwiftData
import SwiftUI

/// 重大隐患倒查统计台账（853号令第17/18条，批次C余项）。
///
/// 看的是「曾判定为重大」（`Hazard.wasEverMajor`），不是当前状态——已关闭的历史记录仍要算数；
/// 口径见 `MajorHazardLookback`：同一单元按责任单位（分包商，无指派归入「项目部自查」），
/// 同类按整改前照片对应的检查项（无照片退回按隐患正文）。
struct MajorHazardLookbackView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [SortDescriptor(\CSCore.Category.sortOrder)])
    private var categoryRows: [CSCore.Category]

    @State private var hits: [MajorHazardLookback.Hit] = []

    var body: some View {
        NavigationStack {
            Group {
                if hits.isEmpty {
                    ContentUnavailableView(
                        "暂无命中",
                        systemImage: "checkmark.seal",
                        description: Text("180 日内同一责任单位、同类重大隐患达到 3 次时会在这里列出")
                    )
                } else {
                    List {
                        Section {
                            Text("180 日内同一责任单位、同一类检查项曾判定为重大隐患达到 3 次及以上，按规定需倒查管理责任。")
                                .font(.footnote)
                                .foregroundStyle(CSToken.text2)
                        }
                        ForEach(Array(hits.enumerated()), id: \.offset) { _, hit in
                            Section {
                                ForEach(hit.hazardIds, id: \.self) { hazardId in
                                    NavigationLink(value: hazardId) {
                                        hazardRow(hazardId)
                                    }
                                }
                            } header: {
                                HStack {
                                    Text(hit.unitLabel)
                                    Spacer()
                                    Text("\(hit.count) 次 · \(categoryLabel(hit.category))")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("倒查统计")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("lookback.done")
                }
            }
            .navigationDestination(for: String.self) { hazardId in
                if let hazard = env.hazard(id: hazardId) {
                    HazardDetailView(hazard: hazard)
                }
            }
            .onAppear { hits = env.majorHazardLookbackHits() }
        }
    }

    /// `Hazard.number`（没有就退回 id 前 8 位）+ 内容摘要一行。
    private func hazardRow(_ hazardId: String) -> some View {
        let hazard = env.hazard(id: hazardId)
        return VStack(alignment: .leading, spacing: 3) {
            Text(hazard?.number ?? String(hazardId.prefix(8)))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
            if let content = hazard?.content, !content.isEmpty {
                Text(content)
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                    .lineLimit(1)
            }
        }
    }

    /// `MajorHazardLookback.Hit.category` 是内部拼接键，这里翻译成人话：
    /// 「栏目id\u{1}检查项名」→「栏目名·检查项名」；「content:正文」→「隐患正文：…」。
    private func categoryLabel(_ category: String) -> String {
        if category.hasPrefix("content:") {
            let content = String(category.dropFirst("content:".count))
            return "隐患正文：\(content)"
        }
        let parts = category.split(separator: "\u{1}", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return category }
        let categoryName = CategoryDisplay.name(for: String(parts[0]), in: categoryRows)
        let itemName = String(parts[1])
        return itemName.isEmpty ? categoryName : "\(categoryName) · \(itemName)"
    }
}
