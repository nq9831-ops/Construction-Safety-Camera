import SwiftUI
import CSCore

/// 水印字段选择与排序弹层。
///
/// 字段 label 与 `WatermarkFieldCatalog.labels` 逐字一致——渲染器按 label 匹配，
/// 这里若自造文案，用户勾了也不会出现在水印上。
/// 交互模型：列表里是「全部字段 + 开关」，开启项按当前列表顺序落库，
/// 关闭项保存时被移出数组；「编辑」进入拖动排序模式；「恢复默认」清空自定义。
struct WatermarkFieldsSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    /// 列表行模型。label 即持久化用的字段名（渲染按它匹配）。
    private struct FieldItem: Identifiable, Equatable {
        var label: String
        var enabled: Bool
        var id: String { label }
    }

    @State private var items: [FieldItem] = []
    @State private var showStyle = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($items) { $item in
                        Toggle(isOn: $item.enabled) {
                            Text(item.label)
                                .foregroundStyle(item.enabled ? CSToken.text : CSToken.text2)
                        }
                        .tint(CSToken.success)
                        .onChange(of: item.enabled) { _, _ in persist() }
                    }
                    .onMove(perform: move)
                } footer: {
                    Text("开启的字段按此顺序烧录进水印；关闭的字段不会出现在照片上。")
                }
                Section {
                    Button {
                        resetToDefault()
                    } label: {
                        Text("恢复默认")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .foregroundStyle(CSToken.accent)
                    }
                    .buttonStyle(.pressScale)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(CSToken.bg.ignoresSafeArea())
            .navigationTitle("水印字段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    // 编辑模式只用来拖动排序；开关随时可点，不必先进编辑模式。
                    EditButton()
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("样式") { showStyle = true }
                    Button("完成") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showStyle) { WatermarkStyleSheet() }
        .onAppear(perform: loadFromProfile)
    }

    // MARK: 数据

    /// 从 profile 还原列表：已保存的开启字段按保存顺序排在前，
    /// 其余字段按默认顺序补在后（关闭态）——重新开启时自然追加到末尾。
    private func loadFromProfile() {
        let stored = env.profile().watermarkFieldKeys
        if let stored {
            var seen = Set<String>()
            var result: [FieldItem] = []
            for label in stored where WatermarkFieldCatalog.labels.contains(label) {
                if seen.insert(label).inserted {
                    result.append(FieldItem(label: label, enabled: true))
                }
            }
            for label in WatermarkFieldCatalog.labels where seen.insert(label).inserted {
                result.append(FieldItem(label: label, enabled: false))
            }
            items = result
        } else {
            // 从未自定义 = 全部字段按默认顺序开启。
            items = WatermarkFieldCatalog.labels.map { FieldItem(label: $0, enabled: true) }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    /// 按当前列表顺序取开启字段写入 profile；关闭的即被移出数组（全关时为空数组）。
    private func persist() {
        env.profile().watermarkFieldKeys = items.filter(\.enabled).map(\.label)
        env.save()
    }

    /// 恢复默认 = 清空自定义（profile 里存 nil），列表回到全量默认顺序。
    private func resetToDefault() {
        env.profile().watermarkFieldKeys = nil
        env.save()
        loadFromProfile()
    }
}
