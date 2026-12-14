import Foundation

/// 项目包导出格式。
///
/// 只用于描述「产物类型」，不承载渲染逻辑——真正的图片与 PDF 生成器各自独立，
/// 以免导出层反向依赖水印/像素管线。
public enum ExportFormat: String, CaseIterable, Sendable {
    /// 单张图片打包。
    case image
    /// 逐条成页的 PDF 项目包。
    case pdf
}
