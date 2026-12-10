import SwiftUI
import UIKit
import SmartHomeCore

enum StudioSection: String, CaseIterable, Identifiable {
    case home, automation, settings
    var id: Self { self }
    var title: String {
        switch self { case .home: return "家庭"; case .automation: return "自动化"; case .settings: return "设置" }
    }
    var symbol: String {
        switch self { case .home: return "house"; case .automation: return "bolt"; case .settings: return "gearshape" }
    }
}

struct HomeStudioRoot: View {
    let model: HomeStudioModel
    let setupFactory: (@MainActor () -> any SetupService)?
    let localAccess: LocalAccessGate
    let diagnostics: (any SettingsDiagnostics)?
    let activeOrigin: String?
    @State private var settingsCategory: SettingsCategory = .homes
    @State private var settingsPath: [SettingsCategory] = []
    private struct HelpPresentation: Identifiable {
        let id = UUID()
        let model: LANPermissionModel
    }
    @State private var permissionModel: LANPermissionModel?
    @State private var helpPresentation: HelpPresentation?
    @AppStorage("welcomeGuideDismissed.v1") private var welcomeDismissed = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase
    @State private var section: StudioSection = .home
    @State private var selectedID: String?
    @State private var phonePath: [String] = []
    @State private var automationPath: [String] = []
    @AppStorage("favoriteDeviceIDs.v1") private var favoritesStorage = Data()
    @State private var showingAdd = false
    @State private var refreshAfterSetup = false
    @State private var pendingWater: WaterConfirmation?
    private struct WaterConfirmation {
        let id: String
        let name: String
        let seconds: Int
    }
    @State private var showingCreateHome = false
    @State private var newHomeName = ""

