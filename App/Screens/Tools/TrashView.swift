import CSCore
import SwiftData
import SwiftUI

/// 最近删除：30 天保留期内的软删除记录，可恢复或彻底删除。
///
/// 列表直接订阅 SwiftData 查询而不是手动维护数组：恢复 / 彻底删除后模型一变，
/// 列表与「清空」入口自动刷新，不需要手动 reload。
struct TrashView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Query private var trashed: [Capture]

    /// captureId → 明文缩略图。预加载一次，避免每行 body 里同步读盘。
    @State private var thumbs: [String: UIImage] = [:]
    @State private var pendingPermanent: Capture?
    @State private var showEmptyAll = false

    init() {
        // 与 env.trashedCaptures() 同一谓词与排序：最近删除的在前。
        _trashed = Query(
            filter: #Predicate<Capture> { $0.deletedAt != nil },
            sort: [SortDescriptor(\Capture.deletedAt, order: .reverse)]
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if trashed.isEmpty {
                    ContentUnavailableView(
                        "最近删除",
                        systemImage: "trash",
                        description: Text("删除的记录会在这里保留 \(TrashPolicy.retentionDays) 天")
                    )
                } else {
                    list
                }
            }
            .navigationTitle("最近删除")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !trashed.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空") { showEmptyAll = true }
                            .foregroundStyle(CSToken.danger)
                    }
                }
            }
        }
        .task { loadThumbs() }
        .onChange(of: trashed.map(\.id)) { loadThumbs() }
        .confirmationDialog(
            "彻底删除这条记录？",
            isPresented: Binding(
                get: { pendingPermanent != nil },
                set: { if !$0 { pendingPermanent = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("彻底删除", role: .destructive) {
                if let capture = pendingPermanent {
                    env.deletePermanently([capture])
                }
                pendingPermanent = nil
            }
            Button("取消", role: .cancel) { pendingPermanent = nil }
        } message: {
            Text("删除后无法恢复。")
        }
        .confirmationDialog(
            "清空最近删除？",
            isPresented: $showEmptyAll,
            titleVisibility: .visible
        ) {
            Button("彻底删除全部 \(trashed.count) 条", role: .destructive) {
                env.deletePermanently(trashed)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将彻底删除回收站里的全部记录，删除后无法恢复。")
        }
    }

    // MARK: 列表

    private var list: some View {
        List {
            ForEach(trashed, id: \.id) { capture in
                row(capture)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }

            Section {
                Text("记录保留 \(TrashPolicy.retentionDays) 天，到期后自动删除")
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ capture: Capture) -> some View {
        HStack(alignment: .center, spacing: 12) {
            thumb(for: capture)

            VStack(alignment: .leading, spacing: 4) {
                Text(title(for: capture))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(CSToken.text)
                    .lineLimit(1)
                Text(deleteInfo(for: capture))
                    .font(.system(size: 12))
                    .foregroundStyle(CSToken.text2)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            VStack(spacing: 4) {
                Button {
                    env.restore([capture])
                } label: {
                    Text("恢复")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CSToken.accent)
                        .frame(minWidth: 68, minHeight: 44)
                }
                // List 里必须用自定义样式：默认样式会把整行变成按钮的点击区。
                .buttonStyle(PressScaleButtonStyle())

                Button {
                    pendingPermanent = capture
                } label: {
                    Text("彻底删除")
                        .font(.system(size: 13))
                        .foregroundStyle(CSToken.danger)
                        .frame(minWidth: 68, minHeight: 44)
                }
                // List 里必须用自定义样式：默认样式会把整行变成按钮的点击区。
                .buttonStyle(PressScaleButtonStyle())
            }
        }
        .padding(10)
        .materialCard()
    }

    // MARK: 行内容

    private func title(for capture: Capture) -> String {
        let item = capture.itemName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return item.isEmpty ? "未命名检查项" : item
    }

    private func deleteInfo(for capture: Capture) -> String {
        guard let deletedAt = capture.deletedAt else { return "" }
        let days = TrashPolicy.remainingDays(deletedAt: deletedAt)
        return "\(CSFormat.minute(deletedAt)) 删除 · \(days) 天后永久删除"
    }

    private func thumb(for capture: Capture) -> some View {
        Group {
            if let image = thumbs[capture.id] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 20))
                    .foregroundStyle(CSToken.text2)
            }
        }
        .frame(width: 56, height: 56)
        .background(CSToken.panel2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// 缩略图预加载：走 ImageLoader 的同步明文链路，滚动时不再读盘。
    private func loadThumbs() {
        for capture in trashed {
            guard thumbs[capture.id] == nil, let photo = capture.photos.first else { continue }
            thumbs[capture.id] = env.images.thumbnail(for: photo)
        }
    }
}
