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
        return try ModelContainer(for: schema, configurations: configuration)
    }
}
