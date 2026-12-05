import Foundation

/// 一条本机能力使用记录。
struct NativeAuditEntry: Identifiable {
    /// 和 `audit.m` 的环形缓冲上限一致，只为在页面上说清楚留多少条。
    static let capacity = 200

    let id = UUID()
    let capability: String
    let op: String
    let at: Date
    /// 调用方自报的名字，不能用于身份判定。
    let callerClaim: String?
    /// 能力自己给的一行说明，语言中性（日期、数量、用户自己的文字）。
    let summary: String?

    static var all: [NativeAuditEntry] {
        DshNativeAuditEntries().map { entry in
            NativeAuditEntry(
                capability: entry["capability"] as? String ?? "",
                op: entry["op"] as? String ?? "",
                at: Date(timeIntervalSince1970: entry["at"] as? TimeInterval ?? 0),
                callerClaim: entry["caller"] as? String,
                summary: entry["summary"] as? String
            )
        }
    }

    func title(capabilityName: String, operationTitle: String? = nil) -> String {
        "\(capabilityName) · \(operationTitle ?? operationName)"
    }

    private var operationName: String {
        switch (capability, op) {
        case ("calendar", "list"): return String(localized: "读取事件")
        case ("calendar", "calendars"): return String(localized: "读取日历列表")
        case ("calendar", "create"): return String(localized: "新建日程")
        case ("calendar", "update"): return String(localized: "修改日程")
        case ("calendar", "delete"): return String(localized: "删除日程")
        case ("reminders", "list"): return String(localized: "读取待办")
        case ("reminders", "create"): return String(localized: "新建待办")
        case ("reminders", "complete"): return String(localized: "标记完成")
        case ("reminders", "delete"): return String(localized: "删除待办")
        case ("notify", "schedule"): return String(localized: "设定提醒")
        case ("notify", "cancel"): return String(localized: "取消提醒")
        case ("notify", "pending"): return String(localized: "查看待发提醒")
        default: return op
        }
    }

    /// 本体自报的名字在 UI 上说成「智能体」，插件直接显示它报的包名。
    var callerLabel: String {
        switch callerClaim {
        case nil, "": return String(localized: "未知来源")
        case "dsh", "root": return String(localized: "智能体")
        case .some(let name): return name
        }
    }
}
