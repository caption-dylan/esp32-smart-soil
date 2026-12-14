import SwiftUI
import UIKit
import SmartHomeCore

enum SettingsCategory: String, CaseIterable, Identifiable {
    case homes, rooms, devices, connection, identity, permissions, appearance, about
    var id: Self { self }
    var title: String {
        switch self {
        case .homes: return "家庭管理"
        case .rooms: return "房间管理"
        case .devices: return "设备管理"
        case .connection: return "连接与诊断"
        case .identity: return "身份管理"
        case .permissions: return "权限与隐私"
        case .appearance: return "外观"
        case .about: return "关于"
        }
    }
    var symbol: String {
        switch self {
        case .homes: return "house"
        case .rooms: return "square.grid.2x2"
        case .devices: return "sensor"
        case .connection: return "wifi"
        case .identity: return "person.crop.circle.badge.checkmark"
        case .permissions: return "hand.raised"
        case .appearance: return "circle.lefthalf.filled"
        case .about: return "info.circle"
        }
    }
}

struct SettingsMenu: View {
    let selected: SettingsCategory?
    let onSelect: (SettingsCategory) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var measuredVerticalInset: CGFloat?
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }

    private var internalVerticalInset: CGFloat {
        if let measuredVerticalInset { return measuredVerticalInset }
        if #available(iOS 26.0, *) { return 16 }
        return 8
    }

    var body: some View {
        List {
            Section("家庭") { rows([.homes, .rooms, .devices]) }
            Section("连接与安全") {
                connectionAndIdentity
                rows([.permissions])
            }
            Section("应用") { rows([.appearance, .about]) }
        }
        .listStyle(.insetGrouped)
        .modifier(StudioListTheme())
        .onPreferenceChange(SettingsMenuReferenceFrames.self) { frames in
            // Match the existing native row spacing without guessing the
            // current OS's List insets or changing the reference rows.
            guard let home = frames[.homes], let room = frames[.rooms] else { return }
            let spacing = room.minY - home.maxY
            guard spacing >= 0, spacing <= 80 else { return }
            let inset = spacing / 2
            if measuredVerticalInset.map({ abs($0 - inset) > 0.25 }) ?? true {
                measuredVerticalInset = inset
            }
        }
        .navigationTitle("设置")
    }

    private func menuButton(_ category: SettingsCategory, top: CGFloat = 0, bottom: CGFloat = 0) -> some View {
        Button { onSelect(category) } label: {
            HStack(spacing: 10) {
                Image(systemName: category.symbol)
                    .font(.body)
                    .foregroundStyle(palette.accent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(category.title).foregroundStyle(palette.primary)
                Spacer(minLength: 8)
                Image(systemName: selected == category ? "checkmark" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .contentShape(Rectangle())
            .alignmentGuide(.listRowSeparatorLeading) { _ in 34 }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.category." + category.rawValue)
        .accessibilityAddTraits(selected == category ? .isSelected : [])
    }

    private func rows(_ categories: [SettingsCategory]) -> some View {
        ForEach(categories) { category in
            menuButton(category)
                .background {
                    if category == .homes || category == .rooms {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: SettingsMenuReferenceFrames.self,
                                value: [category: proxy.frame(in: .global)]
                            )
                        }
                    }
                }
                .modifier(StudioRowTheme())
        }
    }

    private var connectionAndIdentity: some View {
        // Both buttons now live inside a single native List cell. There is
        // no UIKit cell-to-cell edge at their internal boundary, so neither
        // a native separator nor a hairline in the cell background can appear.
        VStack(spacing: 0) {
            menuButton(.connection, bottom: internalVerticalInset)
            menuButton(.identity, top: internalVerticalInset)
                .overlay(alignment: .topLeading) {
                    Rectangle()
                        .fill(palette.border)
                        .frame(height: 1)
                        .padding(.leading, 34)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 34 }
        .modifier(StudioRowTheme())
    }
}

private struct SettingsMenuReferenceFrames: PreferenceKey {
    static let defaultValue: [SettingsCategory: CGRect] = [:]
    static func reduce(value: inout [SettingsCategory: CGRect], nextValue: () -> [SettingsCategory: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}


struct ManagementSection<Content: View>: View {
    let title: String
    var footer: String? = nil
    let palette: HomePalette
    let onDismissSwipe: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.secondary)
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismissSwipe)
                .accessibilityAddTraits(.isHeader)
            content()
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(palette.secondary)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onDismissSwipe)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ManagementNotice: ViewModifier {
    let palette: HomePalette
    let onDismissSwipe: () -> Void
    func body(content: Content) -> some View {
        content
            .foregroundStyle(palette.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
            .onTapGesture(perform: onDismissSwipe)
    }
}

// Phone-style swipe: the complete card moves; the action state belongs to
// the parent and is not reset when a gesture recognizer releases its touches.
struct ManagementSwipeAction {
    let label: String
    let symbol: String
    let tint: Color
    let enabled: Bool
    let perform: () -> Void
}

struct ManagementSwipeRow<LabelContent: View>: View {
    let id: String
    @Binding var openedRow: String?
    let palette: HomePalette
    let enabled: Bool
    let actions: [ManagementSwipeAction]
    let onTap: (() -> Void)?
    @ViewBuilder let label: () -> LabelContent
    @State private var dragStart: CGFloat?
    @State private var dragTranslation: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let radius: CGFloat = 16
    private let actionDiameter: CGFloat = 48
    private let spacing: CGFloat = 8
    private let revealGap: CGFloat = 10
    private let horizontalInset: CGFloat = 18
    private var isOpen: Bool { openedRow == id }
    private var actionsWidth: CGFloat {
        CGFloat(actions.count) * actionDiameter + CGFloat(max(0, actions.count - 1)) * spacing
    }
    private var maxReveal: CGFloat { actionsWidth + revealGap }
    private var reveal: CGFloat {
        guard enabled, !actions.isEmpty else { return 0 }
        return min(maxReveal, max(0, (dragStart ?? (isOpen ? maxReveal : 0)) - dragTranslation))
    }
    private var progress: CGFloat { reveal / maxReveal }
    private var settleAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)
    }
    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    @ViewBuilder private var cardContent: some View {
        if onTap != nil {
            Button(action: tapCard) { paddedLabel }
                .buttonStyle(.plain)
                .disabled(!enabled)
        } else {
            paddedLabel.accessibilityElement(children: .combine)
        }
    }

    private var paddedLabel: some View {
        label()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            cardContent
                .foregroundStyle(palette.primary)
                .accessibilityIdentifier(id)
                .accessibilityActions {
                    ForEach(actions.filter { enabled && $0.enabled }, id: \.label) { action in
                        Button(action.label) { run(action) }
                    }
                }
                .background(palette.surface, in: cardShape)
                .clipShape(cardShape)
                .contentShape(cardShape)
                .padding(.horizontal, horizontalInset)
                .offset(x: -reveal)
                .overlay {
                    // The overlay uses the unshifted layout frame. Its size
                    // always matches the complete row, even in a LazyVStack.
                    ManagementSwipeTouchSurface(
                        enabled: enabled, canTap: enabled || openedRow != nil, onTap: tapCard,
                        onDrag: updateDrag, onFinish: finishDrag
                    )
                    .accessibilityHidden(true)
                }

            if reveal > 0 {
                HStack(spacing: spacing) {
                    ForEach(actions, id: \.label) { action in
                        Button { run(action) } label: {
                            Image(systemName: action.symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: actionDiameter, height: actionDiameter)
                                .background(action.tint.opacity(action.enabled ? 1 : 0.45), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!action.enabled)
                        .accessibilityLabel(action.label)
                    }
                }
                .padding(.trailing, horizontalInset)
                .offset(x: maxReveal - reveal)
                .opacity(Double(progress))
                .accessibilityHidden(!isOpen)
                .allowsHitTesting(isOpen && dragStart == nil)
                .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onChange(of: enabled) { _, available in
            if !available {
                resetDrag()
                if isOpen { closeOpenRow() }
            }
        }
    }

    private func tapCard() {
        guard dragStart == nil else { return }
        if openedRow != nil { closeOpenRow() }
        else if enabled { onTap?() }
    }

    private func updateDrag(_ dx: CGFloat) {
        guard enabled, !actions.isEmpty else { return }
        if dragStart == nil {
            dragStart = isOpen ? maxReveal : 0
            if !isOpen && dx < 0 && openedRow != nil {
                withAnimation(settleAnimation) { openedRow = nil }
            }
        }
        dragTranslation = dx
    }

    private func finishDrag(_ dx: CGFloat, _ velocity: CGFloat, _ cancelled: Bool) {
        guard enabled, let start = dragStart else { resetDrag(); return }
        let wasOpen = start > 0
        // Commit on release (or a system interruption after a valid drag).
        // A tiny movement in the opposite direction does not dismiss an open row.
        let shouldOpen: Bool
        if wasOpen {
            shouldOpen = !(dx >= 16 || (!cancelled && dx >= 7 && velocity >= 180))
        } else {
            shouldOpen = dx <= -12 || (!cancelled && dx <= -6 && velocity <= -180)
        }
        withAnimation(settleAnimation) {
            if shouldOpen { openedRow = id }
            else if openedRow == id { openedRow = nil }
            resetDrag()
        }
    }

    private func resetDrag() {
        dragStart = nil
        dragTranslation = 0
    }

    private func closeOpenRow() {
        withAnimation(settleAnimation) {
            openedRow = nil
            resetDrag()
        }
    }

    private func run(_ action: ManagementSwipeAction) {
        guard enabled, action.enabled else { return }
        closeOpenRow()
        action.perform()
    }
}

// UIKit provides direction gating before recognition and explicit end/cancel
// events. Vertical pans remain available to the enclosing ScrollView.
private struct ManagementSwipeTouchSurface: UIViewRepresentable {
    let enabled: Bool
    let canTap: Bool
    let onTap: () -> Void
    let onDrag: (CGFloat) -> Void
    let onFinish: (CGFloat, CGFloat, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panChanged(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.require(toFail: pan)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        uiView.isUserInteractionEnabled = enabled || canTap
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ManagementSwipeTouchSurface
        private var lastTranslation: CGFloat = 0

        init(_ parent: ManagementSwipeTouchSurface) { self.parent = parent }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.enabled else { return false }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            // Classify by the initial displacement, not a noisy instantaneous
            // velocity sample. A modest diagonal allowance suits thumb swipes.
            let translation = pan.translation(in: pan.view?.window)
            let velocity = pan.velocity(in: pan.view?.window)
            let direction = abs(translation.x) + abs(translation.y) >= 1 ? translation : velocity
            return abs(direction.x) > abs(direction.y) * 1.15
        }

        // Let the row's horizontal recognizer decide first. For a vertical
        // gesture it fails immediately and the scroll view proceeds normally.
        // For a horizontal gesture it begins, preventing the enclosing scroll
        // pan (and pull-to-refresh) from also recognizing the same touch.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.enabled, gestureRecognizer is UIPanGestureRecognizer,
                  let scroll = otherGestureRecognizer.view as? UIScrollView,
                  let rowView = gestureRecognizer.view,
                  rowView.isDescendant(of: scroll) else { return false }
            return otherGestureRecognizer === scroll.panGestureRecognizer
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Never run a row swipe alongside the vertical scroll pan.
            false
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            if recognizer.state == .ended && parent.canTap { parent.onTap() }
        }

        @objc func panChanged(_ recognizer: UIPanGestureRecognizer) {
            let translation = recognizer.translation(in: recognizer.view?.window).x
            let velocity = recognizer.velocity(in: recognizer.view?.window).x
            switch recognizer.state {
            case .began, .changed:
                lastTranslation = translation
                parent.onDrag(translation)
            case .ended:
                parent.onFinish(translation, velocity, false)
                lastTranslation = 0
            case .cancelled, .failed:
                parent.onFinish(lastTranslation, 0, true)
                lastTranslation = 0
            default:
                break
            }
        }
    }
}

@MainActor
struct SettingsDetail: View {
    let category: SettingsCategory
    let model: HomeStudioModel
    let diagnostics: (any SettingsDiagnostics)?
    let activeOrigin: String?
    let started: Bool
    let onHelp: () -> Void
    let onAdd: () -> Void
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @AppStorage("serverOrigin.v1") private var savedOrigin = ""
    @AppStorage("serverOriginConfigured.v1") private var configured = false
    @State private var server = ServerSettingsModel()
    @State private var editor: ResourceEditor?
    @State private var pendingDelete: DeleteTarget?
    @State private var openedManagementRow: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmServer = false
    @State private var scanningServer = false
    @State private var confirmDisconnect = false
    @State private var status: String?
    @State private var remoteFeedback: String?
    @State private var identityFeedback: String?
    @State private var localFeedback: String?
    @State private var lanFeedback: String?
    @State private var connectionEditor: ConnectionEditor?
    private enum ConnectionEditor: String, Identifiable { case remote, lan; var id: Self { self } }
    @State private var identity: IdentitySummary?
    private enum DiagnosticAction { case remote, localIdentity, verifyIdentity, lan }
    @State private var diagnosticAction: DiagnosticAction?
    private var diagnosticBusy: Bool { diagnosticAction != nil }
    @State private var lanDevice: String?
    @State private var lanHost = ""
    @State private var pendingSetups = PendingSetupListState()
    private var isManagement: Bool { [.homes, .rooms, .devices].contains(category) }

    private enum ResourceEditor: Identifiable {
        case home(Home?), room(String, Room?), device(Device)
        var id: String {
            switch self {
            case .home(let value): return "home." + (value?.id ?? "new")
            case .room(let home, let value): return "room." + home + "." + (value?.id ?? "new")
            case .device(let value): return "device." + value.id
            }
        }
    }
    private struct DeleteTarget: Identifiable {
        let id: String
        let name: String
        let kind: Int
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }
    // Do not dim/recolor all list rows when a pull-to-refresh starts and ends.
    // The action itself still requires the stricter writable check.
    private var rowsAvailable: Bool { started && model.phase == .ready && !model.refreshFailed }
    private var writable: Bool { started && model.canManageResources }
    var body: some View {
        content
        .refreshable {
            guard started, isManagement else { return }
            openedManagementRow = nil
            await model.load()
            if category == .devices { await pendingSetups.reload(using: diagnostics) }
        }
        .onChange(of: category) { _, _ in openedManagementRow = nil }
        .onDisappear { openedManagementRow = nil }
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                managementAddButton
            }
        }
        .onAppear {
            if category == .connection && server.draft.isEmpty { server.draft = configured ? savedOrigin : activeOrigin ?? "" }
        }
        .sheet(item: $connectionEditor) { kind in
            connectionSheet(kind)
        }
        .sheet(item: $editor) { item in
            switch item {
            case .home(let value):
                SettingsNameEditor(title: value == nil ? "新增家庭" : "重命名家庭", name: value?.name ?? "", rooms: [], roomID: nil, showsRoom: false) { name, _ in
                    await model.manage(value.map { .renameHome($0.id, name) } ?? .createHome(name))
                }
                .modifier(StudioCompactSheet(height: 250))
            case .room(let home, let value):
                SettingsNameEditor(title: value == nil ? "新增房间" : "重命名房间", name: value?.name ?? "", rooms: [], roomID: nil, showsRoom: false) { name, _ in
                    await model.manage(value.map { .renameRoom($0.id, name) } ?? .createRoom(home, name))
                }
                .modifier(StudioCompactSheet(height: 250))
            case .device(let value):
                DeviceLocationEditor(model: model, device: value)
            }
        }
        .sheet(item: $pendingDelete) { target in
            SettingsDeleteView(name: target.name, device: target.kind == 2) {
                let result: SettingsResult
                switch target.kind {
                case 0: result = await model.manage(.deleteHome(target.id))
                case 1: result = await model.manage(.deleteRoom(target.id))
                default: result = await model.manage(.unbind(target.id, disconnected: true))
                }
                return result
            }
            .modifier(StudioCompactSheet(height: target.kind == 2 ? nil : 280))
        }
    }
    @ViewBuilder private var content: some View {
        if isManagement {
            // Use a full-width scroll viewport: List cells otherwise clip the
            // leading edge at the original row inset during a horizontal drag.
            GeometryReader { viewport in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        switch category {
                        case .homes: homes
                        case .rooms: rooms
                        case .devices: devices
                        default: EmptyView()
                        }
                    }
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .topLeading)
                    // Only the background receives empty-area taps. A parent
                    // simultaneous tap could close an action before it executes.
                    .background {
                        palette.background
                            .contentShape(Rectangle())
                            .onTapGesture(perform: dismissManagementSwipe)
                    }
                }
            }
            .background(palette.background)
            .tint(palette.accent)
        } else if category == .connection || category == .identity {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if category == .connection { connection } else { identitySection }
                }
                .padding(16)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .background(palette.background)
            .transaction { $0.animation = nil }
        } else {
            Form {
                switch category {
                case .permissions: permissions
                case .appearance: AppearanceOptionsView(selection: $appearance)
                case .about: about
                default: EmptyView()
                }
            }
            .modifier(StudioListTheme())
            .transaction { $0.animation = nil }
        }
    }

    private func dismissManagementSwipe() {
        guard openedManagementRow != nil else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
            openedManagementRow = nil
        }
    }

    @ViewBuilder private var managementAddButton: some View {
        switch category {
        case .homes:
            Button { dismissManagementSwipe(); editor = .home(nil) } label: {
                Label("新增家庭", systemImage: "plus").labelStyle(.iconOnly)
            }
            .accessibilityLabel("新增家庭").accessibilityIdentifier("settings.addHome")
            .disabled(!writable)
        case .rooms:
            if model.homes.count > 1 {
                Menu {
                    ForEach(model.homes) { home in
                        Button(home.name) { dismissManagementSwipe(); editor = .room(home.id, nil) }
                    }
                } label: {
                    Label("新增房间", systemImage: "plus").labelStyle(.iconOnly)
                }
                .accessibilityLabel("新增房间").accessibilityIdentifier("settings.addRoom")
                .disabled(!writable)
            } else {
                Button {
                    dismissManagementSwipe()
                    if let home = model.homes.first { editor = .room(home.id, nil) }
                } label: {
                    Label("新增房间", systemImage: "plus").labelStyle(.iconOnly)
                }
                .accessibilityLabel("新增房间").accessibilityIdentifier("settings.addRoom")
                .disabled(!writable || model.homes.isEmpty)
            }
        case .devices:
            Button { dismissManagementSwipe(); onAdd() } label: {
                Label("添加设备", systemImage: "plus").labelStyle(.iconOnly)
            }
            .accessibilityLabel("添加设备").accessibilityIdentifier("settings.addDevice")
            .disabled(!writable || model.selectedHome == nil)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var loadNotice: some View {
        if !started {
            Text("请先在连接与诊断中配置服务地址。").modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissManagementSwipe))
        } else if model.refreshFailed || model.phase != .ready {
            Text(model.refreshFailed ? "刷新失败，保留上次记录。请下拉重试。" : "下拉刷新家庭数据")
                .modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissManagementSwipe))
        }
    }
    @ViewBuilder private var homes: some View {
        loadNotice
        ManagementSection(title: "所有家庭", footer: "点击家庭可编辑，向左滑动可切换当前家庭或删除。只能删除不含房间及设备的家庭。", palette: palette, onDismissSwipe: dismissManagementSwipe) {
            if model.homes.isEmpty { Text("暂无家庭").modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissManagementSwipe)) }
            ForEach(model.homes) { home in
                let id = "settings.editHome." + home.id
                let canDelete = writable && !model.rooms.contains { $0.homeId == home.id }
                    && !model.cards.contains { $0.device.homeId == home.id }
                let delete = ManagementSwipeAction(label: "删除家庭 " + home.name, symbol: "trash",
                                                   tint: .red, enabled: canDelete) {
                    guard writable, !model.rooms.contains(where: { $0.homeId == home.id }),
                          !model.cards.contains(where: { $0.device.homeId == home.id }) else { return }
                    pendingDelete = DeleteTarget(id: home.id, name: home.name, kind: 0)
                }
                let select = ManagementSwipeAction(label: "将 " + home.name + " 设为当前家庭",
                                                   symbol: "checkmark.circle", tint: .accentColor, enabled: writable) {
                    guard writable else { return }
                    model.selectHome(home.id)
                }
                ManagementSwipeRow(id: id, openedRow: $openedManagementRow, palette: palette, enabled: rowsAvailable,
                                   actions: model.selectedHomeID == home.id ? [delete] : [select, delete],
                                   onTap: { if writable { editor = .home(home) } }) {
                    HStack(spacing: 12) {
                        Label(home.name, systemImage: model.selectedHomeID == home.id ? "checkmark.circle.fill" : "house")
                        Spacer(minLength: 8)
                        if model.selectedHomeID == home.id {
                            Text("当前家庭").font(.caption).foregroundStyle(palette.secondary).contentTransition(.identity)
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }.frame(minHeight: 44)
                }
            }
        }
    }
    @ViewBuilder private var rooms: some View {
        loadNotice
        ForEach(model.homes) { home in
            let homeRooms = model.rooms.filter { $0.homeId == home.id }
            ManagementSection(title: home.name, palette: palette, onDismissSwipe: dismissManagementSwipe) {
                ForEach(homeRooms) { room in
                    let delete = ManagementSwipeAction(label: "删除房间 " + room.name, symbol: "trash",
                                                       tint: .red, enabled: writable && !model.cards.contains { $0.device.roomId == room.id }) {
                        guard writable, !model.cards.contains(where: { $0.device.roomId == room.id }) else { return }
                        pendingDelete = DeleteTarget(id: room.id, name: room.name, kind: 1)
                    }
                    ManagementSwipeRow(id: "settings.editRoom." + room.id, openedRow: $openedManagementRow,
                                       palette: palette, enabled: rowsAvailable,
                                       actions: [delete], onTap: { if writable { editor = .room(home.id, room) } }) {
                        HStack {
                            Label(room.name, systemImage: "square.grid.2x2")
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }.frame(minHeight: 44)
                    }
                }
                if homeRooms.isEmpty {
                    Text("暂无房间").modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissManagementSwipe))
                }
            }
        }
        if model.homes.isEmpty { Text("请先创建家庭。").modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissManagementSwipe)) }
    }
    @ViewBuilder private var devices: some View {
        loadNotice
        PendingSetupSection(diagnostics: diagnostics, started: started, homes: model.homes, list: pendingSetups,
                            openedRow: $openedManagementRow) {
            await model.load()
        }
        ForEach(model.homes) { home in
            let homeCards = model.cards.filter { $0.device.homeId == home.id }
            ManagementSection(title: home.name, palette: palette, onDismissSwipe: dismissManagementSwipe) {
                ForEach(homeCards) { card in
                    let unbind = ManagementSwipeAction(label: "解除绑定 " + card.device.name, symbol: "link",
                                                       tint: .red, enabled: writable) {
                        guard writable else { return }
                        pendingDelete = DeleteTarget(id: card.id, name: card.device.name, kind: 2)
                    }
                    ManagementSwipeRow(id: "settings.editDevice." + card.id, openedRow: $openedManagementRow,
                                       palette: palette, enabled: rowsAvailable,
                                       actions: [unbind], onTap: { if writable { editor = .device(card.device) } }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(card.device.name).foregroundStyle(palette.primary)
                                Text(model.rooms.first { $0.id == card.device.roomId }?.name ?? "未分配房间").font(.caption).foregroundStyle(palette.secondary)
                            }.frame(minHeight: 44)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                }
                if homeCards.isEmpty {
                    Text("暂无设备").modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissManagementSwipe))
                }
            }
        }
        if model.homes.isEmpty && started { Text("请先创建家庭。").modifier(ManagementNotice(palette: palette, onDismissSwipe: dismissManagementSwipe)) }
    }
    private var serverCheckMessage: String {
        switch server.state {
        case .idle: return "尚未测试连接"
        case .checking: return "正在检查 HTTPS 服务"
        case .reachable: return "健康检查通过"
        case .failed: return "连接失败，请检查地址、网络及证书"
        }
    }
    private func studioCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(HomeCardSurface(palette: palette))
    }
    private func studioHeading(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.secondary)
            .accessibilityAddTraits(.isHeader)
    }
    private func studioHero<Content: View>(symbol: String, caption: String, title: String, state: String,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: symbol).font(.title2).foregroundStyle(palette.accent)
                    .frame(width: 48, height: 48)
                    .background(palette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                Spacer(minLength: 8)
                Text(state).font(.caption.weight(.medium)).foregroundStyle(palette.secondary)
                    .padding(8).background(palette.accent.opacity(0.10), in: Capsule())
            }
            Text(caption).font(.caption.weight(.semibold)).foregroundStyle(palette.secondary)
            Text(title).font(.title.bold()).foregroundStyle(palette.primary)
            content()
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(palette.accent.opacity(0.14)) }
    }
    private func studioLink(_ title: String, detail: String, symbol: String, action: String,
                            perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(palette.accent)
                    .frame(width: 36, height: 36)
                    .background(palette.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.primary)
                    Text(detail).font(.caption).foregroundStyle(palette.secondary)
                }
                Spacer(minLength: 4)
                Text(action).font(.subheadline.weight(.medium)).foregroundStyle(palette.accent)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func studioFeedback(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(palette.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("settingsFeedback")
    }
    @ViewBuilder private var connection: some View {
        studioHero(symbol: "wifi", caption: "当前连接 · " + (model.isDemo ? "测试演示" : activeOrigin == nil ? "未配置" : "真实服务"),
                   title: activeOrigin == nil ? "未配置服务" : "远端服务",
                   state: diagnosticAction == .remote ? "验证中" : remoteFeedback == "验证成功" ? "验证通过" : "待验证") {
            if let activeOrigin { Text(activeOrigin).font(.subheadline).foregroundStyle(palette.secondary).textSelection(.enabled) }
            Button {
                guard let diagnostics else { return }
                runDiagnostic(.remote, refreshIfNeeded: true) {
                    try await diagnostics.checkRemote()
                    return "验证成功"
                }
            } label: {
                RequestActionLabel(title: "验证当前远端服务", busy: diagnosticAction == .remote)
            }.buttonStyle(StableRequestButtonStyle(busy: diagnosticAction == .remote)).disabled(diagnostics == nil || !started || diagnosticBusy)

            studioFeedback(remoteFeedback ?? "仅验证身份与家庭读取，不控制设备")
        }
        studioHeading("连接配置")
        studioCard {
            studioLink("远端服务地址", detail: configured && savedOrigin != (activeOrigin ?? "") ? "下次启动生效" : activeOrigin == nil ? "尚未配置" : "与当前连接一致", symbol: "server.rack", action: "编辑") { connectionEditor = .remote }
            if let status { studioFeedback(status) }
        }
        studioCard {
            studioLink("局域网设备", detail: lanFeedback ?? "校验设备 ID 与证书指纹", symbol: "network", action: "配置") { connectionEditor = .lan }
                .disabled(diagnostics == nil || !started)
        }
        studioHeading("诊断与帮助")
        studioCard {
            studioLink("权限检查与连接模式", detail: "局域网访问 · 网络连接说明", symbol: "info.circle", action: "") { onHelp() }
        }
    }
    private func connectionSheet(_ kind: ConnectionEditor) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if kind == .remote {
                        Text("测试并保存后，下次启动生效。不会迁移现有身份或设备。").font(.subheadline).foregroundStyle(palette.secondary)
                        studioCard {
            Text("HTTPS 服务地址").font(.subheadline)
            TextField("https://公网IP/soil", text: $server.draft)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().frame(minHeight: 44)
                .accessibilityLabel("HTTPS 服务地址")
                .disabled(server.checking)
            Button { scanningServer = true } label: {
                Label("扫描服务二维码", systemImage: "qrcode.viewfinder").frame(minHeight: 44)
            }
            .accessibilityIdentifier("settings.scanServerQR")
            .disabled(server.checking)
            Button { Task { await server.test() } } label: {
                RequestActionLabel(title: "测试连接", busy: server.checking)
            }.buttonStyle(StableRequestButtonStyle(busy: server.checking)).disabled(server.candidate == nil || server.checking)
            Text(serverCheckMessage).font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.serverCheckResult")
            Text("仅检查 /healthz，不发送现有身份或 Token。局域网服务可能触发系统访问提示。")
                .font(.caption).foregroundStyle(.secondary)
            Button("保存服务地址") { confirmServer = true }.frame(minHeight: 44).disabled(!server.canSave)
            if activeOrigin != nil || !savedOrigin.isEmpty {
                Button("清除服务地址") { confirmDisconnect = true }.frame(minHeight: 44).disabled(server.checking)
            }

                        }
                    } else {
                        Text("校验证书指纹与设备 ID 后保存。").font(.subheadline).foregroundStyle(palette.secondary)
                        studioCard {
            if diagnostics != nil && started {
                Picker("设备", selection: $lanDevice) {
                    Text("选择设备").tag(String?.none)
                    ForEach(model.cards) { card in Text(card.device.name).tag(Optional(card.id)) }
                }.frame(minHeight: 44).disabled(diagnosticBusy)
                Text("内网 IP 或 .local 主机名").font(.subheadline)
                TextField("192.168.1.100", text: $lanHost)
                    .accessibilityLabel("局域网地址")
                    .textInputAutocapitalization(.never).autocorrectionDisabled().frame(minHeight: 44).disabled(diagnosticBusy)
                Button {
                    guard let id = lanDevice, let diagnostics else { return }
                    let host = lanHost
                    runDiagnostic(.lan, refreshIfNeeded: true) {
                        try await diagnostics.attachLAN(deviceID: id, host: host)
                        return "局域网地址已验证并保存"
                    }
                } label: {
                    RequestActionLabel(title: "验证并保存局域网地址", busy: diagnosticAction == .lan)
                }.buttonStyle(StableRequestButtonStyle(busy: diagnosticAction == .lan)).disabled(lanDevice == nil || SetupInput.lanOrigin(lanHost) == nil || diagnosticBusy || !writable)
                Text("校验证书指纹及设备 ID 后才保存。此操作可能触发系统局域网授权提示。").font(.caption).foregroundStyle(.secondary)
            }
                            if let lanFeedback { studioFeedback(lanFeedback) }
                        }
                    }
                }.padding(16)
            }
            .background(palette.background)
            .navigationTitle(kind == .remote ? "远端服务地址" : "局域网设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { connectionEditor = nil } label: { SheetActionLabel(title: "完成", symbol: "checkmark") }.accessibilityLabel("完成").disabled(server.checking || diagnosticBusy) } }
            .sheet(isPresented: $scanningServer) {
                ServerQRScanView { value in
                    guard server.applyScannedAddress(value) else { return false }
                    status = "已识别服务地址，请测试连接后保存。"
                    return true
                }
            }
            .alert("保存服务地址？", isPresented: $confirmServer) {
                Button("保存，下次启动生效") {
                    guard server.canSave, let url = server.verified else { return }
                    savedOrigin = url.absoluteString; configured = true
                    status = "已保存。重新打开 App 后自动连接新服务，无需手动连接。旧服务身份和设备不会被删除。"
                    connectionEditor = nil
                }
                Button("取消", role: .cancel) {}
            } message: { Text("不同服务使用独立身份。不会把现有 Token、设备或家庭迁移至新服务。") }
            .alert("清除服务地址？", isPresented: $confirmDisconnect) {
                Button("保存，下次启动生效", role: .destructive) {
                    savedOrigin = ""; configured = true
                    status = "已清除服务地址，下次启动生效。真实服务身份仍保留。"
                    connectionEditor = nil
                }
                Button("取消", role: .cancel) {}
            } message: { Text("不会删除远端家庭、设备或身份。") }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(server.checking || diagnosticBusy)
    }
    @ViewBuilder private var identitySection: some View {
        studioHero(symbol: "checkmark.shield", caption: "安装实例身份", title: "本机签名身份",
                   state: diagnosticAction == .verifyIdentity ? "验证中" : identityFeedback == "身份验证及远端读取成功" ? "验证通过" : identity == nil ? "尚未读取" : "已读取") {
            Text("由系统 Keychain 保存，无需账号登录").font(.subheadline).foregroundStyle(palette.secondary)
            Button {
                guard let diagnostics else { return }
                runDiagnostic(.verifyIdentity, failure: "身份验证失败，请检查网络或服务") {
                    identity = try await diagnostics.verifyIdentity()
                    return "身份验证及远端读取成功"
                }
            } label: {
                RequestActionLabel(title: "验证当前身份", busy: diagnosticAction == .verifyIdentity)
            }.buttonStyle(StableRequestButtonStyle(busy: diagnosticAction == .verifyIdentity)).disabled(diagnostics == nil || !started || diagnosticBusy)
            studioFeedback(identityFeedback ?? "验证远端身份及读取权限")
        }
        studioHeading("身份凭证")
        studioCard {
            HStack {
                Text("公钥 SHA-256 指纹").font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
            Button {
                guard let diagnostics else { return }
                runDiagnostic(.localIdentity, failure: "无法读取 Keychain 身份") {
                    identity = try await diagnostics.identity()
                    return identity == nil ? "尚未生成身份" : "已读取本地身份"
                }
            } label: {
                RequestActionLabel(title: "读取", busy: diagnosticAction == .localIdentity)
            }.buttonStyle(StableRequestButtonStyle(busy: diagnosticAction == .localIdentity)).disabled(diagnostics == nil || diagnosticBusy)

            }
            Text(identity?.fingerprint ?? "尚未读取").font(.footnote.monospaced())
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .padding(12).background(palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            LabeledContent("本地会话记录", value: identity.map { $0.sessionStored ? "已保存（不代表有效）" : "无" } ?? "尚未读取")
                .font(.subheadline)
            studioFeedback(localFeedback ?? "私钥与 Token 不展示、不导出")
        }
        studioHeading("身份安全")
        studioCard {
            Label("身份恢复暂不可用", systemImage: "exclamationmark.shield").font(.headline).foregroundStyle(palette.warning)
            Text("当前协议尚未提供身份迁移、备份或恢复机制。不要删除 App 的 Keychain 身份；丢失身份可能无法访问原家庭。")
                .font(.subheadline).foregroundStyle(palette.secondary)
        }
    }
    private var permissions: some View {
        Section("按需授权") {
            Button("局域网与摄像头帮助", action: onHelp).frame(minHeight: 44)
            Button("打开系统 App 设置", action: openAppSettings).frame(minHeight: 44)
            Text("摄像头仅在扫码时申请；局域网用于实际连接设备。无需位置、蓝牙或通知权限。").font(.caption).foregroundStyle(.secondary)
        }
        .modifier(StudioRowTheme())
    }
    private var about: some View {
        Section("Smart Home") {
            LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
            LabeledContent("外观", value: appearance.title)
            LabeledContent("最低系统", value: "iOS / iPadOS 17")
            Text("智能浇水设备 · Smart Home Studio 1.0").foregroundStyle(.secondary)
            Button("使用帮助", action: onHelp).frame(minHeight: 44)
        }
        .modifier(StudioRowTheme())
    }
    private func setDiagnosticFeedback(_ action: DiagnosticAction, _ message: String) {
        switch action {
        case .remote: remoteFeedback = message
        case .localIdentity: localFeedback = message
        case .verifyIdentity: identityFeedback = message
        case .lan: lanFeedback = message
        }
    }
    private func runDiagnostic(_ action: DiagnosticAction, refreshIfNeeded: Bool = false,
                               failure: String = "未能确认验证结果，请检查网络、权限及设备身份后重试。",
                               _ work: @escaping @MainActor () async throws -> String) {
        guard !diagnosticBusy else { return }
        diagnosticAction = action
        Task {
            defer { diagnosticAction = nil }
            do {
                let result = try await work()
                setDiagnosticFeedback(action, result)
                // Read-only diagnostics do not reload the entire home list unless recovery is needed.
                if refreshIfNeeded && started && (model.phase != .ready || model.refreshFailed) { await model.load() }
            } catch { setDiagnosticFeedback(action, failure) }
        }
    }
}

