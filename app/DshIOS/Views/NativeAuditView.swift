import SwiftUI

/// 探索 → 连接器 → 本机能力 →「使用记录」：哪些本机能力被用过，谁用的，什么时候。
///
/// 这一页不是日志，是**用户唯一能看到「这个 App 碰了我哪些数据」的地方**
/// （docs/native-services.md §5.4）。应用层没有授权开关，事前只剩「装不装这个
/// 插件」那一次机会，事后就只剩这里。
///
/// 记录存在原生侧（`audit.m`）而不是引擎侧：引擎侧的文件插件自己就能改，
/// 能被改的审计等于没有审计。
struct NativeAuditView: View {
    @State private var entries: [NativeAuditEntry] = []
    @State private var askingToClear = false

    var body: some View {
        List {
            if entries.isEmpty {
                Section {
                    Text("还没有用过任何需要授权的本机能力。")
                        .foregroundStyle(Palette.secondary)
                }
                .groupedRow()
            } else {
                Section {
                    ForEach(entries) { entry in
                        NativeAuditRow(entry: entry)
                    }
                } footer: {
                    // 「谁调的」这件事必须说清楚不可信，否则用户会拿它当证据。
                    Text("调用方是自己报的名字，不能当证据：插件可以把自己报成引擎本体。只保留最近 \(NativeAuditEntry.capacity) 条。")
                }
                .groupedRow()

                Section {
                    Button("清空记录", role: .destructive) { askingToClear = true }
                }
                .groupedRow()
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("使用记录")
        .navigationBarTitleDisplayMode(.inline)
        .task { entries = NativeAuditEntry.all }
        // 从别处回到这一页时重读：期间智能体可能又调用了一次。
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            entries = NativeAuditEntry.all
        }
        .confirmationDialog("清空使用记录？", isPresented: $askingToClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                DshNativeAuditClear()
                entries = []
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空之后就看不到之前谁用过这些能力了。")
        }
    }
}

private struct NativeAuditRow: View {
    let entry: NativeAuditEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.title(capabilityName: NativeCapability.all.first { $0.id == entry.capability }?.title ?? entry.capability))
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 12)
                Text(entry.at, format: .dateTime.month().day().hour().minute())
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
                    .monospacedDigit()
            }
            if let summary = entry.summary {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(entry.callerLabel)
                .font(.caption)
                .foregroundStyle(Palette.secondary)
        }
        .padding(.vertical, 2)
    }
}
