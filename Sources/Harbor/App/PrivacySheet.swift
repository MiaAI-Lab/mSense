import SwiftUI

// Written by AppStore/pages.py, which also makes the web page. Change the text there.
struct PrivacySheet: View {
    @Environment(Workspace.self) private var ui
    static let updated = "29 December 2026"
    static let intro = "mSense is a remote control for your own OPNsense firewall. There is no mSense account and no mSense server. The developer receives none of your data."
    static let parts: [(title: String, text: String)] = [
        ("What stays on your Mac",
            "Your firewall’s address, API key and secret are kept in your Mac’s Keychain. Settings and Ask AI conversations are kept in the app’s own storage, with up to 100 conversations for each firewall. The latest 200 change results per firewall can include network addresses, configuration values and errors. Change history and conversations are left out of Time Machine backups."),
        ("Your firewall",
            "The app talks directly to the firewall you enter. It reads its state, and changes settings only when you confirm a change. Opening the OPNsense Console shows your firewall’s own web interface."),
        ("Ask AI",
            "Ask AI is optional and sends nothing until you set it up and agree. With each question, the app sends your question, the conversation, and a copy of your firewall settings to the AI you chose: rules, aliases, NAT and DNS entries, the state of your network, and the names and local addresses of your devices. The live log, DHCP leases and daily traffic totals are sent only when a question needs them. Your API key and secret, passwords and VPN keys are never sent. The provider or server you choose handles this data under its own privacy policy, so choose one you trust to protect it."),
        ("Local network",
            "Local network access is used to reach your firewall and your own AI model."),
        ("No tracking",
            "The app has no analytics, no advertising and no third-party code. If you choose to share diagnostics with developers in your device’s settings, Apple may send the developer anonymous crash reports."),
        ("Deleting your data",
            "Forget firewall in Settings deletes the saved login, change history and conversations about that firewall. You can delete single conversations at any time. To stop using an AI, choose another one or stop asking questions: nothing is sent without a question. To delete what an AI provider has already received, contact that provider."),
        ("Contact",
            "Ask privacy questions through the mSense support page. If this policy changes, the new version appears here with a new date."),
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Privacy policy").titleFont(20)
                Spacer()
                Button("Done") { ui.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(Quiet())
            }
            Text(Self.intro).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            ForEach(Self.parts, id: \.title) { part in
                VStack(alignment: .leading, spacing: 5) {
                    Text(part.title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    Text(part.text).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("Last updated: " + Self.updated).smallText()
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            .sheetFit(560, padding: 26, height: 760)
    }
}
