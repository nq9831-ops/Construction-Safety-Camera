import CSCore
import SwiftData
import SwiftUI
import UIKit

/// 搜索：对检查项 / 工程 / 地点 / 地址 / 备注 / 栏目中文名做不区分大小写的包含匹配。
struct SearchView: View {
    @EnvironmentObject private var env: AppEnvironment
    /// 与 `env.captures()` 同口径：不含回收站、按拍摄时间倒序。
    @Query(
        filter: #Predicate<Capture> { $0.deletedAt == nil },
        sort: [SortDescriptor(\Capture.capturedAt, order: .reverse)]
    ) private var captures: [Capture]

    @State private var query = ""
    @State private var detail: LedgerDetailPayload?
    @StateObject private var thumbs = LedgerThumbCache()

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 空格分隔的多个词须全部命中（每个词可命中任一字段）。
    private var results: [Capture] {
        let tokens = trimmedQuery.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return [] }
        return captures.filter { capture in
            let fields = Self.searchableFields(of: capture)
            return tokens.allSatisfy { token in
                fields.contains { $0.localizedCaseInsensitiveContains(token) }
            }
        }
    }

    private static func searchableFields(of capture: Capture) -> [String] {
        [
            capture.itemName,
            capture.projectNameSnapshot,
            capture.siteNameSnapshot,
            capture.addressCache ?? "",
            capture.note ?? "",
            CategoryDisplay.name(for: capture.categoryId),
        ]
    }

    var body: some View {
        NavigationStack {
            Group {
                if trimmedQuery.isEmpty {
                    hint
                } else if results.isEmpty {
                    noResult
                } else {
                    resultList
                }
            }
            .background(CSToken.bg)
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: Text("检查项、工程、地点、栏目、备注")
            )
            .fullScreenCover(item: $detail) { payload in
                CaptureDetailView(captures: payload.captures, startIndex: payload.startIndex)
                    // 详情查看器（黑场 + 毛玻璃面板 + 白字）钉住深色，浅色主题下不变。
                    .preferredColorScheme(.dark)
            }
        }
    }

    private var hint: some View {
        ContentUnavailableView("输入关键词开始搜索", systemImage: "magnifyingglass", description: Text("支持检查项、工程、地点、栏目与备注"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noResult: some View {
        ContentUnavailableView("没有找到相关记录", systemImage: "magnifyingglass", description: Text("换个关键词试试"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resultList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(results, id: \.id) { capture in
                    Button {
                        if let payload = LedgerDetailPayload.of(results, capture: capture) {
                            detail = payload
                        }
                    } label: {
                        LedgerCaptureRow(capture: capture, thumbs: thumbs)
                    }
                    .buttonStyle(.pressScale)
                    .padding(.horizontal, 16)
                    Divider()
                        .padding(.leading, 84)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 16)
        }
    }
}
