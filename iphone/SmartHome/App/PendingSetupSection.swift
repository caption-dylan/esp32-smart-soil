import SwiftUI
import SmartHomeCore
import Observation

// Shared by the settings page and the pending section, so pull-to-refresh
// awaits both requests instead of firing a second untracked reload.
@MainActor @Observable
final class PendingSetupListState {
    var records: [PendingSetupRecord] = []
    var loaded = false
    var busy = false
    var feedback: String?

    func reload(using diagnostics: (any SettingsDiagnostics)?) async {
        guard let diagnostics, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let next = try await diagnostics.pendingSetups()
            try Task.checkCancellation()
            if records != next { records = next }
            loaded = true; feedback = nil
        } catch is CancellationError {} catch {
            if !Task.isCancelled {
                feedback = loaded ? "刷新失败，保留上次记录，请重试。" : "无法读取记录，请检查网络并确认远端服务已更新。"
            }
        }
    }
}

@MainActor
struct PendingSetupSection: View {
    let diagnostics: (any SettingsDiagnostics)?
    let started: Bool
    let homes: [Home]
    let list: PendingSetupListState
    @Binding var openedRow: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func dismissSwipe() {
        guard openedRow != nil else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
            openedRow = nil
        }
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }
    let onChange: () async -> Void
    let onResume: (PendingSetupRecord) -> Void
    private var busy: Bool { list.busy }
    @State private var removing = false
    @State private var removalFeedback: String?
    @State private var selected: PendingSetupRecord?
    @State private var disconnected = false

    var body: some View {
        ManagementSection(title: "未完成绑定", footer: "下拉刷新记录，向左滑动删除未完成或已过期的配网会话及对应的旧配对缓存，不会解除已完成绑定。", palette: palette, onDismissSwipe: dismissSwipe) {
            if diagnostics == nil || !started {
                Text("请先连接远端服务。").modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissSwipe))
            } else {
                HStack {
                    Text(list.feedback ?? (list.loaded ? (list.records.isEmpty ? "暂无未完成绑定记录" : "共 \(list.records.count) 条未完成绑定记录") : "尚未读取记录"))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("pendingSetup.feedback")
                    Spacer(minLength: 8)
                    DeferredRequestSpinner(busy: busy && !removing).frame(width: 22, height: 22)
                }.frame(minHeight: 44)
                    .modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissSwipe))
                    .contentTransition(.identity)
                ForEach(list.records) { record in
                    let delete = ManagementSwipeAction(label: "删除未完成记录 " + record.hardwareID,
                                                       symbol: "trash", tint: .red, enabled: !busy) {
                        guard !busy else { return }
                        disconnected = false; removalFeedback = nil; selected = record
                    }
                    ManagementSwipeRow(id: "settings.pendingSetup." + String(describing: record.id),
                                       openedRow: $openedRow, palette: palette, enabled: !busy,
                                       actions: [delete], onTap: { onResume(record) }) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(record.hardwareID).font(.headline)
                            Text((homes.first { $0.id == record.homeID }?.name ?? record.homeID) + " · " + statusTitle(record.status))
                                .font(.caption).foregroundStyle(.secondary)
                            if let date = record.createdAt { Text(date, style: .date).font(.caption).foregroundStyle(.secondary) }
                            Text("点击重新扫码，继续此绑定").font(.caption).foregroundStyle(.tint)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                    }
                }
            }
        }
        .task(id: started) { if started && !list.loaded { await list.reload(using: diagnostics) } }
        .sheet(item: $selected) { record in
            NavigationStack {
                Form {
                    Text(record.hardwareID).font(.headline)
                    Text("删除会取消尚未完成的服务端配网，并清除匹配的本地记录。若设备已注册但未完成绑定，可能需要物理重置后重新配网。已完成绑定不可在此删除。")
                    Toggle("已断开设备及水泵电源", isOn: $disconnected).frame(minHeight: 44)
                    if let removalFeedback { Text(removalFeedback).font(.subheadline) }
                }
                .disabled(busy)
                .modifier(StudioListTheme())
                .navigationTitle("删除未完成记录")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { selected = nil } label: { SheetActionLabel(title: "取消", symbol: "xmark") }
                            .accessibilityLabel("取消")
                            .disabled(busy)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .destructive) {
                            guard disconnected, !busy, removalFeedback == nil else { return }
                            Task { await remove(record) }
                        } label: {
                            SheetActionLabel(title: "确认删除", symbol: "trash", busy: removing)
                        }
                        .tint(.red)
                        .accessibilityLabel("确认删除")
                        .accessibilityValue(removing ? "正在删除" : "")
                        .accessibilityIdentifier("settings.confirmPendingDelete")
                        .disabled(!disconnected || busy || removalFeedback != nil)
                    }
                }
            }.interactiveDismissDisabled(busy)
                .modifier(StudioCompactSheet(height: nil))
        }
    }

    private func statusTitle(_ status: String) -> String {
        switch status {
        case "PENDING": return "等待配网"
        case "EXPIRED": return "会话已过期"
        case "REGISTERED": return "已注册，未绑定"
        case "CANCELLED": return "已取消，残留缓存"
        case "MISSING": return "本地残留记录"
        default: return "状态未知"
        }
    }

    private func remove(_ record: PendingSetupRecord) async {
        guard let diagnostics, !busy, disconnected else { return }
        list.busy = true; removing = true
        defer { list.busy = false; removing = false }
        do {
            try await diagnostics.removePendingSetup(record)
            list.records.removeAll { $0.id == record.id }
            selected = nil
            list.feedback = "已删除未完成绑定记录，可以重新扫码添加。"
            do {
                list.records = try await diagnostics.pendingSetups()
                list.loaded = true
            } catch {
                list.feedback = "已删除记录，但列表刷新失败，请下拉重试。"
            }
            await onChange()
        } catch {
            removalFeedback = "删除未确认，请取消并刷新后重试；已完成绑定不会删除。"
        }
    }
}
