import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

enum VPNTask {
    case create, bringIn
    case edit(VPNTunnel)
    case device(VPNTunnel)
    case rename(VPNTunnel, VPNPeer)
    var id: String {
        switch self {
        case .create: "create"
        case .bringIn: "import"
        case .edit(let tunnel): "edit-" + tunnel.id
        case .device(let tunnel): "device-" + tunnel.id
        case .rename(_, let peer): "rename-" + peer.id
        }
    }
}

struct VPNSheet: View {
    @Environment(Monitor.self) private var model
    @Environment(Workspace.self) private var ui
    let task: VPNTask
    @State private var name = ""
    @State private var host = ""
    @State private var port = ""
    @State private var network = ""
    @State private var dns = ""
    @State private var everything = false
    @State private var advanced = false
    @State private var text = ""
    @State private var choosing = false
    @State private var issue = ""
    @State private var busy = false
    /// The finished file for a new device. It holds the only copy of its private key.
    @State private var file: String?
    private var title: String {
        switch task {
        case .create: "Set up VPN"
        case .bringIn: "Import a VPN file"
        case .edit: "Edit VPN"
        case .device: file == nil ? "Add a device" : name + " is ready"
        case .rename: "Rename device"
        }
    }
    private var done: String {
        switch task {
        case .create: "Create VPN"
        case .bringIn: "Import"
        case .edit, .rename: "Save"
        case .device: "Add device"
        }
    }
    private var short: Bool { if case .rename = task { true } else { false } }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).titleFont(20)
                Text(model.address).smallText()
            }
            if let file {
                ready(file)
            } else {
                switch task {
                case .create, .edit: tunnelFields
                case .bringIn: importFields
                case .device: deviceFields
                case .rename: field("Name", $name, "iPhone")
                }
                if !issue.isEmpty { Notice(message: issue, icon: "exclamationmark.triangle.fill", tint: .coral) }
                ActionBar {
                    if busy { ProgressView().controlSize(.small) }
                    RowSpacer()

                    Button("Cancel") { ui.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
                    Button(done) { Task { await run() } }.keyboardShortcut(.defaultAction).buttonStyle(Primary())
                }
            }
        }.disabled(busy).sheetFit(500, padding: 24, height: 640, short: short)
            .interactiveDismissDisabled(busy || file != nil)
            .onAppear(perform: fill)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    let open = url.startAccessingSecurityScopedResource()
                    defer { if open { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url)
                    guard data.count < 65_536, let content = String(data: data, encoding: .utf8) else {
                        throw Problem("Choose a WireGuard .conf file.")
                    }
                    text = content
                    if name.isEmpty { name = VPNInput.name(url.deletingPathExtension().lastPathComponent) }
                    issue = ""
                } catch { issue = error.localizedDescription }
            }
    }
    private func fill() {
        guard name.isEmpty && port.isEmpty else { return }
        switch task {
        case .create:
            let taken = Set((model.vpn?.tunnels ?? []).map { $0.name.lowercased() })
            name = ["Home", "Home-2", "Home-3"].first { !taken.contains($0.lowercased()) } ?? ""
            port = model.suggestedPort
            network = model.suggestedNetwork
            dns = model.suggestedDNS
            if let address = model.wanAddress, address.reach == .open { host = IPv4Network.text(address.address) }
        case .edit(let tunnel):
            name = tunnel.name
            port = tunnel.port
            network = tunnel.addresses.joined(separator: ", ")
            dns = tunnel.dns
            host = VPNInput.split(tunnel.endpoint).host
        case .device(let tunnel): host = VPNInput.split(tunnel.endpoint).host
        case .rename(_, let peer): name = peer.name
        case .bringIn: break
        }
    }

    // MARK: Forms

    private func field(_ label: String, _ value: Binding<String>, _ hint: String, note: String = "") -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.ui(13, .medium))
            TextField(hint, text: value).inputStyle().accessibilityLabel(label)
            if !note.isEmpty { Text(note).smallText().fixedSize(horizontal: false, vertical: true) }
        }
    }
    @ViewBuilder private var tunnelFields: some View {
        field("Name", $name, "Home")
        field(
            "Address of your home on the internet", $host, "home.example.com",
            note: "A domain name or public IP address. If your provider changes your address, use a dynamic DNS name.")
        if case .create = task, let address = model.wanAddress, address.reach != .open {
            Notice(
                message: address.reach == .shared
                    ? "Your internet provider shares one public address between customers (your firewall has \(IPv4Network.text(address.address))). Devices outside can’t reach a VPN at home until you ask the provider for your own public address."
                    : "Your firewall is behind another router (its address is \(IPv4Network.text(address.address))). Forward UDP port \(port) on that router to the firewall.",
                icon: "exclamationmark.triangle.fill", tint: .amber)
        }
        DisclosureGroup(isExpanded: $advanced) {
            VStack(alignment: .leading, spacing: 14) {
                field("Port", $port, "51820")
                field(
                    "VPN network", $network, "10.10.10.1/24",
                    note: "The firewall’s own address in the VPN. It must not overlap another network.")
                field("DNS server for devices", $dns, "192.168.1.1")
            }.padding(.top, 12)
        } label: {
            Text("More settings").fontWeight(.medium)
        }
        if case .edit = task {
            Text(
                "Devices keep the settings they were added with. After changing the address, port or network, remove and add them again."
            ).smallText()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private var deviceFields: some View {
        field("Name", $name, "iPhone")
        if host.isEmpty || !hadHost {
            field(
                "Address of your home on the internet", $host, "home.example.com",
                note: "A domain name or public IP address.")
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Use the VPN for").font(.ui(13, .medium))
            GlassTabs(
                items: [.init(id: false, title: "Home network"), .init(id: true, title: "All traffic")],
                selection: $everything, fill: true)
            Text(
                everything
                    ? "Everything this device does online goes through your firewall."
                    : "Only traffic to your home network uses the VPN. Everything else stays direct."
            ).smallText().fixedSize(horizontal: false, vertical: true)
        }
    }
    private var hadHost: Bool { if case .device(let tunnel) = task { !tunnel.endpoint.isEmpty } else { true } }
    @ViewBuilder private var importFields: some View {
        field("Name", $name, "Provider")
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Configuration").font(.ui(13, .medium))
                Spacer()
                Button("Choose file", systemImage: "folder") { choosing = true }.buttonStyle(Quiet())
            }
            TextEditor(text: $text).font(.ui(12, design: .monospaced)).scrollContentBackground(.hidden)
                .padding(8).frame(height: 170).fieldSurface(Color.soft.opacity(0.75)).accessibilityLabel(
                    "Configuration text")
            Text(
                "Choose the .conf file or paste its text. It contains a private key, which goes only to your firewall."
            ).smallText()
                .fixedSize(horizontal: false, vertical: true)
        }
        if let parsed = try? VPNFile(text), parsed.takesEverything {
            Notice(
                message:
                    "This file covers all internet traffic. mSense adds the connection without rerouting your network. To send traffic through it, assign the interface and add a gateway in the console."
            )
        }
    }

    // MARK: Result

    @ViewBuilder private func ready(_ file: String) -> some View {
        VStack(spacing: 14) {
            if let code = Self.code(file) {
                Image(decorative: code, scale: 1).interpolation(.none).resizable().scaledToFit().frame(
                    width: 230, height: 230
                )
                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityElement().accessibilityLabel("QR code for the WireGuard app")
            }
            Text("On the new device, open the WireGuard app, tap + and scan this code.").multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity)
        Notice(
            message: "This is the only time the code is shown. It gives access to your network, so don’t share it.",
            icon: "key.fill", tint: .amber)
        ActionBar {
            ShareLink(item: VPNDocument(name: name, text: file), preview: SharePreview(name + ".conf")) {
                Label("Share file", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(Quiet())
            RowSpacer()
            Button("Done") { ui.sheet = nil }.keyboardShortcut(.defaultAction).buttonStyle(Primary())
        }
    }
    static func code(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }

    // MARK: Saving

    private func run() async {
        guard !busy else { return }
        issue = ""
        busy = true
        defer { busy = false }
        do {
            switch task {
            case .create: try await create()
            case .edit(let tunnel): try await save(tunnel)
            case .bringIn: try await bringIn()
            case .device(let tunnel): return try await add(to: tunnel)
            case .rename(_, let peer): try await rename(peer)
            }
            ui.sheet = nil
        } catch { issue = error.localizedDescription }
    }
    private func checkedName(besides own: String = "") throws -> String {
        let clean = VPNInput.name(name)
        guard !clean.isEmpty else { throw Problem("Enter a name.") }
        let taken = (model.vpn?.tunnels ?? []).flatMap { [($0.id, $0.name)] + $0.peers.map { ($0.id, $0.name) } }
        guard !taken.contains(where: { $0.0 != own && $0.1.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw Problem("“\(clean)” is already in use.")
        }
        return clean
    }
    private func checkedFields(besides own: VPNTunnel?) throws -> Row {
        let clean = try checkedName(besides: own?.id ?? "")
        let address = host.clean
        guard VPNInput.host(address) else {
            throw Problem("Enter a domain name or public IP address for your home, without https:// or a port.")
        }
        guard VPNInput.port(port.clean) else { throw Problem("The port must be between 1 and 65535.") }
        guard !(model.vpn?.tunnels ?? []).contains(where: { $0.id != own?.id && $0.port == port.clean }) else {
            throw Problem("Another VPN already uses port \(port.clean).")
        }
        let changed = network.csv != own?.addresses
        if changed {
            guard let range = IPv4Network(network.csv.first ?? ""), range.bits <= 30,
                network.csv.allSatisfy({ $0.contains("/") && Change.addressFamily($0) != nil })
            else {
                throw Problem("Enter the VPN network like 10.10.10.1/24.")
            }
            guard range.address != range.base, range.address != range.last else {
                throw Problem(
                    "Use an address inside the network, such as \(IPv4Network.text(range.base + 1))/\(range.bits).")
            }
            let others =
                model.homeNetworks + [model.wanAddress].compactMap { $0 }
                + (model.vpn?.tunnels ?? []).filter { $0.id != own?.id }.flatMap {
                    $0.addresses.compactMap(IPv4Network.init)
                }
            guard !others.contains(where: { $0.overlaps(range) }) else {
                throw Problem("The VPN network overlaps a network you already use.")
            }
        }
        guard dns.csv.allSatisfy({ Change.addressFamily($0) != nil && !$0.contains("/") }) else {
            throw Problem("Enter the DNS server as an IP address.")
        }
        return [
            "name": clean, "port": port.clean, "tunneladdress": network.csv.joined(separator: ","),
            "endpoint": VPNInput.endpoint(address, port.clean), "peer_dns": dns.csv.joined(separator: ","),
        ]
    }
    private func create() async throws {
        let fields = try checkedFields(besides: nil)
        let keys = VPNKeys()
        try await model.changeVPN(
            "Created VPN " + fields.field("name"),
            "Port " + fields.field("port") + " · " + fields.field("tunneladdress")
        ) { state in
            state.enabled = true
            state.tunnels.append(
                VPNTunnel(
                    id: UUID().uuidString, name: fields.field("name"), port: fields.field("port"),
                    addresses: fields.field("tunneladdress").csv,
                    instance: String(state.tunnels.count), publicKey: keys.open, endpoint: fields.field("endpoint"),
                    dns: fields.firstValue("peer_dns"), up: true))
        } _: { client in
            try await client.create(
                fields.merging(["enabled": "1", "privkey": keys.secret, "pubkey": keys.open, "disableroutes": "0"]) {
                    _, new in new
                })
        }
        if model.live { await model.refresh(only: [.interfaces, .rules]) }
    }
    private func save(_ tunnel: VPNTunnel) async throws {
        // An outgoing connection has no address of its own at home.
        let fields =
            tunnel.outgoing && host.clean.isEmpty
            ? ["name": try checkedName(besides: tunnel.id)] : try checkedFields(besides: tunnel)
        try await model.changeVPN("Changed VPN " + fields.field("name"), "WireGuard VPN") { state in
            guard let i = state.tunnels.firstIndex(where: { $0.id == tunnel.id }) else { return }
            state.tunnels[i].name = fields.field("name")
            guard fields["port"] != nil else { return }
            state.tunnels[i].port = fields.field("port")
            state.tunnels[i].addresses = fields.field("tunneladdress").csv
            state.tunnels[i].endpoint = fields.field("endpoint")
            state.tunnels[i].dns = fields.firstValue("peer_dns")
        } _: { client in
            try await client.change(tunnel: tunnel.id, fields)
            try await client.apply()
        }
    }
    private func bringIn() async throws {
        let clean = try checkedName()
        let parsed = try VPNFile(text)
        try await model.changeVPN("Imported VPN " + clean, parsed.peers.first?.host ?? "") { state in
            state.enabled = true
            state.tunnels.append(
                VPNTunnel(
                    id: UUID().uuidString, name: clean, port: parsed.port, addresses: parsed.addresses,
                    instance: String(state.tunnels.count), up: true,
                    peers: parsed.peers.map {
                        VPNPeer(id: UUID().uuidString, name: clean, addresses: $0.allowed, host: $0.host, port: $0.port)
                    }))
        } _: {
            try await $0.bringIn(parsed, name: clean)
        }
        text = ""
    }
    private func rename(_ peer: VPNPeer) async throws {
        let clean = try checkedName(besides: peer.id)
        let links = model.links(peer)
        try await model.changeVPN("Renamed " + peer.name, clean, demo: { $0.edit(peer.id) { $0.name = clean } }) {
            client in
            try await client.change(peer: peer.id, tunnels: links, ["name": clean])
            try await client.apply()
        }
    }
    private func add(to old: VPNTunnel) async throws {
        let clean = try checkedName()
        let home = host.clean
        guard VPNInput.host(home) else {
            throw Problem("Enter a domain name or public IP address for your home, without https:// or a port.")
        }
        // Someone may have added a device since this sheet opened, so take the address from a fresh reading.
        await model.readVPN()
        guard let tunnel = model.vpn?.tunnels.first(where: { $0.id == old.id }) else {
            throw Problem("This VPN no longer exists.")
        }
        guard !tunnel.publicKey.isEmpty, VPNInput.port(tunnel.port) else {
            throw Problem("This VPN has no key or port. Check it in the console.")
        }
        guard let network = tunnel.network, let free = network.free(besides: tunnel.peers.flatMap(\.addresses)) else {
            throw Problem("There’s no free IPv4 address left in this VPN’s network.")
        }
        let keys = VPNKeys()
        let shared = VPNKeys.shared()
        let endpoint = VPNInput.endpoint(home, tunnel.port)
        let allowed = everything ? ["0.0.0.0/0", "::/0"] : model.homeNetworks.map(\.cidr) + [network.cidr]
        try await model.changeVPN("Added " + clean, "Device of " + tunnel.name + " · " + free) { state in
            if let i = state.tunnels.firstIndex(where: { $0.id == tunnel.id }) {
                state.tunnels[i].peers.append(
                    VPNPeer(id: UUID().uuidString, name: clean, addresses: [free + "/32"], publicKey: keys.open))
            }
        } _: { client in
            if tunnel.endpoint.isEmpty { try await client.change(tunnel: tunnel.id, ["endpoint": endpoint]) }
            _ = try await client.addPeer(
                ["enabled": "1", "name": clean, "pubkey": keys.open, "psk": shared, "tunneladdress": free + "/32"],
                tunnel: tunnel.id)
            try await client.apply()
        }
        name = clean
        file = VPNFile.device(
            keys: keys, address: free + "/32", dns: tunnel.dns, server: tunnel.publicKey, shared: shared,
            allowed: allowed, endpoint: endpoint)
    }
}

/// Written to disk only when the person shares it.
struct VPNDocument: Transferable {
    let name: String
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: UTType(filenameExtension: "conf") ?? .plainText) { Data($0.text.utf8) }
            .suggestedFileName { $0.name + ".conf" }
    }
}
