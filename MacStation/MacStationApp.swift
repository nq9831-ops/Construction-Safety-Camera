import SwiftUI

// MARK: - 大图预览跨窗口上下文

/// 双击台账行 → 打开独立预览窗时传递的定位信息。
/// 必须可编码：`openWindow(id:value:)` 走跨进程恢复通道。
struct PhotoPreviewContext: Codable, Hashable, Identifiable {
    /// 原图 / 水印图。
    enum Variant: Int, Codable {
        case original
        case watermarked
    }

    var packageID: String
    var captureID: String
    var photoID: String
    var variantRaw: Int

    var id: String { "\(packageID)|\(captureID)|\(photoID)|\(variantRaw)" }
    var variant: Variant {
        get { Variant(rawValue: variantRaw) ?? .original }
        set { variantRaw = newValue.rawValue }
    }
}

// MARK: - 应用入口

/// 管理台入口。三个窗口：
/// - 主窗（台账管理台：侧栏 + 表格）
/// - 大图预览（台账双击打开，可开多个）
/// - 验真站 / 报告工厂（独立工具窗）
@main
struct MacStationApp: App {

    @StateObject private var store = PackageLibraryStore()

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .frame(minWidth: 1080, minHeight: 660)
                .onAppear { store.bootstrap() }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            // 文件菜单：导入备份包（Cmd+I）。
            CommandGroup(replacing: .newItem) {
                Button("导入备份包…") { pickBackupFolder() }
                    .keyboardShortcut("i", modifiers: [.command])
            }
            CommandMenu("工具") {
                Button("验真站") { openWindow(id: "verify-station") }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                Button("报告工厂") { openWindow(id: "report-factory") }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        // 大图预览窗：台账行双击打开，一个记录可开多个窗。
        WindowGroup("大图预览", id: "photo-preview", for: PhotoPreviewContext.self) { $context in
            PhotoPreviewWindow(context: context)
                .environmentObject(store)
        }
        .windowStyle(.automatic)

        // 验真站：拖拽照片/视频验真。
        WindowGroup("验真站", id: "verify-station") {
            VerifyStationView()
                .environmentObject(store)
                .frame(minWidth: 860, minHeight: 620)
        }

        // 报告工厂：安全工作周报 PDF。
        WindowGroup("报告工厂", id: "report-factory") {
            WeeklyReportView()
                .environmentObject(store)
                .frame(minWidth: 720, minHeight: 600)
        }
    }

    /// 菜单「导入备份包」：打开面板选择备份包文件夹。
    private func pickBackupFolder() {
        MSPanel.pickBackupFolder { url in
            store.beginImport(from: url)
        }
    }
}