// A local preference only: no network requests, model reloads or navigation resets.
private struct AppearanceOptionsView: View {
    @Binding var selection: AppAppearance
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Section {
            ForEach(AppAppearance.allCases) { option in
                Button {
                    selection = option
                } label: {
                    HStack {
                        Label(option.title, systemImage: option.symbol)
                        Spacer(minLength: 8)
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .opacity(selection == option ? 1 : 0)
                            .accessibilityHidden(true)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(StudioRowTheme())
                .accessibilityIdentifier("appearance." + option.rawValue)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        } header: {
            Text("显示模式")
        } footer: {
            Text("选择后立即生效，并自动保存。跟随系统会使用设备当前的外观设置。")
        }
        Section {
            LabeledContent("当前外观", value: scheme == .dark ? "深色" : "浅色")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("当前外观")
                .accessibilityValue(scheme == .dark ? "深色" : "浅色")
                .modifier(StudioRowTheme())
                .accessibilityIdentifier("appearance.effective")
        }
    }
}

// Shared by device management and the device detail page.
struct DeviceLocationEditor: View {
    let model: HomeStudioModel
    let device: Device
    @State private var name: String
    @State private var homeID: String
    @State private var roomID: String?
    @State private var busy = false
    @State private var result: SettingsResult?
    @Environment(\.dismiss) private var dismiss

    init(model: HomeStudioModel, device: Device) {
        self.model = model; self.device = device
        let homeName = model.homes.first { $0.id == device.homeId }?.name ?? "未分配家庭"
        let roomName = model.rooms.first { $0.id == device.roomId && $0.homeId == device.homeId }?.name
        _name = State(initialValue: SetupInput.deviceNameDraft(device.name, homeName: homeName, roomName: roomName))
        _homeID = State(initialValue: device.homeId)
        _roomID = State(initialValue: device.roomId)
    }

    private var availableRooms: [Room] {
        model.rooms.filter { $0.homeId == homeID }.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
    }
    private func homeName(_ id: String) -> String {
        model.homes.first { $0.id == id }?.name ?? "未分配家庭"
    }

    private func roomName(_ id: String?) -> String? {
        model.rooms.first { $0.id == id }?.name
    }

    private func changeHome(_ newID: String) {
        guard newID != homeID else { return }
        name = SetupInput.relocatedDeviceName(name, oldHome: homeName(homeID), oldRoom: roomName(roomID),
                                              newHome: homeName(newID), newRoom: nil)
        homeID = newID
        roomID = nil
    }

    private func changeRoom(_ newID: String?) {
        guard newID != roomID else { return }
        name = SetupInput.relocatedDeviceName(name, oldHome: homeName(homeID), oldRoom: roomName(roomID),
                                              newHome: homeName(homeID), newRoom: roomName(newID))
        roomID = newID
    }

    private var canSave: Bool {
        !busy && result != .uncertain && model.canManageResources && SetupInput.validName(name) &&
        model.homes.contains { $0.id == homeID } &&
        (roomID == nil || availableRooms.contains { $0.id == roomID })
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("设备名称", text: $name).frame(minHeight: 44)
                    Picker("所属家庭", selection: Binding(get: { homeID }, set: changeHome)) {
                        ForEach(model.homes) { Text($0.name).tag($0.id) }
                    }.frame(minHeight: 44).accessibilityIdentifier("deviceLocation.home")
                    Picker("所属房间", selection: Binding(get: { roomID }, set: changeRoom)) {
                        Text("未分配房间").tag(String?.none)
                        ForEach(availableRooms) { Text($0.name).tag(Optional($0.id)) }
                    }.frame(minHeight: 44).accessibilityIdentifier("deviceLocation.room")
                    if availableRooms.isEmpty { Text("该家庭暂无房间，可暂不分配。").font(.caption).foregroundStyle(.secondary) }
                } header: { Text("设备信息") } footer: {
                    Text("仅调整设备名称与所属位置，保留原绑定、历史数据和养护配置。")
                }
                if let result { Text(settingsResultText(result)).foregroundStyle(.secondary) }
            }.disabled(busy)
                .modifier(StudioListTheme())
                .navigationTitle("编辑设备").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { SheetActionLabel(title: "取消", symbol: "xmark") }.accessibilityLabel("取消").disabled(busy) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            busy = true
                            Task {
                                let value = await model.manage(.moveDevice(device.id, name, homeID, roomID))
                                busy = false; result = value
                                if value == .saved { dismiss() }
                            }
                        } label: {
                            ToolbarSaveLabel(busy: busy)
                        }.accessibilityLabel("保存").accessibilityValue(busy ? "正在保存" : "").disabled(!canSave)
                    }
                }
        }.interactiveDismissDisabled(busy)
            .modifier(StudioCompactSheet(height: nil))
    }
}

