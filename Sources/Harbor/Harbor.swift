import SwiftUI

@main struct Harbor: App {
    @State private var model = Monitor(historyRoot: ChangeHistoryStore.root)
    @State private var ui = Workspace()
    @AppStorage("showHarborMenu") private var menu = false
    var body: some Scene {
        Window("mSense", id: "main") {
            Dashboard(model: model, ui: ui).frame(minWidth: 990, minHeight: 660)
        }.defaultSize(width: 1280, height: 840)
            .windowToolbarStyle(.unified)
            .commands { HarborCommands(model: model, ui: ui) }
        MenuBarExtra("mSense", systemImage: "shield.lefthalf.filled", isInserted: $menu) {
            MenuExtra(model: model, ui: ui)
        }.menuBarExtraStyle(.window)
    }
}

enum Sheet: Identifiable {
    case settings, migration, imports
    case edit(EditRequest)
    case service(Row, ServiceAction, ai: Bool = false)
    case about
    case firmware
    case vpn(VPNTask)
    case privacy
    var id: String {
        switch self {
        case .settings: "settings"
        case .migration: "migration"
        case .imports: "imports"
        case .edit(let req): req.id.uuidString
        case .service: "service"
        case .about: "about"
        case .firmware: "firmware"
        case .vpn(let task): "vpn-" + task.id
        case .privacy: "privacy"
        }
    }
}
@MainActor @Observable final class Workspace {
    var section: SectionID = .overview
    var query = ""
    var sheet: Sheet?
    /// The settings show an empty form for one more firewall.
    var adding = false
    func addFirewall() {
        adding = true
        sheet = .settings
    }
    var palette = false
    var inspected: Inspected? { didSet { if let inspected { lastInspected = inspected } } }
    @ObservationIgnored var lastInspected: Inspected?
    /// The assistant shares the side column with the details of a record.
    var assistant = false
    var choosingAI = false
    /// A question typed elsewhere, on its way to the assistant.
    var question: String?
    func ask(_ text: String? = nil) {
        palette = false
        inspected = nil
        question = text
        assistant = true
    }
    var findRequest = 0
    func inspect(_ section: SectionID, _ row: Row) {
        let item = Inspected(section: section, row: row)
        inspected = inspected == item ? nil : item
    }
    var ruleFilter: String = "Custom"
    var interface = ""
    var decision = ""
    var logFilter = ""
    var consolePath: String = "/"
    var findRule = ""
    @ObservationIgnored var migrationIndex: Int?
    func reviewMigration(_ row:Row) {
        migrationIndex = row.legacyIndex
        if row.flag("harbor_export"), let n = Int(row.firstValue("sequence")),n > 0 { migrationIndex = (n-1)/10 }
        sheet = .migration
    }
    var consoleID = UUID()
    var reload = UUID()
    func go(_ new: SectionID, query: String = "") {
        sheet = nil
        palette = false
        inspected = nil
        section = new
        self.query = query
        ruleFilter = "Custom"
        interface = ""
        decision = ""
        logFilter = ""
        reload = UUID()
    }
    func edit(_ request: EditRequest) {
        sheet = .edit(request)
    }
    func console(_ path: String, match: String = "") {
        findRule = match
        consolePath = path
        consoleID = UUID()
        go(.console)
    }
    func new(_ kind: Resource, seed: Row = [:]) {
        go(kind.section)
        edit(EditRequest(resource: kind, seed: seed))
    }
}

