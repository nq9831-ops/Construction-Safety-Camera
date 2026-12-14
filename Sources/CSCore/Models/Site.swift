import Foundation
import SwiftData

/// 施工地点（点位）。隶属于工程，带固定坐标，用于「照片导航」。
@Model
public final class Site {
    @Attribute(.unique) public var id: String
    public var name: String
    public var lat: Double
    public var lng: Double
    public var project: Project?

    public init(
        id: String = UUID().uuidString,
        name: String,
        lat: Double,
        lng: Double,
        project: Project? = nil
    ) {
        self.id = id
        self.name = name
        self.lat = lat
        self.lng = lng
        self.project = project
    }
}
