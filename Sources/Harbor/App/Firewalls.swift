import SwiftUI

/// The saved firewalls as menu items, with a check mark at the open one.
struct FirewallItems: View {
    var model: Monitor
    var ui: Workspace
    /// Runs before an item does its work, such as bringing the window up.
    var first: () -> Void = {}
    var body: some View {
        Picker(
            "Firewall",
            selection: Binding<Profile.ID?>(
                get: { model.live ? model.profile.id : nil },
                set: { id in
                    guard let id else { return }
                    first()
                    Task { await model.open(id) }
                })
        ) {
            ForEach(model.firewalls) { Text(model.label($0)).tag(Profile.ID?.some($0.id)) }
        }.pickerStyle(.inline).labelsHidden().disabled(!model.canSwitch)
        Divider()
        Button("Add Firewall…", systemImage: "plus") {
            first()
            ui.addFirewall()
        }.disabled(!model.canSwitch)
    }
}

/// One saved firewall in a list. A tap opens it.
struct FirewallRow: View {
    @Environment(Monitor.self) private var model
    let item: Profile
    var small = false
    /// Lines the text up with rows that have a bigger picture.
    var lead: CGFloat?
    var opened: () -> Void = {}
    var body: some View {
        let open = model.live && item.id == model.profile.id
        Button {
            guard !open else { return }
            opened()
            Task { await model.open(item.id) }
        } label: {
            HStack(spacing: lead == nil ? 12 : 13) {
                Image(systemName: open ? "checkmark.circle.fill" : "circle").font(.ui(small ? 14 : 17))
                    .foregroundStyle(open ? Color.accent : Color.dim.opacity(0.6)).frame(width: lead).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: small ? 1 : 3) {
                    Text(item.title).fontWeight(open ? .semibold : .medium).lineLimit(1)
                    if item.title != item.id { Text(item.id).smallText().lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: 0)
            }.frame(minHeight: Touch.size(small ? 26 : 32, 38)).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!open && !model.canSwitch)
            .accessibilityAddTraits(open ? .isSelected : []).accessibilityHint(open ? "" : "Opens this firewall")
    }
}

/// Every saved firewall in the settings: open, rename, forget or add one.
struct FirewallList: View {
    @Environment(Monitor.self) private var model
    let add: () -> Void
    let forget: (Profile) -> Void
    @State private var renaming: Profile?
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: Touch.size(10, 12)) {
            HStack {
                Text(model.firewalls.count > 1 ? "Your firewalls" : "Your firewall").titleFont(15)
                Spacer()
                Button("Add", systemImage: "plus", action: add).buttonStyle(Quiet(small: true)).fixedSize()
                    .accessibilityLabel("Add a firewall")
            }
            ForEach(model.firewalls) { item in
                if item != model.firewalls.first { Divider() }
                HStack(spacing: 8) {
                    FirewallRow(item: item)
                    Menu {
                        Button("Rename", systemImage: "pencil") {
                            name = item.name ?? item.known ?? ""
                            renaming = item
                        }
                        Button("Forget firewall", systemImage: "trash", role: .destructive) { forget(item) }
                    } label: { Image(systemName: "ellipsis").accessibilityLabel("Options for \(item.title)") }
                        .menuIndicator(.hidden).menuGlass(round: true).fixedSize()
                }
            }
            if !model.canSwitch {
                Text(model.updating ? "You can switch when the update is finished." : "You can switch when the current change is finished.")
                    .smallText()
            }
        }.panel()
            .alert("Rename firewall", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { item in
                TextField(item.known ?? item.id, text: $name)
                Button("Save") { model.rename(item.id, name) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Only mSense uses this name. Leave it empty to use the firewall’s own.")
            }
    }
}
