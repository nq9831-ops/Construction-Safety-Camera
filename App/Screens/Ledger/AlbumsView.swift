import CSCore
import SwiftData
import SwiftUI
import UIKit

/// 相簿：按「拍摄时快照」成册。
///
/// 归档归属事后可以移动，但相簿忠实还原按下快门那一刻的工程 / 地点快照——
/// 取证口径以拍摄时为准；这与图库「工程」分组（取当前归档名）是刻意的差别。
struct AlbumsView: View {
    /// 一本相簿：同一对（工程名快照, 地点名快照）下按拍摄时间倒序的记录。
    private struct Album: Identifiable {
        let projectSnapshot: String
        let siteSnapshot: String
        let captures: [Capture]

        var id: String { "\(projectSnapshot)\u{001F}\(siteSnapshot)" }

        var title: String {
            let parts = [projectSnapshot, siteSnapshot].filter { !$0.isEmpty }
            return parts.isEmpty ? "未命名工程" : parts.joined(separator: " · ")
        }
    }

    @EnvironmentObject private var env: AppEnvironment
    /// 与 `env.captures()` 同口径：不含回收站、按拍摄时间倒序。
    @Query(
        filter: #Predicate<Capture> { $0.deletedAt == nil },
        sort: [SortDescriptor(\Capture.capturedAt, order: .reverse)]
    ) private var captures: [Capture]

    @State private var detail: LedgerDetailPayload?
    @StateObject private var thumbs = LedgerThumbCache()

    private let albumColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    private var pending: [Capture] { captures.filter { !$0.isArchived } }

    /// 以快照对分组成册，册内保持时间倒序，册与册按最新拍摄时间排。
    private var albums: [Album] {
        Dictionary(grouping: captures) { "\($0.projectNameSnapshot)\u{001F}\($0.siteNameSnapshot)" }
            .values
            .map { items in
                Album(
                    projectSnapshot: items[0].projectNameSnapshot,
                    siteSnapshot: items[0].siteNameSnapshot,
                    captures: items
                )
            }
            .sorted { ($0.captures.first?.capturedAt ?? .distantPast) > ($1.captures.first?.capturedAt ?? .distantPast) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 渐变标题画在内容顶部一行；放进系统导航栏会被 iOS 26 折进「⋯」菜单。
                Text("相簿")
                    .font(.system(size: CSToken.largeTitleSize, weight: .bold))
                    .gradientText(CSToken.largeTitleGradient)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                Group {
                    if captures.isEmpty {
                        emptyState
                    } else {
                        content
                    }
                }
            }
            .background(CSToken.bg)
            .toolbar(.hidden, for: .navigationBar)
            .fullScreenCover(item: $detail) { payload in
                CaptureDetailView(captures: payload.captures, startIndex: payload.startIndex)
                    // 详情查看器（黑场 + 毛玻璃面板 + 白字）钉住深色，浅色主题下不变。
                    .preferredColorScheme(.dark)
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 「待归档」入口固定在顶部，不随相簿滚动。
            if !pending.isEmpty { pendingEntry }
            ScrollView {
                LazyVGrid(columns: albumColumns, spacing: 16) {
                    ForEach(albums) { album in
                        albumCard(album)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView("还没有相簿", systemImage: "rectangle.stack", description: Text("拍摄后会按工程与地点自动成册"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 顶部固定的「待归档」相簿入口，数量用橙色角标。
    private var pendingEntry: some View {
        NavigationLink {
            AlbumDetailView(title: "待归档", captures: pending, thumbs: thumbs)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(CSToken.amber)
                    .frame(width: 48, height: 48)
                    .background(
                        CSToken.pendingBarFill,
                        in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous)
                            .strokeBorder(CSToken.pendingBarBorder, lineWidth: 1)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text("待归档")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(CSToken.text)
                    Text("\(pending.count) 张")
                        .font(.system(size: 12))
                        .foregroundStyle(CSToken.text2)
                }
                Spacer()
                Text("\(pending.count)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(CSToken.orange, in: Capsule())
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous))
        }
        .buttonStyle(.pressScale)
        .padding(.horizontal, 16)
    }

    private func albumCard(_ album: Album) -> some View {
        NavigationLink {
            AlbumDetailView(title: album.title, captures: album.captures, thumbs: thumbs)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                cover(of: album)
                Text(album.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(CSToken.text)
                    .lineLimit(1)
                Text("\(album.captures.count) 张")
                    .font(.system(size: 11))
                    .foregroundStyle(CSToken.text2)
            }
        }
        .buttonStyle(.pressScale)
    }

    /// 封面取最新一张的明文缩略图。
    @ViewBuilder private func cover(of album: Album) -> some View {
        Group {
            if let photo = album.captures.first?.photos.first, let image = thumbs.image(for: photo, loader: env.images) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle()
                    .fill(CSToken.panel2)
                    .overlay { Image(systemName: "rectangle.stack").foregroundStyle(CSToken.text2) }
            }
        }
        .squareThumbnail()
        .clipShape(RoundedRectangle(cornerRadius: CSToken.cardRadius, style: .continuous))
    }
}

/// 相簿条目列表（含「待归档」入口）：缩略图行，点击进详情。
private struct AlbumDetailView: View {
    let title: String
    let captures: [Capture]
    let thumbs: LedgerThumbCache

    @State private var detail: LedgerDetailPayload?

    var body: some View {
        Group {
            if captures.isEmpty {
                ContentUnavailableView("没有记录", systemImage: "rectangle.stack", description: Text("该相簿暂无记录"))
            } else {
                List {
                    ForEach(captures, id: \.id) { capture in
                        Button {
                            if let payload = LedgerDetailPayload.of(captures, capture: capture) {
                                detail = payload
                            }
                        } label: {
                            LedgerCaptureRow(capture: capture, thumbs: thumbs)
                        }
                        .buttonStyle(.pressScale)
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(CSToken.separator)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(CSToken.bg)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // 相簿首页藏了导航栏，推入的条目页要显式显示回来才有返回按钮。
        .toolbar(.visible, for: .navigationBar)
        .fullScreenCover(item: $detail) { payload in
            CaptureDetailView(captures: payload.captures, startIndex: payload.startIndex)
                // 详情查看器（黑场 + 毛玻璃面板 + 白字）钉住深色，浅色主题下不变。
                .preferredColorScheme(.dark)
        }
    }
}
