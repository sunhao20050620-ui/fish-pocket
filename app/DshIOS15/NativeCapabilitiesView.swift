import Contacts
import CoreLocation
import EventKit
import Photos
import SwiftUI
import UserNotifications

struct LegacyNativeCapabilitiesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var clipboardEnabled = DshNativeCapabilityEnabled("clipboard")
    @State private var permissions: [Permission: Access] = [:]
    @State private var requesting: Permission?
    @State private var permissionError: String?

    var body: some View {
        NavigationView {
            List {
                Section {
                    ForEach(Permission.allCases) { permission in
                        HStack {
                            Text(permission.title)
                            Spacer()
                            permissionControl(permission)
                        }
                    }
                } header: {
                    Text("系统权限")
                } footer: {
                    Text("智能体读取的内容可能随对话发送给你选择的模型服务。你可以在系统设置中随时收回权限。")
                }
                Section {
                    Toggle("剪贴板", isOn: Binding(
                        get: { clipboardEnabled },
                        set: {
                            DshNativeSetCapabilityEnabled("clipboard", $0)
                            clipboardEnabled = $0
                        }
                    ))
                } footer: {
                    Text("开启后，智能体和插件可以读取、替换或清空剪贴板。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("本机能力")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear(perform: refreshPermissions)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                refreshPermissions()
            }
            .alert("无法开启权限", isPresented: Binding(
                get: { permissionError != nil },
                set: { if !$0 { permissionError = nil } }
            )) {
                Button("好", role: .cancel) { permissionError = nil }
            } message: {
                Text(permissionError ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }

    @ViewBuilder
    private func permissionControl(_ permission: Permission) -> some View {
        if requesting == permission || permissions[permission] == nil {
            ProgressView()
        } else {
            switch permissions[permission] ?? .notDetermined {
            case .notDetermined:
                Button("开启") { request(permission) }
                    .disabled(requesting != nil)
            case .enabled:
                Text("已开启").foregroundStyle(.secondary)
            case .limited(let detail):
                Button(detail, action: openSystemSettings)
            case .unavailable:
                Button("前往系统设置", action: openSystemSettings)
            }
        }
    }

    private func refreshPermissions() {
        for permission in Permission.allCases {
            if let access = permission.systemAccess {
                permissions[permission] = access
            }
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                switch status {
                case .authorized, .provisional, .ephemeral:
                    permissions[.notifications] = .enabled
                case .notDetermined:
                    permissions[.notifications] = .notDetermined
                case .denied:
                    permissions[.notifications] = .unavailable
                @unknown default:
                    permissions[.notifications] = .unavailable
                }
            }
        }
        clipboardEnabled = DshNativeCapabilityEnabled("clipboard")
    }

    private func request(_ permission: Permission) {
        guard requesting == nil else { return }
        requesting = permission
        DshNativeRequestPermission(permission.rawValue) { _, error in
            Task { @MainActor in
                requesting = nil
                permissionError = error
                refreshPermissions()
            }
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    private enum Access {
        case notDetermined, enabled, limited(String), unavailable
    }

    private enum Permission: String, CaseIterable, Identifiable {
        case calendar, reminders, photos, location, contacts, notifications

        var id: Self { self }

        var title: String {
            switch self {
            case .calendar: return "日历"
            case .reminders: return "提醒事项"
            case .photos: return "照片"
            case .location: return "位置"
            case .contacts: return "通讯录"
            case .notifications: return "通知"
            }
        }

        var systemAccess: Access? {
            switch self {
            case .calendar:
                return eventKitAccess(EKEventStore.authorizationStatus(for: .event))
            case .reminders:
                return eventKitAccess(EKEventStore.authorizationStatus(for: .reminder))
            case .photos:
                switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
                case .authorized: return .enabled
                case .limited: return .limited("仅限所选照片")
                case .notDetermined: return .notDetermined
                default: return .unavailable
                }
            case .location:
                switch CLLocationManager().authorizationStatus {
                case .authorizedAlways, .authorizedWhenInUse: return .enabled
                case .notDetermined: return .notDetermined
                default: return .unavailable
                }
            case .contacts:
                let status = CNContactStore.authorizationStatus(for: .contacts)
                if #available(iOS 18.0, *), status == .limited { return .limited("仅限所选联系人") }
                switch status {
                case .authorized: return .enabled
                case .notDetermined: return .notDetermined
                default: return .unavailable
                }
            case .notifications:
                return nil // Read asynchronously by UNUserNotificationCenter.
            }
        }

        private func eventKitAccess(_ status: EKAuthorizationStatus) -> Access {
            if #available(iOS 17.0, *) {
                if status == .fullAccess { return .enabled }
                if status == .writeOnly { return .limited("仅可添加日历事件") }
            } else if status == .authorized {
                return .enabled
            }
            return status == .notDetermined ? .notDetermined : .unavailable
        }
    }
}
