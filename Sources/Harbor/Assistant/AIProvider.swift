import Darwin
import Foundation
import Security

/// Where answers come from. The three subscriptions run through each maker's own command-line tool,
/// with the login that tool already has. mSense never sees or stores that login.
enum AIProvider: String, CaseIterable, Identifiable {
    case claude, gemini, chatgpt, custom
    /// The own model that is set up on the paired Mac, seen from an iPhone or iPad.
    case shared
    var id: Self { self }
    /// The makers' tools only exist on the Mac. An iPhone or iPad reaches them through a paired one,
    /// or talks to a model's address directly.
    @MainActor static var offered: [AIProvider] {
        Touch.on ? MacLink.shared.providers + [.custom] : [.claude, .gemini, .chatgpt, .custom]
    }
    /// The saved choice, if this device can use it.
    @MainActor static func saved(_ raw: String) -> AIProvider? { AIProvider(rawValue: raw).flatMap { offered.contains($0) ? $0 : nil } }
    var title: String {
        switch self {
        case .claude: "Claude"
        case .gemini: "Gemini"
        case .chatgpt: "ChatGPT"
        case .custom: "Your own model"
        case .shared: "Model on your Mac"
        }
    }
    var detail: String {
        switch self {
        case .claude: "Your Claude subscription, through Claude Code"
        case .gemini: "Your Google subscription, through Antigravity"
        case .chatgpt: "Your ChatGPT subscription, through Codex"
        case .custom:
            Touch.on
                ? "Ollama or LM Studio on your computer, or any OpenAI-compatible address"
                : "Ollama, LM Studio or any OpenAI-compatible address"
        case .shared: "The model you set up in mSense on your Mac"
        }
    }
    var tool: String? {
        switch self {
        case .claude: "claude"
        case .gemini: "agy"
        case .chatgpt: "codex"
        case .custom, .shared: nil
        }
    }
    var signIn: String {
        switch self {
        case .claude: "claude auth login"
        case .gemini: "agy login"
        case .chatgpt: "codex login"
        case .custom, .shared: ""
        }
    }
    var guide: URL? {
        switch self {
        case .claude: URL(string: "https://code.claude.com/docs")
        case .gemini: URL(string: "https://antigravity.google/docs")
        case .chatgpt: URL(string: "https://developers.openai.com/codex/cli")
        case .custom, .shared: nil
        }
    }
    static let key = "aiProvider"
    var modelKey: String { "aiModel." + rawValue }
    var consentKey: String { "aiConsent." + rawValue }
    var model: String { (UserDefaults.standard.string(forKey: modelKey) ?? "").clean }

    /// Apps opened from Finder don't get the search path of the Terminal, so the usual places are checked.
    static var folders: [String] {
        let home = NSHomeDirectory()
        var list = [
            home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.claude/local",
            home + "/.npm-global/bin", home + "/.bun/bin", home + "/.volta/bin", home + "/bin",
        ]
        let nvm = home + "/.nvm/versions/node"
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []
        list += versions.sorted { $0.localizedStandardCompare($1) == .orderedDescending }.map { nvm + "/" + $0 + "/bin" }
        return list
    }
    var executable: URL? {
        guard !Touch.on, let tool else { return nil }
        return Self.folders.map { URL(fileURLWithPath: $0 + "/" + tool) }.first {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }
}

/// The question in two parts. Instructions stay apart from the data where a provider supports it.
struct AIPrompt: Sendable {
    let instructions: String
    let content: String
    var whole: String { instructions + "\n\n" + content }
}

/// Runs one question and returns the JSON text of the answer.
enum AIRunner {
    static func ask(_ provider: AIProvider, _ prompt: AIPrompt) async throws -> String {
        #if os(macOS)
            switch provider {
            case .claude: try await claude(prompt)
            case .gemini: try await gemini(prompt)
            case .chatgpt: try await codex(prompt)
            case .custom, .shared: try await AIEndpoint.saved().ask(prompt)
            }
        #else
            if provider == .custom { return try await AIEndpoint.saved().ask(prompt) }
            return try await MacLink.shared.ask(provider, prompt)
        #endif
    }

    #if os(macOS)
    // Every tool runs in an empty folder without its shell, file, web and plug-in tools.
    // Its only job is to turn the question into an answer.

