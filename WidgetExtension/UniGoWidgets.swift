import AppIntents
import SwiftUI
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit
#endif

/// UniGo 小组件扩展：桌面/锁屏小组件 + 控制中心开关 + 用水灵动岛。
/// 当前为骨架，数据来自 App Group 共享快照，接入后填充真实内容。

// MARK: - 桌面小组件

struct UniGoEntry: TimelineEntry {
    var date: Date
    var snapshot: WidgetSnapshot
}

struct UniGoProvider: TimelineProvider {
    func placeholder(in context: Context) -> UniGoEntry {
        UniGoEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (UniGoEntry) -> Void) {
        completion(UniGoEntry(date: Date(), snapshot: WidgetSharedStore.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UniGoEntry>) -> Void) {
        let entry = UniGoEntry(date: Date(), snapshot: WidgetSharedStore.read())
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct UniGoWidgetView: View {
    var entry: UniGoEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("UniGo", systemImage: "graduationcap")
                .font(.headline)
            if let name = entry.snapshot.nextCourseName {
                Text(name)
                    .font(.subheadline)
                if let time = entry.snapshot.nextCourseTime {
                    Text(time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("暂无下一节课")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let count = entry.snapshot.todayCourseCount, count > 0 {
                Label("今日 \(count) 节课", systemImage: "calendar.day.timeline.left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let examName = entry.snapshot.nextExamName,
               let examDate = entry.snapshot.nextExamDate, examDate > entry.date {
                let days = Int(ceil(examDate.timeIntervalSince(entry.date) / 86400))
                Label("\(examName) · \(days) 天后考试", systemImage: "pencil.and.list.clipboard")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
            if let balance = entry.snapshot.balanceYuan {
                Label(String(format: "热水余额 ¥%.2f", balance), systemImage: "drop")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if entry.snapshot.waterRunning {
                Label("热水使用中", systemImage: "drop.fill")
                    .font(.caption)
                    .foregroundStyle(.blue)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct UniGoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "UniGoWidget", provider: UniGoProvider()) { entry in
            UniGoWidgetView(entry: entry)
        }
        .configurationDisplayName("UniGo")
        .description("下一节课与热水状态")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

// MARK: - 控制中心开关

/// 控制中心一键开水/关水：写待执行标记并打开主 App 执行。
struct WaterToggleIntent: AppIntent {
    static var title: LocalizedStringResource = "热水开关"
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        // 扩展内不直接开阀：写待确认标记并打开主 App，跳热水页确认后执行。
        WaterControlRequest.post()
        return .result()
    }
}

struct UniGoWaterControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "UniGoWaterControl") {
            ControlWidgetButton(action: WaterToggleIntent()) {
                Label("热水", systemImage: "drop")
            }
        }
        .displayName("热水开关")
        .description("开启或关闭宿舍热水")
    }
}

// MARK: - 用水灵动岛 / 实时活动

#if canImport(ActivityKit)
struct UniGoWaterLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WaterLiveActivityAttributes.self) { context in
            HStack {
                Label(context.state.deviceName, systemImage: "drop.fill")
                Spacer()
                Text(context.state.startedAt, style: .timer)
                    .monospacedDigit()
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.deviceName, systemImage: "drop.fill")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.startedAt, style: .timer)
                        .monospacedDigit()
                }
            } compactLeading: {
                Image(systemName: "drop.fill")
            } compactTrailing: {
                Text(context.state.startedAt, style: .timer)
                    .monospacedDigit()
                    .frame(width: 44)
            } minimal: {
                Image(systemName: "drop.fill")
            }
        }
    }
}
#endif

@main
struct UniGoWidgets: WidgetBundle {
    var body: some Widget {
        UniGoWidget()
        UniGoWaterControl()
        #if canImport(ActivityKit)
        UniGoWaterLiveActivity()
        #endif
    }
}
