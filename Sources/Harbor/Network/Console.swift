import SwiftUI
import UniformTypeIdentifiers
import WebKit

enum ConsoleRoute {
    static let choices: [(String, String)] = [
        ("Dashboard", "/"), ("Legacy rules", "/firewall_rules.php"), ("Rules", "/ui/firewall/filter/"),
        ("Aliases", "/ui/firewall/alias/"), ("Destination NAT", "/ui/firewall/d_nat/"),
        ("Source NAT", "/ui/firewall/source_nat/"), ("Interfaces", "/ui/interfaces/overview/"),
        ("Configuration backups", "/diag_backup.php"), ("Firmware", "/ui/core/firmware/"),
    ]
    static func legacy(_ row: Row, interfaces: [Row]) -> String {
        let label = row.firstValue("interface")
        var name = interfaces.first {
            [$0["description"], $0["identifier"], $0["device"]].compactMap { $0 }.contains {
                $0.caseInsensitiveCompare(label) == .orderedSame
            }
        }?["identifier"]
        if row.flag("floating") || label.csv.count > 1 { name = "FloatingRules" }
        if name == nil && ["lan", "wan"].contains(label.lowercased()) { name = label.lowercased() }
        guard let name, name.range(of: "^[A-Za-z0-9_]+$", options: .regularExpression) != nil else {
            return "/firewall_rules.php"
        }
        return "/firewall_rules.php?if=" + name
    }
    static func allowed(_ url: URL, origin: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == origin.host?.lowercased()
            && (url.port ?? 443) == (origin.port ?? 443) && url.user == nil && url.password == nil
    }
}

