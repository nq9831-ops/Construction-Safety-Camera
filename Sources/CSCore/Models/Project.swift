import Foundation
import SwiftData

/// 工程（项目）。台账的归档维度之一。
///
/// 「水印是快照，台账是索引」：工程名会烧录进照片水印，而 `Capture.projectId`
/// 表达的是**当前归档归属**，两者可以不同——移动照片不改写像素，只改变索引。
@Model
public final class Project {
    @Attribute(.unique) public var id: String
    public var name: String
    public var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \Site.project)
    public var sites: [Site] = []

    public init(
        id: String = UUID().uuidString,
        name: String,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}
