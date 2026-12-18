import AppKit
import Foundation

// MARK: - 文件选择工具

/// 系统打开面板的统一入口。备份包的实际形态是文件夹（manifest.json +
/// library.enc + key.wrap + files/，见 CSCore `BackupManifest` 注释），
/// 所以这里只允许选文件夹；用户常把文件夹命名为 `xxx.cscbackup`。
@MainActor
enum MSPanel {

    /// 选择备份包文件夹。用户确认则把 URL 交给 `onPick`，取消则什么都不发生。
    static func pickBackupFolder(onPick: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "选择备份包"
        panel.message = "选择 .cscbackup 备份包——一个内含 manifest.json、library.enc、key.wrap 与照片密文的文件夹"
        panel.prompt = "导入"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onPick(url)
    }

    /// 选择 PDF 保存位置。返回用户确认的目标 URL。
    static func savePDF(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "保存 PDF"
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    /// 选择导出文件的保存位置（大图预览的「导出」按钮）。
    static func saveFile(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "导出文件"
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }
}