@MainActor
final class ConsoleSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    @Published var loading = false
    @Published var message = ""
    @Published var hasBack = false
    @Published var hasForward = false
    @Published var current = ""
    @Published var match = ""
    @Published var found = false
    var web: WKWebView?
    func locate() {
        guard !match.isEmpty, let web else { return }
        let options = WKFindConfiguration()
        options.caseSensitive = false
        options.wraps = true
        web.find(match, configuration: options) { [weak self] result in
            self?.found = result.matchFound
        }
    }
    private var origin: URL?
    private var trust: Trust?
    private var target: UUID?
    func reset() {
        web?.stopLoading()
        web?.navigationDelegate = nil
        web?.uiDelegate = nil
        web = nil
        target = nil
        current = ""
        origin = nil
        trust = nil
        message = ""
    }
    func open(_ path: String, profile: Profile, identifier: UUID) {
        guard let base = try? profile.origin(), let url = URL(string: path, relativeTo: base)?.absoluteURL,
            ConsoleRoute.allowed(url, origin: base)
        else {
            message = "Invalid console address."
            return
        }
        if base != origin || trust?.pin != profile.pin || web == nil {
            reset()
            origin = base
            trust = Trust(profile.pin)
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            let view = WKWebView(frame: .zero, configuration: config)
            view.navigationDelegate = self
            view.uiDelegate = self
            view.allowsBackForwardNavigationGestures = true
            web = view
        }
        if target != identifier {
            target = identifier
            message = ""
            loading = true
            web?.load(URLRequest(url: url))
        }
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url, let origin, ConsoleRoute.allowed(url, origin: origin) else {
            if navigationAction.targetFrame?.isMainFrame != false {
                message = "mSense blocked a link outside this firewall."
            }
            decisionHandler(.cancel)
            return
        }
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        if navigationAction.targetFrame == nil {
            decisionHandler(.cancel)
            webView.load(navigationAction.request)
            return
        }
        decisionHandler(.allow)
    }
    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        guard let url = navigationResponse.response.url, let origin, ConsoleRoute.allowed(url, origin: origin) else {
            decisionHandler(.cancel)
            return
        }
        let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(
            forHTTPHeaderField: "Content-Disposition")
        decisionHandler(
            !navigationResponse.canShowMIMEType || disposition?.lowercased().contains("attachment") == true
                ? .download : .allow)
    }
    func webView(
        _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard let origin, space.host.lowercased() == origin.host?.lowercased(), space.port == (origin.port ?? 443),
            let trust
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            trust.evaluate(challenge, completionHandler: completionHandler)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
        message = ""
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        hasBack = webView.canGoBack
        hasForward = webView.canGoForward
        current = webView.url?.path ?? ""
        if current.hasSuffix("firewall_rules.php") { locate() }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading = false
        if (error as NSError).code != NSURLErrorCancelled && (error as NSError).code != 102 {
            message =
                (trust?.observed ?? "").isEmpty
                ? error.localizedDescription : "The firewall certificate changed. Check the connection in Settings."
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        loading = false
        download.delegate = self
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        loading = false
        download.delegate = self
    }
    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        guard let origin, let url = response.url, ConsoleRoute.allowed(url, origin: origin) else {
            completionHandler(nil)
            return
        }
        let name = (suggestedFilename as NSString).lastPathComponent
        #if os(macOS)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.message =
                "Save a file from " + (origin.host ?? "OPNsense") + ". Configuration exports can contain secrets."
            panel.begin { result in completionHandler(result == .OK ? panel.url : nil) }
        #else
            do {
                let folder = Self.downloads.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
                let file = folder.appending(path: name.isEmpty ? "download" : name)
                saving[ObjectIdentifier(download)] = file
                completionHandler(file)
            } catch {
                message = error.localizedDescription
                completionHandler(nil)
            }
        #endif
    }
    #if os(iOS)
        /// Downloads wait here only until the share sheet closes.
        static let downloads = URL.temporaryDirectory.appending(path: "Console", directoryHint: .isDirectory)
        private var saving: [ObjectIdentifier: URL] = [:]
        func downloadDidFinish(_ download: WKDownload) {
            guard let file = saving.removeValue(forKey: ObjectIdentifier(download)) else { return }
            let discard = { _ = try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            guard let host = presenter() else {
                discard()
                return
            }
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            share.completionWithItemsHandler = { _, _, _, _ in discard() }
            share.popoverPresentationController?.sourceView = host.view
            share.popoverPresentationController?.sourceRect = CGRect(
                x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
            host.present(share, animated: true)
        }
        private func presenter() -> UIViewController? {
            var top = web?.window?.rootViewController
            while let next = top?.presentedViewController { top = next }
            return top
        }
        /// Every page dialog must be answered exactly once, even if it can't be shown.
        private func ask(
            _ text: String, input: String? = nil, cancel: Bool, answer: @escaping (Bool, String?) -> Void
        ) {
            guard let host = presenter() else {
                answer(false, nil)
                return
            }
            let box = UIAlertController(title: origin?.host ?? "OPNsense", message: text, preferredStyle: .alert)
            if let input { box.addTextField { $0.text = input } }
            if cancel { box.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in answer(false, nil) }) }
            box.addAction(
                UIAlertAction(title: "OK", style: .default) { [weak box] _ in answer(true, box?.textFields?.first?.text) })
            host.present(box, animated: true)
        }
        func webView(
            _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void
        ) { ask(message, cancel: false) { _, _ in completionHandler() } }
        func webView(
            _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
        ) { ask(message, cancel: true) { ok, _ in completionHandler(ok) } }
        func webView(
            _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
            initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void
        ) { ask(prompt, input: defaultText ?? "", cancel: true) { ok, text in completionHandler(ok ? text ?? "" : nil) } }
    #endif
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        #if os(iOS)
            if let file = saving.removeValue(forKey: ObjectIdentifier(download)) {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            }
        #endif
        if (error as NSError).code != NSURLErrorCancelled { message = error.localizedDescription }
    }
    #if os(macOS)
    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.message = "Choose a file for your OPNsense console."
        panel.begin { result in completionHandler(result == .OK ? panel.urls : nil) }
    }
    func alert(_ message: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = origin?.host ?? "OPNsense"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        return alert
    }
    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        alert(message).runModal()
        completionHandler()
    }
    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let prompt = alert(message)
        prompt.addButton(withTitle: "Cancel")
        completionHandler(prompt.runModal() == .alertFirstButtonReturn)
    }
    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void
    ) {
        let dialog = alert(prompt)
        let input = NSTextField(string: defaultText ?? "")
        input.frame = NSRect(x: 0, y: 0, width: 310, height: 25)
        dialog.accessoryView = input
        dialog.addButton(withTitle: "Cancel")
        completionHandler(dialog.runModal() == .alertFirstButtonReturn ? input.stringValue : nil)
    }
    #endif
}