struct Dashboard: View {
    var model: Monitor
    var ui: Workspace
    @State private var browser = ConsoleSession()
    @State private var assistant = Assistant()
    @AppStorage("auto") private var auto = true
    @AppStorage("harborStyle") var style = Theme.standard
    @AppStorage(Accent.key) private var accentHex = Accent.standard
    @State private var ready = false
    @State private var showNotice = false
    @Environment(\.accessibilityReduceMotion) private var still
    var opening: some View {
        VStack(spacing: 16) {
            AppMark().scaleEffect(1.6).padding(14)
            ProgressView().controlSize(.small)
            Text("Opening mSense…").smallText()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    var sidebar: some View { Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 270) }
    var detail: some View {
            Group {
                if !ready {
                    opening
                } else if ui.section == .console {
                    ConsoleView(browser: browser)
                } else {
                    MainContent()
                }
            }
            .background {
                Ambient(tone: model.health.level == .good ? .accent : model.health.tone).ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.8), value: model.health.level)
            }
            .overlay(alignment: .bottom) { toast }
            .overlay(alignment: .bottomTrailing) {
                if ready && ui.section != .console && (!ui.assistant || ui.inspected != nil) {
                    AIButton().padding(20).transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            .animation(still ? nil : .snappy(duration: 0.25), value: ui.assistant)
            .navigationTitle(ui.section.rawValue)
            .navigationSubtitle(ui.section.subtitle)
            .toolbar { tools }
            .toolbarBackgroundVisibility(style == Theme.oled.rawValue ? .hidden : .automatic, for: Self.bar)
            .inspector(
                isPresented: Binding(
                    get: { ui.inspected != nil || ui.assistant },
                    set: { if !$0 { ui.inspected = nil; ui.assistant = false } })
            ) {
                SideColumn()
            }
    }
    static let bar = ToolbarPlacement.windowToolbar
    var body: some View {
        NavigationSplitView { sidebar } detail: { detail }
        .overlay {
            if ui.palette {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.22).ignoresSafeArea().onTapGesture { ui.palette = false }
                        .accessibilityHidden(true)
                    QuickSearch().padding(.top, 70).padding(.bottom, 12)
                }.transition(.opacity)
            }
        }
        .animation(still ? nil : .snappy(duration: 0.2), value: ui.palette)
        .tint(Color.accent)
        .modifier(Appearance(style: style))
        .sheet(item: Bindable(ui).sheet) { item in sheet(item).environment(assistant) }
        .modifier(Remembers(assistant: assistant, model: model))
        .environment(model).environment(ui).environment(assistant)
        .onChange(of: style) { Look.shared.sync() }
        .onChange(of: accentHex) { Look.shared.sync() }
        .onChange(of: model.profile.address) {
            browser.reset()
            startOver()
        }
        .onChange(of: model.live) {
            browser.reset()
            if ready { startOver() }
        }
        .task(id: model.notice) {
            if !model.notice.isEmpty {
                withAnimation(.snappy) { showNotice = true }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                withAnimation(.snappy) { showNotice = false }
                model.notice = ""
            }
        }
        .task(id: ui.reload) { if ready { await model.ensureLoaded(ui.section) } }
        .task {
            if CommandLine.arguments.contains("--migration-check") {
                await MigrationCheck.run()
                fflush(stdout)
                NSApplication.shared.terminate(nil)
                return
            }
            if !model.live && !model.previewMode && !CommandLine.arguments.contains("--demo") { await model.restore() }
            if CommandLine.arguments.contains("--check-connection") {
                await model.checkConnection()
                fflush(stdout)
                NSApplication.shared.terminate(nil)
                return
            }
            ready = true
            if !model.error.isEmpty { ui.sheet = .settings }
            var index = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                if auto && ui.sheet == nil && ui.section != .console {
                    index += 1
                    await model.tick(index)
                }
            }
        }
    }
}

extension Dashboard {
    /// Another firewall: back to the start.
    func startOver() {
        ui.go(.overview)
    }
    func sheet(_ item: Sheet) -> some View {
        Group {
            switch item {
            case .settings: ConnectionSheet(model: model, draft: model.profile)
            case .edit(let req): Editor(request: req)
            case .migration: MigrationSheet()
            case .imports: LegacyBrowser()
            case .service(let service, let action, let ai): ServiceSheet(service: service, action: action, ai: ai)
            case .about: Guide()
            case .firmware: FirmwareSheet()
            case .vpn(let task): VPNSheet(task: task)
            case .privacy: PrivacySheet()
            }
        }.environment(ui).environment(model).tint(Color.accent)
    }
    @ViewBuilder var toast: some View {
        if showNotice && !model.notice.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.lime)
                Text(model.notice).fontWeight(.medium).lineLimit(2)
                Button("Dismiss", systemImage: "xmark") { withAnimation { showNotice = false } }
                    .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(Color.dim)
            }.padding(.horizontal, 18).padding(.vertical, 12).glazed(.regular, in: .capsule)
                .padding(24).transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    @ViewBuilder private var newItems: some View {
        ForEach(Resource.allCases, id: \.self) { item in
            Button("New " + item.rawValue, systemImage: item.section.icon) { ui.new(item) }
                .disabled(model.editRestriction(item) != nil)
        }
        Button("New VPN", systemImage: SectionID.tunnels.icon) { ui.sheet = .vpn(.create) }
            .disabled(model.vpnBlocked)
    }

    @ToolbarContentBuilder var tools: some ToolbarContent {
        if !model.live {
            ToolbarItem {
                Button {
                    if model.previewMode { Task { await model.returnFromDemo() } } else { ui.sheet = .settings }
                } label: {
                    Label(model.previewMode ? "Leave demo" : "Demo", systemImage: "sparkles").labelStyle(.titleAndIcon)
                        .fontWeight(.semibold).foregroundStyle(Color.amber)
                }.help(
                    model.previewMode
                        ? "Sample data. Return to your firewall" : "Sample data. Connect your firewall")
            }
            ToolbarSpacer(.fixed)
        }
        if model.live {
            ToolbarItem {
                Button { Task { await model.reload() } } label: {
                    if model.fetching {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }.disabled(model.fetching || model.writing).help("Refresh  ⌘R")
            }
            ToolbarSpacer(.fixed)
        }
        ToolbarItem {
            Button("Quick search", systemImage: "sparkle.magnifyingglass") { ui.palette.toggle() }
                .help("Go anywhere  ⌘K")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            let kind = ui.section.resource ?? .rule
            let vpn = ui.section == .tunnels
            if (!vpn && model.editRestriction(kind) != nil) || (vpn && model.vpnBlocked) {
                Menu("New", systemImage: "plus") { newItems }
            } else {
            Menu {
                newItems
            } label: {
                Label(vpn ? "New VPN" : "New " + kind.rawValue, systemImage: "plus").labelStyle(.titleAndIcon).fontWeight(.semibold)
            } primaryAction: {
                if vpn { ui.sheet = .vpn(.create) } else { ui.new(kind) }
            }.help(vpn ? "Set up a VPN. Hold for more" : "New \(kind.rawValue). Hold for more")
            }
        }
    }
}