    private static func claude(_ prompt: AIPrompt) async throws -> String {
        var arguments = [
            "-p", "--safe-mode", "--tools", "", "--strict-mcp-config", "--disable-slash-commands",
            "--no-session-persistence", "--output-format", "json", "--json-schema", AIReply.schema,
            "--system-prompt", prompt.instructions,
        ]
        if !AIProvider.claude.model.isEmpty { arguments += ["--model", AIProvider.claude.model] }
        let result = try await Tool.run(.claude, arguments, input: prompt.content)
        guard let answer = object(result.output) else { throw result.problem(.claude) }
        if let reply = answer["structured_output"] as? Object { return try text(reply) }
        let said = answer["result"] as? String ?? ""
        if answer["is_error"] as? Bool == true || said.isEmpty { throw Tool.explain(.claude, said) }
        return said
    }

    private static func codex(_ prompt: AIPrompt) async throws -> String {
        let folder = try Tool.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = folder.appending(path: "answer.json")
        try Data(AIReply.schema.utf8).write(to: schema)
        var arguments = [
            "exec", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules",
            "--no-subagents", "-s", "read-only",
        ]
        // Names differ between releases, and an unknown one would be refused.
        let known = try await Tool.run(.chatgpt, ["features", "list"], input: "", limit: 20)
        for line in known.output.split(whereSeparator: \.isNewline) where line.hasSuffix("true") {
            let name = String(line.prefix { !$0.isWhitespace })
            if codexTools.contains(name) { arguments += ["--disable", name] }
        }
        guard arguments.contains("shell_tool") else {
            throw Problem("This version of Codex can’t run without its command tools. Update it and try again.")
        }
        if !AIProvider.chatgpt.model.isEmpty { arguments += ["-m", AIProvider.chatgpt.model] }
        arguments += ["--output-schema", schema.path, "--json", "-"]
        let result = try await Tool.run(.chatgpt, arguments, input: prompt.whole, in: folder)
        var answer = ""
        var issue = ""
        for event in lines(result.output) {
            switch event["type"] as? String {
            case "item.completed":
                let item = event["item"] as? Object
                if item?["type"] as? String == "agent_message" { answer = item?["text"] as? String ?? answer }
            case "turn.failed": issue = (event["error"] as? Object)?["message"] as? String ?? issue
            case "error": issue = event["message"] as? String ?? issue
            default: break
            }
        }
        if answer.isEmpty { throw issue.isEmpty ? result.problem(.chatgpt) : Tool.explain(.chatgpt, issue) }
        return answer
    }
    static let codexTools: Set<String> = [
        "shell_tool", "unified_exec", "code_mode_host", "apps", "browser_use", "browser_use_external",
        "browser_use_full_cdp_access", "computer_use", "image_generation", "in_app_browser", "multi_agent",
        "multi_agent_v2", "plugins", "remote_plugin", "hooks", "view_image", "tool_suggest", "goals", "sleep_tool",
        "skill_mcp_dependency_install", "workspace_dependencies",
    ]

    private static func gemini(_ prompt: AIPrompt) async throws -> String {
        let denied = ["command", "read_file", "write_file", "read_url", "execute_url", "download_url", "mcp"]
        let settings = try text(["permissions": ["deny": denied.map { $0 + "(*)" }]])
        var arguments = [
            "--input-format", "stream-json", "--output-format", "stream-json", "--json-schema", AIReply.schema,
            "--sandbox", "--disable-slash-commands", "--no-server", "--new-project", "--settings", settings,
        ]
        if !AIProvider.gemini.model.isEmpty { arguments += ["--model", AIProvider.gemini.model] }
        arguments.append("-p=")
        let input = try text(["event": "user", "message": ["role": "user", "content": prompt.whole]]) + "\n"
        let result = try await Tool.run(.gemini, arguments, input: input)
        guard let last = lines(result.output).last(where: { $0["event"] as? String == "result" }),
            let answer = last["result"] as? Object
        else { throw result.problem(.gemini) }
        // Antigravity keeps every conversation. This one holds firewall data, so it goes.
        if let id = answer["conversation_id"] as? String, UUID(uuidString: id) != nil {
            _ = try? await Tool.run(.gemini, ["conversations", "clean", "--yes", id], input: "", limit: 20)
        }
        if let reply = answer["structured_output"] as? Object { return try text(reply) }
        let said = answer["response"] as? String ?? ""
        if said.isEmpty { throw Tool.explain(.gemini, answer["error"] as? String ?? "") }
        return said
    }
    #endif

