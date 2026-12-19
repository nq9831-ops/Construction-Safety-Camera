import CSCore
import SwiftData
import SwiftUI

// MARK: - 拍摄信息胶囊

/// 「拍摄信息」胶囊：检查项 · 工程 · 地点 一行汇总，点开编辑。
///
/// 以前这些信息是常驻的大卡片：竖屏两行、横屏一行横着铺满，把取景器上方占掉一大块。
/// 收成一颗胶囊后，竖屏顶栏下只多一行，横屏只占上方窄带，其余空间全部还给画面。
/// 栏目不在这里重复——底部九栏目条里选中的那一项始终高亮。
struct CameraContextPill: View {
    let itemText: String
    let isItemMissing: Bool
    let projectName: String
    let siteName: String
    /// 横屏居中一颗、限宽；竖屏铺满一行。
    var maxWidth: CGFloat = 340
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isItemMissing ? "exclamationmark.circle.fill" : "doc.text.magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isItemMissing ? CSToken.danger : CSToken.accent)
                Text("\(itemText) · \(projectName) · \(siteName)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isItemMissing ? Color(hex: 0xFF8D84) : .white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(CSToken.text2)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.black.opacity(0.42))
            }
            .overlay(
                Capsule().strokeBorder(
                    isItemMissing ? CSToken.danger : Color.white.opacity(0.08),
                    lineWidth: 1
                )
            )
            .frame(maxWidth: maxWidth)
            .contentShape(Capsule())
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier("camera.contextPill")
        .accessibilityLabel("拍摄信息：\(itemText)，\(projectName)，\(siteName)")
    }
}

// MARK: - 拍摄信息编辑面板（横屏）

/// 点「拍摄信息」胶囊弹出的编辑面板：检查项、栏目、工程与地点集中在一处。
///
/// 竖屏这些控件常驻在画面上方；横屏为了把空间留给画面，改为按需弹出。
/// 检查项的输入框、建议词条、「存为常用」与竖屏信息卡共用同一份状态（绑定传入），
/// 两种朝向下编辑的是同一个值。
struct CameraContextSheet: View {
    @Binding var itemName: String
    @Binding var categoryId: String
    @Binding var showProjectPicker: Bool
    /// 当前栏目的常用检查项（内置在前、自定义在后），带着完整词条对象——
    /// 匹配上时能显示排查范围/内容/方法/频次的只读说明行（853号令第15条）。
    var suggestionItems: [ChecklistItem]
    /// 已输入的检查项不在词库里时，可以「存为常用」。
    var canSaveCommon: Bool
    var onSaveCommon: () -> Void

    @EnvironmentObject private var env: AppEnvironment
    /// 栏目行数据源：库内实体按 sortOrder（enum 仅库空时兜底）。
    @Query(sort: [SortDescriptor(\CSCore.Category.sortOrder)])
    private var categoryRows: [CSCore.Category]
    @Environment(\.dismiss) private var dismiss
    @FocusState private var itemFocused: Bool

    private var trimmedItem: String {
        itemName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var suggestionNames: [String] {
        suggestionItems.map(\.name)
    }

    /// 当前输入值命中词库里的哪一条——命中才有排查范围/内容/方法/频次可展示。
    private var matchedItem: ChecklistItem? {
        suggestionItems.first { $0.name == trimmedItem }
    }

    /// 四要素一个都没配置时不画这块空白——旧词条、未配置过的自定义词条本就该是这样。
    private func hasInspectionInfo(_ item: ChecklistItem) -> Bool {
        [item.scope, item.content, item.method].contains { !($0?.isEmpty ?? true) }
            || item.frequency != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        TextField("现场填写或拍后补录", text: $itemName)
                            .focused($itemFocused)
                            .submitLabel(.done)
                            .onSubmit { itemFocused = false }
                            .accessibilityIdentifier("camera.contextItemField")
                        if canSaveCommon {
                            Button("存为常用", action: onSaveCommon)
                                .font(.system(size: 12, weight: .bold))
                                .accessibilityIdentifier("camera.saveCommon")
                        }
                    }
                    if !suggestionNames.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(suggestionNames.prefix(10), id: \.self) { name in
                                    CSTagChip(title: name, isSelected: name == trimmedItem) {
                                        itemName = name
                                    }
                                    .accessibilityIdentifier("camera.itemSuggestion.\(name)")
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .accessibilityIdentifier("camera.itemSuggestions")
                    }

                    if let matchedItem, hasInspectionInfo(matchedItem) {
                        VStack(alignment: .leading, spacing: 4) {
                            if let scope = matchedItem.scope, !scope.isEmpty {
                                Text("排查范围：\(scope)")
                            }
                            if let content = matchedItem.content, !content.isEmpty {
                                Text("排查内容：\(content)")
                            }
                            if let method = matchedItem.method, !method.isEmpty {
                                Text("排查方法：\(method)")
                            }
                            if let frequency = matchedItem.frequency {
                                Text("排查频次：\(frequency.displayName)")
                            }
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(CSToken.text2)
                        .accessibilityIdentifier("camera.itemInspectionInfo")
                    }
                } header: {
                    Text(env.profile().itemNameRequired ? "检查项（必填）" : "检查项")
                }

                Section("栏目") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(CategoryDisplay.entries(from: categoryRows), id: \.id) { entry in
                                CSTagChip(
                                    title: entry.name,
                                    isSelected: entry.id == categoryId
                                ) {
                                    categoryId = entry.id
                                }
                                .accessibilityIdentifier("camera.category.\(entry.id)")
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section("工程 · 地点") {
                    Button {
                        showProjectPicker = true
                    } label: {
                        HStack(spacing: 12) {
                            Label(env.currentProject?.name ?? "未命名工程", systemImage: "folder")
                                .foregroundStyle(env.currentProject == nil ? CSToken.text2 : CSToken.text)
                            Spacer(minLength: 8)
                            Text(env.currentSite?.name ?? "未选择地点")
                                .foregroundStyle(CSToken.text2)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(CSToken.text2.opacity(0.6))
                        }
                    }
                    .accessibilityIdentifier("camera.contextProject")
                }
            }
            .navigationTitle("拍摄信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("camera.contextDone")
                }
            }
        }
        // 面板自带工程选择器：本面板弹出期间，拍照页上的那一个无法再叠一层。
        .sheet(isPresented: $showProjectPicker) { ProjectSitePicker() }
    }
}
