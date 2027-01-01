#if DEBUG && os(iOS)
import SwiftUI
import UserNotifications

/// Opens one page with sample data for screenshots: --shot rules. Not part of a release build.
@MainActor enum Shots {
    /// The overview as it looks with a firewall connected.
    static let posing = CommandLine.arguments.contains("--shot")
    private static let block = #"""
        {"message":"I suggest one rule on **IoT** that stops the TV before any other rule applies. Its apps and updates stop working too.","read":[],"actions":[{"kind":"add","target":"rule","id":"","reason":"Blocks everything the TV sends through the firewall.","fields":[{"name":"description","value":"Block living room TV"},{"name":"action","value":"block"},{"name":"interface","value":"opt2"},{"name":"direction","value":"in"},{"name":"source_net","value":"192.168.30.23"},{"name":"destination_net","value":"any"},{"name":"sequence","value":"50"}]}]}
        """#
    private static let limit = #"{"message":"I suggest a **20 Mbit/s** download limit for your NAS. Traffic within your LAN stays at full speed.","read":[],"actions":[{"kind":"add","target":"limit","id":"","reason":"Keeps the NAS from using up your internet connection.","fields":[{"name":"address","value":"192.168.1.25"},{"name":"download","value":"20"}]}]}"#
    private static let usage = #"{"message":"You downloaded **42.6 GB** yesterday, the most this week.","read":["traffic"],"actions":[]}"#
    private static var beat: UIWindow?
    /// The simulator's recorder drops frames while nothing moves. Two points in the screen's rounded-off corner never stop.
    private static func pulse() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
        window.windowLevel = .alert + 1
        window.isUserInteractionEnabled = false
        window.isHidden = false
        let blink = CABasicAnimation(keyPath: "backgroundColor")
        blink.fromValue = UIColor.black.cgColor
        blink.toValue = UIColor.white.cgColor
        blink.duration = 0.5
        blink.autoreverses = true
        blink.repeatCount = .infinity
        blink.isRemovedOnCompletion = false
        window.layer.add(blink, forKey: "beat")
        beat = window
    }
    static func stage(ui: Workspace, model: Monitor, assistant: Assistant) async {
        let words = CommandLine.arguments
        guard words.contains("--demo"), let at = words.firstIndex(of: "--shot"), at + 1 < words.count else { return }
        switch words[at + 1] {
        case "rules": ui.go(.rules)
        case "devices": ui.go(.devices)
        case "vpn": ui.go(.tunnels)
        case "limits": ui.go(.limits)
        case "limit": ui.sheet = .limit(LimitRequest(address: "192.168.1.25", down: 20_000))
        case "settings": ui.sheet = .settings
        case "update": ui.sheet = .firmware
        case "device": ui.inspect(.devices, Demo.devices[5])
        case "film":
            pulse()
            model.firmware = "26.1"
            model.update?.version = "26.1"
            Shelf.settings.set(true, forKey: "posing")
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            // Ready to be asked, for the recordings: the questions are typed by hand.
            try? await Task.sleep(for: .seconds(1))
            assistant.reset()
            UserDefaults.standard.set("custom", forKey: AIProvider.key)
            UserDefaults.standard.set(true, forKey: AIProvider.custom.consentKey)
            // Asked to work right away, so the rule comes switched on.
            let usage = usage
            let now = block.replacingOccurrences(of: #""fields":["#, with: #""fields":[{"name":"enabled","value":"1"},"#)
            assistant.answer = { _, prompt in
                try? await Task.sleep(for: .seconds(1.2))
                return prompt.content.contains("How much did I download") ? usage : now
            }
        case "ask", "usage", "slow":
            // The saved conversations open first.
            try? await Task.sleep(for: .seconds(1))
            assistant.reset()
            UserDefaults.standard.set("custom", forKey: AIProvider.key)
            UserDefaults.standard.set(true, forKey: AIProvider.custom.consentKey)
            let first = words[at + 1] == "ask"
            let slow = words[at + 1] == "slow"
            assistant.answer = { _, _ in slow ? limit : first ? block : usage }
            assistant.send(
                slow ? "Limit the download speed of my NAS to 20 Mbit/s" : first ? "Block the living room TV from the internet" : "How much did I download yesterday?",
                provider: .custom, model: model, page: "Devices")
            while assistant.busy { try? await Task.sleep(for: .milliseconds(50)) }
            ui.ask()
        default: break
        }
    }
}
#endif