#if os(macOS)
    struct ConsoleHost: NSViewRepresentable {
        let view: WKWebView
        func makeNSView(context: Context) -> WKWebView { view }
        func updateNSView(_ nsView: WKWebView, context: Context) {}
    }
#else
    struct ConsoleHost: UIViewRepresentable {
        let view: WKWebView
        func makeUIView(context: Context) -> WKWebView { view }
        func updateUIView(_ uiView: WKWebView, context: Context) {}
    }
#endif
struct ConsoleView: View {
    @Environment(\.handset) private var handset
    @ObservedObject var browser: ConsoleSession
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    func end() {
        browser.reset()
        ui.go(.overview)
    }
    var body: some View {
        Group {
            if model.live {
                VStack(spacing: 0) {
                    HStack(spacing: Touch.size(12, 18)) {
                        Button("Back", systemImage: "chevron.left") { browser.web?.goBack() }.labelStyle(.iconOnly)
                            .disabled(!browser.hasBack)
                        Button("Forward", systemImage: "chevron.right") { browser.web?.goForward() }.labelStyle(
                            .iconOnly
                        ).disabled(!browser.hasForward)
                        Button("Reload", systemImage: "arrow.clockwise") { browser.web?.reload() }.labelStyle(.iconOnly)
                        Image(systemName: "lock.fill").foregroundStyle(Color.accent)
                        Text(model.profile.address + browser.current).lineLimit(1).truncationMode(.middle).smallText()
                        Spacer()
                        Menu {
                            ForEach(ConsoleRoute.choices.indices, id: \.self) { i in
                                Button(ConsoleRoute.choices[i].0) { ui.console(ConsoleRoute.choices[i].1) }
                            }
                            if handset {
                                Divider()
                                Button("End session", systemImage: "xmark.circle", role: .destructive) { end() }
                            }
                        } label: {
                            if handset { Label("Go to", systemImage: "list.bullet").labelStyle(.iconOnly) } else { Text("Go to") }
                        }.fixedSize()
                        if !handset { Button("End session") { end() } }
                    }.buttonStyle(.borderless).menuStyle(.borderlessButton).tint(Color.accent).padding(12)
                    if !browser.match.isEmpty {
                        HStack {
                            Image(systemName: "text.magnifyingglass").foregroundStyle(Color.accent)
                            Text(browser.match).fontWeight(.semibold).lineLimit(1).textSelection(.enabled)
                            Spacer()
                            Text(
                                browser.found
                                    ? "Verify the interface and rule before editing" : "Find this rule after signing in"
                            ).smallText()
                            Button("Find next") { browser.locate() }.keyboardShortcut("g").buttonStyle(Quiet(small: true))
                            Button("Dismiss", systemImage: "xmark") { browser.match = "" }.labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                        }.padding(10).background(Color.accent.opacity(0.08))
                    }
                    if !browser.message.isEmpty { Notice(message: browser.message, tint: .amber) }
                    if browser.loading { ProgressView().progressViewStyle(.linear).controlSize(.small) }
                    if let web = browser.web { ConsoleHost(view: web).id(ObjectIdentifier(web)) } else { Spacer() }
                    if !handset { Text(
                        "OPNsense web console  ·  Separate sign-in  ·  Changes here use the firewall’s own apply controls"
                    ).smallText().padding(8) }
                }.task(id: ui.consoleID) {
                    browser.match = ui.findRule
                    browser.found = false
                    browser.open(ui.consolePath, profile: model.profile, identifier: ui.consoleID)
                }
            } else {
                VStack {
                    EmptyCard(
                        image: "macwindow", title: "Connect to open OPNsense",
                        hint:
                            "Use the built-in console for legacy rules and advanced settings. Sign in directly to your firewall."
                    )
                    Button("Connect firewall") { ui.sheet = .settings }.buttonStyle(Primary())
                }.padding(.horizontal, 20).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