    // A previously confirmed service configuration is sufficient to connect.
    private var hasService: Bool { model.isDemo || activeOrigin != nil }
    private var palette: HomePalette { HomePalette(scheme: scheme, contrast: contrast) }
    private var regular: Bool { sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad }
    private var selectedCard: HomeDeviceCard? {
        guard let selectedID, let card = model.card(selectedID), card.device.homeId == model.selectedHomeID else { return nil }
        return card
    }
    var body: some View {
        Group {
            if regular { tablet }
            else { phone }
        }
        .tint(palette.accent)
        .task(id: scenePhase) {
            guard scenePhase == .active, hasService else { return }
            // Returning from Wi-Fi settings during a sheet must not reload the
            // existing home list behind it. The setup completion owns its refresh.
            if !showingAdd && helpPresentation == nil {
                await model.load()
            } else if model.phase == .ready {
                await model.refreshReadings()
            }
            // Read-only foreground polling keeps pump feedback current without
            // disabling controls through repeated full snapshot loads.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(model.hasActiveWatering ? 1 : 2)) } catch { return }
                if Task.isCancelled { return }
                await model.refreshReadings()
            }
        }
        .sheet(item: $helpPresentation) { presentation in
            WelcomePermissionView(model: presentation.model, isDemo: model.isDemo) {
                guard hasService else { return }
                Task {
                    if model.phase == .ready && !model.refreshFailed {
                        await model.refreshReadings()
                    } else {
                        await model.load()
                    }
                }
            }.presentationDetents([.large])
        }
        .onChange(of: regular) { _, wide in
            if wide {
                if section == .home { selectedID = phonePath.last }
                if section == .automation { selectedID = automationPath.last }
                if section == .settings, let category = settingsPath.last { settingsCategory = category }
            } else {
                if section == .home { phonePath = selectedCard.map { [$0.id] } ?? [] }
                if section == .automation { automationPath = selectedCard.map { [$0.id] } ?? [] }
                if section == .settings { settingsPath = [settingsCategory] }
            }
        }
        .onChange(of: model.selectedHomeID) { _, _ in selectedID = nil; phonePath = []; automationPath = []; pendingWater = nil }
        .sheet(isPresented: $showingAdd, onDismiss: {
            guard refreshAfterSetup else { return }
            refreshAfterSetup = false
            Task { await model.load() }
        }) {
            if let home = model.selectedHome, let setupFactory {
                SetupStudioView(service: setupFactory(), homeID: home.id, homeName: home.name, rooms: model.rooms, isDemo: model.isDemo) {
                    refreshAfterSetup = true
                }
                .presentationDetents([.large])
            } else {
                NavigationStack {
                    ContentUnavailableView("请先创建家庭", systemImage: "house", description: Text("设备必须绑定到一个家庭。"))
                        .navigationTitle("添加设备")
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { showingAdd = false } } }
                }
            }
        }
        .alert("创建家庭", isPresented: $showingCreateHome) {
            TextField("家庭名称", text: $newHomeName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                let name = newHomeName
                Task { await model.createHome(name: name) }
            }.disabled(!SetupInput.validName(newHomeName))
        } message: { Text(model.isDemo ? "当前为演示模式，不会创建远端家庭。" : "将在远端服务中创建家庭。") }
        .confirmationDialog("开始浇水？", isPresented: Binding(get: { pendingWater != nil }, set: { if !$0 { pendingWater = nil } }), titleVisibility: .visible) {
            if let confirmation = pendingWater {
                Button("为 \(confirmation.name) 浇水 \(confirmation.seconds) 秒") {
                    pendingWater = nil
                    Task { await model.water(deviceID: confirmation.id, enabled: true, duration: confirmation.seconds) }
                }
            }
            Button("取消", role: .cancel) { pendingWater = nil }
        } message: {
            Text("仅发送一次限时浇水指令，设备负责安全停止。")
        }
    }
    private var phone: some View {
        TabView(selection: $section) {
            NavigationStack(path: $phonePath) {
                overview
                    .navigationDestination(for: String.self) { id in
                        previewDetail(id)
                    }
            }
            .tabItem { Label(StudioSection.home.title, systemImage: StudioSection.home.symbol) }
            .tag(StudioSection.home)
            NavigationStack(path: $automationPath) {
                automationOverview
                    .navigationDestination(for: String.self) { id in previewDetail(id) }
            }
            .tabItem { Label(StudioSection.automation.title, systemImage: StudioSection.automation.symbol) }
            .tag(StudioSection.automation)
            NavigationStack(path: $settingsPath) {
                SettingsMenu(selected: nil, onSelect: { settingsPath.append($0) })
                    .navigationDestination(for: SettingsCategory.self) { category in settingsDetail(category) }
            }
                .tabItem { Label(StudioSection.settings.title, systemImage: StudioSection.settings.symbol) }
                .tag(StudioSection.settings)
        }
    }
    private var tablet: some View {
        NavigationSplitView {
            List(selection: Binding<StudioSection?>(get: { section }, set: { value in
                if let value { section = value; selectedID = nil }
            })) {
                Section("智能家居") {
                    ForEach(StudioSection.allCases) { item in
                        Label(item.title, systemImage: item.symbol).frame(minHeight: 44).accessibilityIdentifier("studioSection." + item.rawValue).tag(item)
                    }
                }
                if !model.homes.isEmpty {
                    Section("我的家庭") {
                        ForEach(model.homes) { home in
                            Button {
                                model.selectHome(home.id); section = .home
                            } label: {
                                Label(home.name, systemImage: model.selectedHomeID == home.id ? "checkmark.circle.fill" : "house")
                                    .frame(minHeight: 44)
                            }.accessibilityAddTraits(model.selectedHomeID == home.id ? .isSelected : [])
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Smart Home")
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 300)
        } content: {
            if section == .settings { SettingsMenu(selected: settingsCategory, onSelect: { settingsCategory = $0 }) }
            else if section == .automation { automationOverview }
            else { overview }
        } detail: {
            if section == .settings { settingsDetail(settingsCategory).id(settingsCategory) }
            else if let card = selectedCard { previewDetail(card.id) }
            else {
                ContentUnavailableView("选择设备", systemImage: "square.grid.2x2", description: Text("选择设备查看详情或调整养护设置。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.background)
            }
        }
        .navigationSplitViewStyle(.balanced)
    }
    private var favoriteIDs: Set<String> {
        Set((try? JSONDecoder().decode([String].self, from: favoritesStorage)) ?? [])
    }
    private func toggleFavorite(_ id: String) {
        var ids = favoriteIDs
        if !ids.insert(id).inserted { ids.remove(id) }
        if let data = try? JSONEncoder().encode(ids.sorted()) { favoritesStorage = data }
    }
    private var automationOverview: some View {
        AutomationOverview(model: model, palette: palette) { id in
            if regular { selectedID = id }
            else { automationPath.append(id) }
        }
        .navigationTitle("自动化")
        .navigationBarTitleDisplayMode(.large)
    }
    private var overview: some View {
        HomeOverview(model: model, palette: palette, favoriteIDs: favoriteIDs, selectedID: regular ? selectedID : nil,
                     onOpen: { id in
                         if regular { selectedID = id }
                         else { phonePath.append(id) }
                     }, onWater: { id in
                         if model.card(id)?.canStop == true { Task { await model.water(deviceID: id, enabled: false) } }
                         else if model.startAllowed(id), let card = model.card(id), let config = card.appliedConfig {
                             pendingWater = WaterConfirmation(id: id, name: card.device.name, seconds: ManualWaterDuration.resolved(for: id, maximum: config.maxPumpDurationSeconds))
                         }
                     }, onAdd: { showingAdd = true },
                     onCreate: { newHomeName = ""; showingCreateHome = true },
                     hasService: hasService,
                     onConfigure: {
                         section = .settings
                         settingsCategory = .connection
                         settingsPath = [.connection]
                     },
                     showWelcome: !welcomeDismissed,
                     onDismissWelcome: { welcomeDismissed = true },
                     onHelp: showHelp)
            .navigationTitle(model.selectedHome?.name ?? "家庭")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if model.homes.count > 1 && !regular {
                        Menu {
                            ForEach(model.homes) { home in
                                Button {
                                    model.selectHome(home.id)
                                } label: {
                                    Label(home.name, systemImage: model.selectedHomeID == home.id ? "checkmark" : "house")
                                }
                            }
                        } label: {
                            Label("切换家庭", systemImage: "house").labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("切换家庭")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: showHelp) {
                        Label("使用帮助", systemImage: "questionmark.circle").labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("使用帮助")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingAdd = true } label: {
                        Label("添加设备", systemImage: "plus").labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("添加设备").disabled(!hasService || model.selectedHome == nil || model.managing)
                }
            }
    }
    private func showHelp() {
        // A sheet item carries its non-optional model when presented. A separate
        // Boolean and optional payload can capture nil during first presentation.
        let permission = permissionModel ?? LANPermissionModel(probe: BonjourPermissionProbe(), gate: localAccess)
        permissionModel = permission
        helpPresentation = HelpPresentation(model: permission)
    }
    private func previewDetail(_ id: String) -> some View {
        DeviceStudioView(model: model, deviceID: id, palette: palette, isFavorite: favoriteIDs.contains(id), onFavorite: { toggleFavorite(id) }).id(id)
    }
    private func settingsDetail(_ category: SettingsCategory) -> some View {
        SettingsDetail(category: category, model: model, diagnostics: diagnostics, activeOrigin: activeOrigin,
                       started: hasService, onHelp: showHelp, onAdd: { showingAdd = true })
    }
}

private struct HomeOverview: View {
    let model: HomeStudioModel
    let palette: HomePalette
    let favoriteIDs: Set<String>
    let selectedID: String?
    let onOpen: (String) -> Void
    let onWater: (String) -> Void
    let onAdd: () -> Void
    let onCreate: () -> Void
    let hasService: Bool
    let onConfigure: () -> Void
    let showWelcome: Bool
    let onDismissWelcome: () -> Void
    let onHelp: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var category: AccessoryCategory?
    private var categories: [AccessoryCategory] { AccessoryCategory.allCases.filter { kind in model.visibleCards.contains { $0.device.category == kind } } }
    private var favoriteCards: [HomeDeviceCard] { model.visibleCards.filter { favoriteIDs.contains($0.id) && (category == nil || $0.device.category == category) } }

    private var columns: [GridItem] {
        if dynamicType.isAccessibilitySize || sizeClass == .compact { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: 260), spacing: 12, alignment: .top)]
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                if model.isDemo {
                    Label("演示模式 · 不控制真实设备", systemImage: "info.circle")
                        .font(.caption.weight(.medium)).foregroundStyle(palette.secondary)
                        .accessibilityIdentifier("demoMode")
                }
                if showWelcome {
                    WelcomeGuideCard(palette: palette, isDemo: model.isDemo, onDismiss: onDismissWelcome, onHelp: onHelp)
                }
                if !hasService {
                    ContentUnavailableView {
                        Label("尚未配置服务", systemImage: "house")
                    } description: {
                        Text("请先配置真实服务地址，保存后下次启动自动连接家庭和设备。")
                    } actions: {
                        Button("配置服务", action: onConfigure)
                            .buttonStyle(.borderedProminent).frame(minHeight: 44)
                    }
                } else {
                 if model.managementResult == .uncertain {
                    Label("上次操作结果尚未确认，请刷新核对，勿重复提交。", systemImage: "info.circle")
                        .font(.subheadline).foregroundStyle(palette.warning)
                } else if model.managementResult == .invalid || model.managementResult == .conflict {
                    Label("上次管理操作未成功，请检查输入或关联数据。", systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(palette.warning)
                }
                if model.refreshFailed {
                    Label("刷新失败，显示上次记录", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                        .font(.subheadline).foregroundStyle(palette.warning)
                    Button { Task { await model.load() } } label: {
                        RequestActionLabel(title: "重新加载", busy: model.refreshing)
                    }.buttonStyle(StableRequestButtonStyle(busy: model.refreshing)).disabled(model.refreshing)
                }
                switch model.phase {
                case .idle, .loading:
                    ProgressView("正在连接服务并加载家庭").frame(maxWidth: .infinity, minHeight: 120)
                case .failed:
                    ContentUnavailableView {
                        Label("无法加载家庭", systemImage: "exclamationmark.triangle")
                    } description: { Text("请检查服务地址和网络后重试。如果服务位于局域网，可能需要在系统设置允许局域网访问。") } actions: {
                        Button("重试") { Task { await model.load() } }
                            .buttonStyle(.borderedProminent).frame(minHeight: 44)
                        Button("使用帮助", action: onHelp).frame(minHeight: 44)
                    }
                case .ready:
                    if model.homes.isEmpty {
                        ContentUnavailableView {
                            Label("开始你的智能家庭", systemImage: "house")
                        } description: { Text("创建家庭后，可以按房间管理设备。") } actions: {
                            Button("创建家庭", action: onCreate).buttonStyle(.borderedProminent).frame(minHeight: 44).disabled(model.managing || model.refreshing)
                                
                        }
                    } else {
                        summary
                        if !model.visibleCards.isEmpty { categoryPicker }
                        if model.visibleCards.isEmpty {
                            ContentUnavailableView {
                                Label("暂无设备", systemImage: "square.grid.2x2")
                            } description: { Text("添加智能设备，将它分配到对应的房间。") } actions: {
                                Button("添加设备", action: onAdd).buttonStyle(.borderedProminent).frame(minHeight: 44)
                            }
                        } else {
                            if !favoriteCards.isEmpty {
                                VStack(alignment: .leading, spacing: 12) {
                                    Label("常用设备", systemImage: "star.fill")
                                        .font(.title2.weight(.semibold)).foregroundStyle(palette.primary)
                                        .accessibilityAddTraits(.isHeader)
                                    grid(favoriteCards, favorite: true)
                                }
                            }
                            ForEach(model.groups.filter { group in group.cards.contains { category == nil || $0.device.category == category } }) { group in
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(group.room?.name ?? "未分配房间")
                                        .font(.title2.weight(.semibold)).foregroundStyle(palette.primary)
                                        .accessibilityAddTraits(.isHeader)
                                    grid(group.cards.filter { category == nil || $0.device.category == category })
                                }
                            }
                        }
                    }
                }
                }
            }
            .padding(16)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(palette.background)
        .transaction { $0.animation = nil }
        .refreshable { if hasService { await model.load() } }
        .onChange(of: model.selectedHomeID) { _, _ in category = nil }
        .onChange(of: categories) { _, kinds in if let category, !kinds.contains(category) { self.category = nil } }
    }
    private var categoryPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryButton(nil, title: "全部", symbol: "square.grid.2x2")
                ForEach(categories) { kind in categoryButton(kind, title: kind.title, symbol: kind.symbol) }
            }
        }
    }
    private func categoryButton(_ kind: AccessoryCategory?, title: String, symbol: String) -> some View {
        Button { category = kind } label: {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium))
                .padding(.horizontal, 10).frame(minHeight: 44)
                .background(category == kind ? palette.accent.opacity(0.16) : Color.clear, in: Capsule())
        }.buttonStyle(.plain).foregroundStyle(category == kind ? palette.accent : palette.secondary)
            .accessibilityAddTraits(category == kind ? .isSelected : [])
    }
    private var summary: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("家庭概况").font(.headline).foregroundStyle(palette.primary).accessibilityAddTraits(.isHeader)
            if dynamicType.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) { summaryItems }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) { summaryItems }
                    VStack(alignment: .leading, spacing: 12) { summaryItems }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(HomeCardSurface(palette: palette))
    }
    @ViewBuilder private var summaryItems: some View {
        stat("设备", count: model.visibleCards.count, symbol: "square.grid.2x2", color: palette.primary)
        stat("在线", count: model.onlineCount, symbol: "checkmark.circle", color: palette.accent)
        stat("待关注", count: model.attentionCount, symbol: "exclamationmark.circle", color: palette.warning)
    }
    private func stat(_ name: String, count: Int, symbol: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(count.formatted()).font(.title.weight(.semibold)).monospacedDigit().foregroundStyle(color)
            Label(name, systemImage: symbol).font(.subheadline).foregroundStyle(palette.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(count.formatted())
    }
    private func grid(_ cards: [HomeDeviceCard], favorite: Bool = false) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(cards) { card in
                HomeDeviceCardView(card: card, palette: palette, feedback: model.feedback[card.id],
                                   busy: model.isBusy(card.id), startAllowed: model.startAllowed(card.id),
                                   wateringBlockedReason: model.wateringStartBlockedReason(card.id),
                                   refreshing: model.refreshing, selected: selectedID == card.id,
                                   open: { onOpen(card.id) }, water: { onWater(card.id) },
                                   onPower: { capability, value in Task { await model.setProperty(deviceID: card.id, capability: capability, value: value) } },
                                   powerAllowed: { capability, value in model.canSetProperty(deviceID: card.id, capability: capability, value: value) },
                                   favorite: favorite)
            }
        }
    }
}
