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
            Spacer(minLength: 0)
            // 底部行：水费余额 + 开水/关水按钮（点按打开 App 直接执行）。
            HStack(spacing: 8) {
                Label(
                    entry.snapshot.balanceYuan.map {
                        String(format: "¥%.2f", $0)
                    } ?? "热水余额 —",
                    systemImage: entry.snapshot.waterRunning
                        ? "drop.fill" : "drop"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(entry.snapshot.waterRunning ? .blue : .secondary)
                Spacer()
                Button(intent: WaterToggleIntent()) {
                    Text(entry.snapshot.waterRunning ? "关水" : "开水")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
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
        // 扩展内不直接开阀：写标记并打开主 App，主 App 直接执行，
        // 不二次确认。冷启动补消费在 RootTabView。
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

#if canImport(ActivityKit)
/// 课程灵动岛 / 锁屏：快上课与快下课倒计时。
struct UniGoCourseLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CourseLiveActivityAttributes.self) { context in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.phase)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                    Text(context.attributes.courseName)
                        .font(.headline)
                        .lineLimit(1)
                    if !context.state.location.isEmpty {
                        Text(context.state.location)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text(context.state.targetDate, style: .timer)
                    .font(.title3.monospacedDigit().weight(.semibold))
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.phase)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.blue)
                        Text(context.attributes.courseName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.targetDate, style: .timer)
                        .monospacedDigit()
                        .frame(width: 56)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if !context.state.location.isEmpty {
                        Label(context.state.location, systemImage: "mappin")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: "book.fill")
            } compactTrailing: {
                Text(context.state.targetDate, style: .timer)
                    .monospacedDigit()
                    .frame(width: 44)
            } minimal: {
                Image(systemName: "book.fill")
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
        UniGoCourseLiveActivity()
        #endif
    }
}
