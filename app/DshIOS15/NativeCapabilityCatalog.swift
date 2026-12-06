import SwiftUI

func legacyNativeCapabilityTitle(_ id: String) -> String {
    switch id {
    case "device": return "设备状态"
    case "notify": return "通知提醒"
    case "calendar": return "日历"
    case "reminders": return "提醒事项"
    case "maps": return "地图"
    case "nlp": return "文本分析"
    case "vision": return "图像识别"
    case "clipboard": return "剪贴板"
    case "location": return "位置"
    case "transcribe": return "语音转写"
    case "photos": return "照片"
    case "contacts": return "通讯录"
    case "compose": return "邮件和短信撰写"
    case "files": return "文件选择与导出"
    case "open": return "打开链接"
    case "browser": return "浏览器"
    case "music": return "音乐"
    case "weather": return "天气"
    default: return id
    }
}

/// Capabilities without a separate permission switch, as registered in this build.
struct LegacyNativeCapabilityListSection: View {
    private struct Capability: Identifiable {
        let id: String
        let operations: [String]

        var title: String {
            legacyNativeCapabilityTitle(id)
        }

        var detail: String {
            switch id {
            case "device": return "机型、系统版本、电量、存储空间"
            case "maps": return "搜索地点、查询路线和到达时间，需要当前位置时另行授权。"
            case "nlp": return "在本机识别语言、人名、地名，并按含义排序文字。"
            case "vision": return "在本机识别图片中的文字、二维码和内容。"
            case "files": return "通过系统选择器导入文件或共享文件夹的副本，或保存到你指定的位置。"
            case "open": return "确认后打开网页、地图、邮件草稿、App Store 页面或运行已有的快捷指令。"
            case "browser": return "由你确认打开网页，可查看智能体的页面并接管。"
            case "compose": return "由智能体填写邮件和短信，发送由你在系统界面确认。"
            case "weather": return "用指定城市或坐标查询天气和预报。查询会将约一公里精度的坐标发送给 Open-Meteo。"
            default: return operations.joined(separator: " · ")
            }
        }
    }

    private static let capabilities = DshNativeCapabilityList().compactMap { entry -> Capability? in
        guard entry["systemPermission"] == nil,
              entry["appGated"] as? Bool != true,
              let id = entry["id"] as? String else { return nil }
        return Capability(id: id, operations: entry["ops"] as? [String] ?? [])
    }

    var body: some View {
        Section {
            ForEach(Self.capabilities) { capability in
                VStack(alignment: .leading, spacing: 4) {
                    Text(capability.title)
                    Text(capability.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("其他本机能力")
        }
    }
}