    static func object(_ raw: String) -> Object? {
        try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? Object
    }
    static func lines(_ raw: String) -> [Object] {
        raw.split(whereSeparator: \.isNewline).compactMap { object(String($0)) }
    }
    static func text(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
}

#if os(macOS)
/// One run of a command-line tool. The question goes in through standard input, where other
/// programs on the Mac can't see it.
struct Tool: Sendable {
    let output: String
    let errors: String
    func problem(_ provider: AIProvider) -> Problem { Self.explain(provider, errors.isEmpty ? output : errors) }

    static func explain(_ provider: AIProvider, _ raw: String) -> Problem {
        let message = raw.clean
        let low = message.lowercased()
        if ["log in", "login", "logged out", "sign in", "unauthorized", "authentic", "401"].contains(where: low.contains) {
            return Problem("\(provider.title) needs you to sign in. Run “\(provider.signIn)” in Terminal, then try again.")
        }
        if ["limit reached", "usage limit", "rate limit", "quota", "429"].contains(where: low.contains) {
            return Problem("\(provider.title) has reached its usage limit. Try again later or choose another AI.")
        }
        let line = message.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return Problem("\(provider.title) didn’t answer." + (line.isEmpty ? " Try again." : " " + line.prefix(220)))
    }

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "mSense-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var stopped = false
        func start(_ process: Process) throws {
            try lock.withLock {
                if stopped { throw CancellationError() }
                try process.run()
                self.process = process
            }
        }
        func stop() {
            lock.withLock {
                stopped = true
                if let process, process.isRunning { process.terminate() }
            }
        }
        var cancelled: Bool { lock.withLock { stopped } }
    }

    static func run(
        _ provider: AIProvider, _ arguments: [String], input: String, in place: URL? = nil, limit: Double = 240
    ) async throws -> Tool {
        guard let file = provider.executable else {
            throw Problem("\(provider.tool ?? "The tool") isn’t installed on this Mac.")
        }
        let folder = try place ?? Self.folder()
        defer { if place == nil { try? FileManager.default.removeItem(at: folder) } }
        let process = Process()
        process.executableURL = file
        process.arguments = arguments
        process.currentDirectoryURL = folder
        // Only what a tool needs. API keys in the environment would otherwise be billed instead of the subscription.
        process.environment = [
            "HOME": NSHomeDirectory(), "USER": NSUserName(), "LOGNAME": NSUserName(), "LANG": "en_US.UTF-8",
            "TMPDIR": NSTemporaryDirectory(), "TERM": "dumb", "NO_COLOR": "1",
            "PATH": ([file.deletingLastPathComponent().path] + AIProvider.folders + [
                "/usr/bin", "/bin", "/usr/sbin", "/sbin",
            ]).joined(separator: ":"),
        ]
        let (to, from, issues) = (Pipe(), Pipe(), Pipe())
        process.standardInput = to
        process.standardOutput = from
        process.standardError = issues
        // A tool that quits early must not take the app with it.
        _ = fcntl(to.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let running = Running()
        let clock = Task {
            try await Task.sleep(for: .seconds(limit))
            running.stop()
        }
        defer { clock.cancel() }
        return try await withTaskCancellationHandler {
            try running.start(process)
            async let sent: Void = background {
                try? to.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try? to.fileHandleForWriting.close()
            }
            async let output = background { from.fileHandleForReading.readDataToEndOfFile() }
            async let errors = background { issues.fileHandleForReading.readDataToEndOfFile() }
            let result = Tool(
                output: String(decoding: await output, as: UTF8.self),
                errors: String(decoding: await errors, as: UTF8.self))
            await sent
            try Task.checkCancellation()
            if running.cancelled { throw Problem("\(provider.title) took too long to answer. Try again.") }
            return result
        } onCancel: {
            running.stop()
        }
    }
    /// Pipes block, so they are read away from the threads Swift shares.
    private static func background<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { next in
            DispatchQueue.global(qos: .userInitiated).async { next.resume(returning: work()) }
        }
    }
}

#endif

/// A server that speaks the OpenAI chat format, on this Mac, in the network or on the internet.
struct AIEndpoint: Sendable {
    static let example = Touch.on ? "http://192.168.1.20:11434/v1" : "http://localhost:11434/v1"
    static let addressKey = "aiAddress"
    var address: String
    var model: String
    var key: String

