import Foundation
import SwiftData

/// 标签。与巡检记录是多对多：一张照片可打多个标签，一个标签可覆盖多条记录。
@Model
public final class Tag {
    @Attribute(.unique) public var id: String
    public var name: String
    public var colorHex: String

    @Relationship(inverse: \Capture.tags)
    public var captures: [Capture] = []

    public init(
        id: String = UUID().uuidString,
        name: String,
        colorHex: String = "#8E8E93"
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
    }
}
