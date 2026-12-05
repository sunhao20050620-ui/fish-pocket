import SwiftUI

struct LegacyNativeAuditView: View {
    @State private var entries: [NativeAuditEntry] = []
    @State private var askingToClear = false

    var body: some View {
        List {
            Section {
                if entries.isEmpty {
                    Text("还没有用过任何需要授权的本机能力。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entries) { entry in
                        auditRow(entry)
                    }
                }
            } footer: {
                Text("调用方是自己报的名字，不能当证据。插件可以把自己报成引擎本体。记录保存在本机，只保留最近 \(NativeAuditEntry.capacity) 条。")
            }
            if !entries.isEmpty {
                Section {
                    Button("清空记录", role: .destructive) { askingToClear = true }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("使用记录")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            reload()
        }
        .confirmationDialog("清空使用记录？", isPresented: $askingToClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                DshNativeAuditClear()
                reload()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空之后就看不到之前谁用过这些能力了。")
        }
    }

    private func reload() {
        entries = NativeAuditEntry.all
    }

    private func auditRow(_ entry: NativeAuditEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title(
                capabilityName: legacyNativeCapabilityTitle(entry.capability),
                operationTitle: operationTitle(for: entry)
            ))
            Text(entry.at, format: .dateTime.year().month().day().hour().minute())
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if let summary = entry.summary {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("调用方（自报） · \(entry.callerLabel)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func operationTitle(for entry: NativeAuditEntry) -> String? {
        switch (entry.capability, entry.op) {
        case ("clipboard", "get"): return "读取剪贴板"
        case ("clipboard", "set"): return "替换剪贴板"
        case ("clipboard", "clear"): return "清空剪贴板"
        case ("location", "current"): return "读取当前位置"
        case ("contacts", "search"): return "查找联系人"
        case ("contacts", "get"): return "读取联系人"
        case ("photos", "list"): return "读取照片列表"
        case ("photos", "albums"): return "读取相簿列表"
        case ("photos", "export"): return "导出照片"
        case ("photos", "save"): return "保存照片"
        case ("photos", "delete"): return "删除照片"
        case ("photos", "favorite"): return "调整收藏状态"
        case ("photos", "hide"): return "调整隐藏状态"
        case ("photos", "createAlbum"): return "新建相簿"
        case ("photos", "renameAlbum"): return "重命名相簿"
        case ("photos", "deleteAlbum"): return "删除相簿"
        case ("photos", "addToAlbum"): return "添加照片到相簿"
        case ("photos", "removeFromAlbum"): return "从相簿移出照片"
        case ("transcribe", "file"): return "转写录音文件"
        case ("music", "search"): return "搜索音乐资料库"
        case ("music", "playlists"): return "读取歌单"
        case ("music", "now"): return "查看播放状态"
        case ("music", "play"): return "播放音乐"
        case ("music", "pause"): return "暂停播放"
        case ("music", "next"): return "下一首"
        case ("music", "previous"): return "上一首"
        default: return nil
        }
    }
}