    static func saved() throws -> AIEndpoint {
        AIEndpoint(
            address: UserDefaults.standard.string(forKey: addressKey) ?? "", model: AIProvider.custom.model,
            key: try secret())
    }
    /// Plain HTTP is fine inside your own network. Anything further away has to be encrypted.
    func base() throws -> URL {
        guard var parts = URLComponents(string: address.clean), let host = parts.host?.lowercased(), !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            ["http", "https"].contains(parts.scheme?.lowercased() ?? "")
        else { throw Problem("Enter the address of your model, such as \(Self.example).") }
        if Self.elsewhere(host) {
            throw Problem("“\(host)” means this device itself. Enter the address of the computer your model runs on.")
        }
        if parts.scheme?.lowercased() == "http" && !Self.nearby(host) {
            throw Problem("Use https:// for a server outside your own network.")
        }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        if parts.path.isEmpty { parts.path = "/v1" }
        guard let url = parts.url else { throw Problem("Check the address of your model.") }
        return url
    }
    /// Nothing answers on the phone itself. In the simulator, localhost is the Mac.
    static func elsewhere(_ host: String) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator)
            ["localhost", "[::1]", "::1"].contains(host) || host.hasPrefix("127.")
        #else
            false
        #endif
    }
    static func nearby(_ host: String) -> Bool {
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if bare == "localhost" || bare == "::1" || bare.hasSuffix(".local") { return true }
        var address = in_addr()
        guard inet_pton(AF_INET, bare, &address) == 1 else { return !bare.contains(".") && !bare.contains(":") }
        let n = UInt32(bigEndian: address.s_addr)
        return n >> 24 == 127 || n >> 24 == 10 || n >> 20 == 0xAC1 || n >> 16 == 0xC0A8
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }
    private func send(_ path: String, _ body: Object? = nil, limit: Double) async throws -> (Data, Int) {
        var request = URLRequest(url: try base().appending(path: path), timeoutInterval: limit)
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForResource = limit
        let session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.code != .cancelled {
            throw Problem("Your model isn’t reachable. " + error.localizedDescription)
        }
    }
    func models() async throws -> [String] {
        let (data, code) = try await send("models", limit: 15)
        guard code == 200, let list = (try? API.object(data))?["data"] as? [Object] else {
            throw Problem(code == 401 ? "Your model’s server refused the key." : "That address didn’t list any models.")
        }
        return list.compactMap { $0["id"] as? String }.sorted()
    }
    func ask(_ prompt: AIPrompt) async throws -> String {
        guard !model.isEmpty else { throw Problem("Choose a model first.") }
        var body: Object = [
            "model": model, "stream": false,
            "messages": [
                ["role": "system", "content": prompt.instructions], ["role": "user", "content": prompt.content],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "answer", "strict": true, "schema": AIRunner.object(AIReply.schema) ?? [:]],
            ],
        ]
        var (data, code) = try await send("chat/completions", body, limit: 600)
        if code == 400 || code == 422 {
            // Not every server can enforce a format. The instructions describe it too.
            body["response_format"] = nil
            (data, code) = try await send("chat/completions", body, limit: 600)
        }
        guard code == 200, let root = try? API.object(data), let choice = (root["choices"] as? [Object])?.first,
            let said = (choice["message"] as? Object)?["content"] as? String, !said.clean.isEmpty
        else {
            throw Problem(
                code == 401 || code == 403
                    ? "Your model’s server refused the key."
                    : code == 404 ? "That address or model wasn’t found." : "Your model sent no answer (\(code)).")
        }
        return said
    }

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.harbor.opnsense", kSecAttrAccount as String: "assistant",
    ]
    static func secret() throws -> String {
        var q = query
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &value)
        if result == errSecItemNotFound { return "" }
        guard result == errSecSuccess, let data = value as? Data else {
            throw Problem("Unable to read your model’s key from the Keychain.")
        }
        return String(decoding: data, as: UTF8.self)
    }
    static func keep(_ secret: String) throws {
        SecItemDelete(query as CFDictionary)
        guard !secret.isEmpty else { return }
        var q = query
        q[kSecValueData as String] = Data(secret.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else {
            throw Problem("The Keychain could not save this key.")
        }
    }
}
