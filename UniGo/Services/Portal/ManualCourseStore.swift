import Foundation

/// 手动添加的课程：本地 JSON 存储（App Group 容器，取不到回退
/// Documents），与同步课表合并展示，标记 isManual 可删改。
/// 只含用户手填的课程信息，不含任何凭证。
enum ManualCourseStore {
    private static let fileName = "portal-manual-courses.json"

    private static var fileURL: URL? {
        let fileManager = FileManager.default
        if let group = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: WidgetSharedStore.appGroupId
        ) {
            return group.appendingPathComponent(fileName)
        }
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask)
            .first?.appendingPathComponent(fileName)
    }

    static func load() -> [Course] {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let courses = try? JSONDecoder().decode([Course].self, from: data)
        else { return [] }
        return courses
    }

    static func save(_ courses: [Course]) {
        guard let url = fileURL,
              let data = try? JSONEncoder().encode(courses) else { return }
        try? data.write(to: url, options: [.atomic])
    }

    static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
