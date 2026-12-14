import SwiftUI

/// A 24-hour time-of-day wheel. The editor updates only after tapping Done,
/// so dismissing the sheet does not accidentally change the rule.
struct AutomationTimeWheel: View {
    let title: String
    let initialTime: String
    let onCommit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var hour: Int
    @State private var minute: Int

    init(title: String, initialTime: String, onCommit: @escaping (String) -> Void) {
        self.title = title
        self.initialTime = initialTime
        self.onCommit = onCommit
        let parts = initialTime.split(separator: ":")
        let h = parts.count == 2 ? Int(parts[0]) : nil
        let m = parts.count == 2 ? Int(parts[1]) : nil
        _hour = State(initialValue: (h ?? 8).clamped(to: 0...23))
        _minute = State(initialValue: (m ?? 0).clamped(to: 0...59))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 6) {
                Text("24 小时制")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
                HStack(spacing: 4) {
                    Picker("小时", selection: $hour) {
                        ForEach(0..<24, id: \.self) { value in
                            Text(String(format: "%02d", value))
                                .monospacedDigit()
                                .tag(value)
                        }
                    }
                    .pickerStyle(.wheel)
                    .labelsHidden()
                    .accessibilityLabel("小时")
                    Text(":")
                        .font(.title2.weight(.medium))
                        .accessibilityHidden(true)
                    Picker("分钟", selection: $minute) {
                        ForEach(0..<60, id: \.self) { value in
                            Text(String(format: "%02d", value))
                                .monospacedDigit()
                                .tag(value)
                        }
                    }
                    .pickerStyle(.wheel)
                    .labelsHidden()
                    .accessibilityLabel("分钟")
                }
                .frame(height: 208)
                .padding(.horizontal, 22)
                Spacer(minLength: 0)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { SheetActionLabel(title: "取消", symbol: "xmark") }
                        .accessibilityLabel("取消")
                }
                SheetToolbarItem(placement: .confirmationAction) {
                    Button {
                        onCommit(String(format: "%02d:%02d", hour, minute))
                        dismiss()
                    } label: { SheetActionLabel(title: "完成", symbol: "checkmark") }
                    .accessibilityLabel("完成")
                }
            }
        }
        .modifier(StudioCompactSheet(height: 350))
    }
}

private extension Comparable {
    func clamped(to limits: ClosedRange<Self>) -> Self {
        min(max(self, limits.lowerBound), limits.upperBound)
    }
}