/// Keeps the assistant's conversations with the firewall they are about.
private struct Remembers: ViewModifier {
    let assistant: Assistant
    let model: Monitor
    func body(content: Content) -> some View {
        content.onChange(of: model.address, initial: true) { assistant.open(ChatStore(model.address)) }
            .onChange(of: model.completed) { assistant.settle(model) }
            .onChange(of: model.history.first?.date) { assistant.settle(model) }
    }
}

/// Applies the chosen theme.
struct Appearance: ViewModifier {
    let style: String
    func body(content: Content) -> some View {
        content.preferredColorScheme(Theme.scheme(style))
    }
}

struct HarborCommands: Commands {
    var model: Monitor
    var ui: Workspace
    @AppStorage("auto") private var auto = true
    @Environment(\.openWindow) private var openWindow
    private var blocked: Bool { ui.sheet != nil || model.writing }
    private func run(_ action: () -> Void) {
        openWindow(id: "main")
        action()
    }
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { run { ui.sheet = .settings } }.keyboardShortcut(",").disabled(blocked)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Rule") { run { ui.new(.rule) } }.keyboardShortcut("n").disabled(blocked || model.editRestriction(.rule) != nil)
            Menu("New") {
                ForEach(Resource.allCases.filter { $0 != .rule }, id: \.self) { kind in
                    Button("New " + kind.rawValue) { run { ui.new(kind) } }.disabled(model.editRestriction(kind) != nil)
                }
            }.disabled(blocked)
        }
        CommandGroup(after: .textEditing) {
            Button("Filter List") { ui.findRequest += 1 }.keyboardShortcut("f").disabled(
                blocked || !ui.section.filterable)
        }
        CommandGroup(before: .sidebar) {
            Button("Refresh") { Task { await model.reload() } }.keyboardShortcut("r").disabled(blocked || !model.live)
            Toggle("Refresh Automatically", isOn: $auto)
            Divider()
        }
        CommandMenu("Firewall") {
            FirewallItems(model: model, ui: ui) { run {} }.disabled(blocked)
        }
        CommandMenu("Go") {
            Button("Quick Search…") { run { ui.palette.toggle() } }.keyboardShortcut("k").disabled(blocked)
            Button("Ask AI") {
                run { if ui.assistant && ui.inspected == nil { ui.assistant = false } else { ui.ask() } }
            }.keyboardShortcut("j").disabled(blocked)
            Divider()
            ForEach(Array(SectionID.groups.flatMap { $0.1 }.enumerated()), id: \.element) { index, id in
                if index < 9 {
                    Button(id.rawValue) { run { ui.go(id) } }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1)))).disabled(blocked || model.pageBlocked(id))
                } else {
                    Button(id.rawValue) { run { ui.go(id) } }.disabled(blocked || model.pageBlocked(id))
                }
            }
        }
        CommandGroup(replacing: .help) {
            Button("mSense Guide") { run { ui.sheet = .about } }.disabled(blocked)
            Divider()
            Link("OPNsense Handbook", destination: URL(string: "https://docs.opnsense.org/manual.html")!)
            Link("Firewall Rule Guide", destination: URL(string: "https://docs.opnsense.org/manual/firewall.html")!)
        }
    }
}

