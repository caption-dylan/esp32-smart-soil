import SwiftUI
import SmartHomeCore

@MainActor
struct PendingSetupSection: View {
    let diagnostics: (any SettingsDiagnostics)?
    let started: Bool
    let homes: [Home]
    let refreshID: Int
    let onChange: () async -> Void
    @State private var records: [PendingSetupRecord] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var feedback: String?
    @State private var removing = false
    @State private var removalFeedback: String?
    @State private var selected: PendingSetupRecord?
    @State private var disconnected = false

    var body: some View {
        Section {
            if diagnostics == nil || !started {
                Text("请先连接远端服务。").foregroundStyle(.secondary)
            } else {
                Text(feedback ?? (loaded ? (records.isEmpty ? "暂无未完成绑定记录" : "共 \(records.count) 条未完成绑定记录") : "尚未读取记录"))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("pendingSetup.feedback")
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(record.hardwareID).font(.headline)
                        Text((homes.first { $0.id == record.homeID }?.name ?? record.homeID) + " · " + statusTitle(record.status))
                            .font(.caption).foregroundStyle(.secondary)
                        if let date = record.createdAt { Text(date, style: .date).font(.caption).foregroundStyle(.secondary) }
                        Button("删除未完成记录", role: .destructive) {
                            disconnected = false; removalFeedback = nil; selected = record
                        }
                        .frame(minHeight: 44)
                        .disabled(busy)
                        .accessibilityLabel("删除未完成记录 " + record.hardwareID)
                    }
                }
                Button { Task { await reload() } } label: {
                    RequestActionLabel(title: "刷新未完成记录", busy: busy && !removing)
                }.buttonStyle(StableRequestButtonStyle(busy: busy && !removing)).disabled(busy)
            }
        } header: {
            Text("未完成绑定")
        } footer: {
            Text("可清除未完成或已过期的配网会话以及对应的旧配对缓存。不会解除已完成绑定。")
        }
        .transaction { $0.animation = nil }
        .task(id: refreshID) { if started { await reload() } }
        .onChange(of: started) { _, ready in if ready { Task { await reload() } } }
        .sheet(item: $selected) { record in
            NavigationStack {
                Form {
                    Text(record.hardwareID).font(.headline)
                    Text("删除会取消尚未完成的服务端配网，并清除匹配的本地记录。若设备已注册但未完成绑定，可能需要物理重置后重新配网。已完成绑定不可在此删除。")
                    Toggle("已断开设备及水泵电源", isOn: $disconnected).frame(minHeight: 44)
                    if let removalFeedback { Text(removalFeedback).font(.subheadline) }
                    Button(role: .destructive) { Task { await remove(record) } } label: {
                        RequestActionLabel(title: "确认删除", busy: removing)
                    }.buttonStyle(StableRequestButtonStyle(busy: removing)).disabled(!disconnected || busy || removalFeedback != nil)
                }
                .navigationTitle("删除未完成记录")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { selected = nil }.disabled(busy) }
                }
            }.interactiveDismissDisabled(busy)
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

    private func reload() async {
        guard let diagnostics, !busy, started else { return }
        busy = true
        defer { busy = false }
        do {
            let next = try await diagnostics.pendingSetups()
            try Task.checkCancellation()
            records = next; loaded = true; feedback = nil
        } catch is CancellationError {} catch {
            feedback = loaded ? "刷新失败，保留上次记录，请重试。" : "无法读取记录，请检查网络并确认远端服务已更新。"
        }
    }

    private func remove(_ record: PendingSetupRecord) async {
        guard let diagnostics, !busy, disconnected else { return }
        busy = true; removing = true
        defer { busy = false; removing = false }
        do {
            try await diagnostics.removePendingSetup(record)
            records.removeAll { $0.id == record.id }
            selected = nil
            feedback = "已删除未完成绑定记录，可以重新扫码添加。"
            do {
                records = try await diagnostics.pendingSetups()
                loaded = true
            } catch {
                feedback = "已删除记录，但列表刷新失败，请重试。"
            }
            await onChange()
        } catch {
            removalFeedback = "删除未确认，请取消并刷新后重试；已完成绑定不会删除。"
        }
    }
}
