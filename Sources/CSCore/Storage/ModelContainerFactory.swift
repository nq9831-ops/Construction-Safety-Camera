import Foundation
import SwiftData

/// SwiftData 容器的唯一构造入口。
///
/// 存在的理由：Schema 是一份**全局列表**，App 层与测试层各自手写一份时，
/// 任一侧新增实体而另一侧没跟上，就会出现「同一个 store 文件被两套 Schema 打开」
/// 的运行时失败。把列表收敛到这里，App、测试、将来可能的 widget 扩展共用同一份。
public enum ModelContainerFactory {

    /// 全库 Schema。新增实体必须同时加进这个列表，`ModelContainerFactoryTests`
    /// 会检查列表长度与实际实体数一致。
    public static let schemaModels: [any PersistentModel.Type] = [
        Project.self,
        Site.self,
        Category.self,
        Template.self,
        WatermarkRule.self,
        Capture.self,
        Photo.self,
        FileAsset.self,
        Tag.self,
        AuditLog.self,
        UserProfile.self,
        ChecklistItem.self,
        Subcontractor.self,
        SubcontractorOfficer.self,
        Hazard.self,
        MonthlyInspectionReport.self,
        MajorHazardCriterion.self,
    ]

    /// 构造容器。
    ///
    /// - Parameter isStoredInMemoryOnly: 测试传 `true`，避免污染真实 store。
    public static func makeContainer(
        isStoredInMemoryOnly: Bool = false
    ) throws -> ModelContainer {
        let schema = Schema(schemaModels)
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: isStoredInMemoryOnly
        )
        let container = try ModelContainer(for: schema, configurations: configuration)
        #if os(iOS)
        if !isStoredInMemoryOnly {
            applyFileProtection()
        }
        #endif
        return container
    }

    #if os(iOS)
    /// PRD §187：数据库启用 `NSFileProtectionComplete` 等级。
    ///
    /// SwiftData 的 `ModelConfiguration` 没有暴露 Core Data 的
    /// `NSPersistentStoreFileProtectionKey`，改用文件属性达到同一效果：
    /// 对 store 主文件与 `-wal`/`-shm` 伴生文件设 `.complete`。
    /// 前台（解锁状态）读写不受影响；设备锁定后写库会失败——
    /// 本 App 锁定期间没有写库路径（锁屏扩展只写文件不写库），语义正确。
    ///
    /// 不显式指定 store URL：改 URL 等于给老用户换库丢数据。
    /// 就地对 Application Support 下的 `.store` 文件设属性。
    private static func applyFileProtection() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let support else { return }
        let candidates = (try? fm.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)) ?? []
        for url in candidates where url.lastPathComponent.hasSuffix(".store") {
            for suffix in ["", "-wal", "-shm"] {
                let file = URL(fileURLWithPath: url.path + suffix)
                guard fm.fileExists(atPath: file.path) else { continue }
                try? fm.setAttributes(
                    [.protectionKey: FileProtectionType.complete],
                    ofItemAtPath: file.path
                )
            }
        }
    }
    #endif
}