struct Sidebar: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @State private var showConnection = false
    func count(_ id: SectionID) -> Int {
        guard let rows = model.rows[id] else { return 0 }
        return id == .rules ? model.customRules.count : id == .devices ? rows.count : 0
    }
    var body: some View {
        // Buttons rather than List selection, which always uses the system accent when focused.
        List {
            ForEach(SectionID.groups.indices, id: \.self) { index in
                Section(SectionID.groups[index].0) {
                    ForEach(SectionID.groups[index].1) { id in
                        let active = ui.section == id
                        Button { ui.go(id) } label: {
                            Label {
                                HStack {
                                    Text(id.rawValue).fontWeight(active ? .semibold : .regular).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if model.pageBlocked(id) {
                                        Image(systemName: "lock.fill").foregroundStyle(Color.amber)
                                    } else if let issue = model.issues[id] {
                                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.amber)
                                            .help(issue).accessibilityLabel("Unavailable")
                                    }
                                    if id == .system && model.update?.available == true {
                                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.ice)
                                            .help("Update available").accessibilityLabel("Update available")
                                    }
                                }
                            } icon: {
                                Image(systemName: id.icon).symbolRenderingMode(.hierarchical)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(model.pageBlocked(id))
                            .help(model.pageBlocked(id) ? "Unavailable. Check Settings → API access." : id.rawValue)
                            .badge(count(id)).listItemTint(Color.accent)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .listRowBackground(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(active ? Color.pick(0.18) : .clear).padding(.horizontal, 10))
                    }
                }
            }
        }.listStyle(.sidebar).oledBackdrop()
            .safeAreaBar(edge: .bottom, spacing: 0) { footer }.scrollEdgeEffectStyle(.soft, for: .bottom)
    }
    var footer: some View {
        HStack(spacing: 4) {
            Button { showConnection.toggle() } label: {
                HStack(spacing: 10) {
                    AppMark()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.live ? model.applianceName : "Demo network").font(.ui(13, .semibold))
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Circle().fill(model.live ? model.health.tone : Color.amber).frame(width: 7, height: 7)
                            Text(model.live ? status : "Sample data").smallText().lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Connection details")
                .popover(isPresented: $showConnection, arrowEdge: .trailing) { ConnectionCard() }
            Button("Settings", systemImage: "gearshape") { ui.sheet = .settings }.labelStyle(.iconOnly)
                .buttonStyle(.plain).foregroundStyle(Color.dim).frame(width: 26, height: 26)
                .contentShape(Rectangle()).help("Settings  ⌘,")
        }.padding(10).glazed(.regular, in: .rect(cornerRadius: 18)).padding(10)
    }
    var status: String {
        switch model.health.level {
        case .good: "Online"
        case .attention: "Needs attention"
        case .offline: "Not reachable"
        case .waiting: "Connecting…"
        }
    }
}

struct ConnectionCard: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @AppStorage("auto") private var auto = true
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                IconBox(name: model.live ? model.health.icon : "sparkles", tint: model.live ? model.health.tone : .amber, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.live ? model.health.headline : "You’re exploring a demo").titleFont(15)
                    Text(model.live ? model.health.detail : "Changes never reach a real firewall.").smallText()
                        .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.live {
                Divider()
                LabeledContent("Address", value: model.profile.address.replacingOccurrences(of: "https://", with: ""))
                    .textSelection(.enabled)
                LabeledContent("OPNsense", value: model.firmware.isEmpty ? "—" : model.firmware)
                LabeledContent("Updated", value: model.updated.formatted(date: .omitted, time: .standard))
                Toggle("Refresh automatically", isOn: $auto).toggleStyle(.switch).controlSize(.small)
                if model.firewalls.count > 1 {
                    Divider()
                    ForEach(model.firewalls) { FirewallRow(item: $0, small: true) { dismiss() } }
                }
            }
            Button {
                dismiss()
                if model.previewMode { Task { await model.returnFromDemo() } } else { ui.sheet = .settings }
            } label: {
                Text(model.live ? "Connection settings" : model.previewMode ? "Return to firewall" : "Connect firewall")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(Primary())
            if model.live {
                Button {
                    dismiss()
                    ui.addFirewall()
                } label: { Text("Add firewall").frame(maxWidth: .infinity) }.buttonStyle(Quiet()).disabled(!model.canSwitch)
            }
        }.font(.ui(12.5)).padding(18).frame(width: 300)
    }
}