private struct SettingsNameEditor: View {
    let title: String
    @State var name: String
    let rooms: [Room]
    @State var roomID: String?
    let showsRoom: Bool
    let save: (String, String?) async -> SettingsResult
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var result: SettingsResult?
    var body: some View {
        NavigationStack {
            Form {
                Text("名称").font(.subheadline)
                TextField("名称", text: $name).frame(minHeight: 44)
                if showsRoom {
                    Picker("房间", selection: $roomID) {
                        Text("未分配房间").tag(String?.none)
                        ForEach(rooms) { Text($0.name).tag(Optional($0.id)) }
                    }.frame(minHeight: 44)
                }
                if let result { Text(settingsResultText(result)).foregroundStyle(.secondary) }
            }.disabled(busy)
                .modifier(StudioListTheme())
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button { dismiss() } label: { SheetActionLabel(title: "取消", symbol: "xmark") }.accessibilityLabel("取消").disabled(busy) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            busy = true
                            Task {
                                let value = await save(name, roomID)
                                busy = false; result = value
                                if value == .saved { dismiss() }
                            }
                        } label: {
                            ToolbarSaveLabel(busy: busy)
                        }.accessibilityLabel("保存").accessibilityValue(busy ? "正在保存" : "").disabled(busy || !SetupInput.validName(name) || result == .uncertain)
                    }
                }
        }.interactiveDismissDisabled(busy)
    }
}
private struct SettingsDeleteView: View {
    let name: String
    let device: Bool
    let execute: () async -> SettingsResult
    @Environment(\.dismiss) private var dismiss
    @State private var disconnected = false
    @State private var busy = false
    @State private var result: SettingsResult?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(name).font(.headline)
                    if device {
                        Text("解除绑定会移除服务端设备记录及历史，不能保证设备停止运行，也不会恢复出厂设置。请先物理断开水泵及设备电源。")
                        Toggle("已断开设备及水泵电源", isOn: $disconnected).frame(minHeight: 44)
                    } else { Text("仅允许删除空家庭或空房间。此操作不可撤销。") }
                }
                if let result { Text(settingsResultText(result)).foregroundStyle(.secondary) }
            }.disabled(busy)
                .modifier(StudioListTheme())
                .navigationTitle(device ? "解除绑定" : "删除确认").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { SheetActionLabel(title: "取消", symbol: "xmark") }
                            .accessibilityLabel("取消")
                            .disabled(busy)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .destructive) {
                            guard !busy, !device || disconnected, result != .uncertain else { return }
                            busy = true
                            Task {
                                let value = await execute()
                                busy = false; result = value
                                if value == .saved { dismiss() }
                            }
                        } label: {
                            SheetActionLabel(title: device ? "确认解除绑定" : "确认删除",
                                             symbol: device ? "link" : "trash", busy: busy)
                        }
                        .tint(.red)
                        .accessibilityLabel(device ? "确认解除绑定" : "确认删除")
                        .accessibilityValue(busy ? "正在处理" : "")
                        .accessibilityIdentifier("settings.confirmDelete")
                        .disabled(busy || (device && !disconnected) || result == .uncertain)
                    }
                }
        }.interactiveDismissDisabled(busy)
    }
}
private func settingsResultText(_ result: SettingsResult) -> String {
    switch result {
    case .saved: return "操作已确认"
    case .invalid: return "输入无效或服务拒绝操作"
    case .conflict: return "存在关联数据或资源冲突，请刷新后处理"
    case .unavailable: return "当前无法操作，请等待刷新完成或重新连接"
    case .uncertain: return "结果尚未确认，请关闭并刷新列表；不要直接重复提交"
    }
}
