import Foundation
import SwiftData

/// 记录的可编辑字段（备注、标签）。
///
/// 与 `CaptureMover` 同一个理由：这类写操作必须**同时**改值与留痕，
/// 收在一个类型里，App 层就没有第二处能绕过 `AuditLog` 直接改 `note` 或 `tags`。
///
/// 可编辑的只有**索引类**字段。烧进像素的检查项与工程/地点快照不在本类范围内——
/// 改了它们，照片上的字与台账就对不上，而像素改不回来。
@MainActor
public struct CaptureEditor {

    public init() {}

    /// 设置备注。空白视为清空（落库 `nil`，不是空字符串）。
    ///
    /// - Returns: 是否真的发生了变化（无变化不写审计）。
    @discardableResult
    public func setNote(_ note: String, for capture: Capture, in context: ModelContext) -> Bool {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let target: String? = trimmed.isEmpty ? nil : trimmed
        guard capture.note != target else { return false }

        insertLog(
            capture: capture,
            field: "note",
            from: capture.note,
            to: target,
            in: context
        )
        capture.note = target
        return true
    }

    /// 设置详细地址（`addressCache`，可人工修正的索引类字段，见 `Capture.swift` 注释）。
    /// 空白视为清空（落库 `nil`，不是空字符串），与 `setNote` 同一套写法。
    ///
    /// 这是 `addressCache` 目前唯一的编辑入口：App 层不应绕过本方法直接赋值该字段，
    /// 否则会违反"元数据字段可修改但变更需写入 AuditLog"的建模原则。
    @discardableResult
    public func setAddress(_ address: String, for capture: Capture, in context: ModelContext) -> Bool {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let target: String? = trimmed.isEmpty ? nil : trimmed
        guard capture.addressCache != target else { return false }

        insertLog(capture: capture, field: "addressCache", from: capture.addressCache, to: target, in: context)
        capture.addressCache = target
        return true
    }

    /// 设置标签（按名称）。已存在的同名标签复用，不新建。
    ///
    /// 复用很重要：标签是独立的 `Tag` 实体，每次保存都新建会让标签库堆满
    /// 同名项，筛选时出现一长串看不出区别的选项。
    @discardableResult
    public func setTags(_ names: [String], for capture: Capture, in context: ModelContext) -> Bool {
        let wanted = Self.sanitize(names)
        let current = Set(capture.tags.map(\.name))
        guard current != Set(wanted) else { return false }

        let allTags = (try? context.fetch(FetchDescriptor<Tag>())) ?? []
        var byName = Dictionary(allTags.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        var resolved: [Tag] = []
        for name in wanted {
            if let existing = byName[name] {
                resolved.append(existing)
            } else {
                let created = Tag(name: name)
                context.insert(created)
                byName[name] = created
                resolved.append(created)
            }
        }

        // 空集合给 `nil` 而不是空串：审计里「原先没有标签」和「原先有一个空名标签」
        // 是两回事，后者根本不该存在。
        let previousNames = capture.tags.map(\.name).sorted()
        insertLog(
            capture: capture,
            field: "tags",
            from: previousNames.isEmpty ? nil : previousNames.joined(separator: ","),
            to: wanted.isEmpty ? nil : wanted.joined(separator: ","),
            in: context
        )
        capture.tags = resolved
        return true
    }

    // MARK: - 内部

    /// 去空白、去重、保序。空名不合法，直接丢弃。
    static func sanitize(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private func insertLog(
        capture: Capture,
        field: String,
        from: String?,
        to: String?,
        in context: ModelContext
    ) {
        let log = AuditLog(action: .edit, field: field, fromValue: from, toValue: to)
        context.insert(log)
        log.capture = capture
    }
}
