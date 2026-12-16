import Foundation

/// What Freefall tells people about the data it sends, and to whom. Pure, so
/// the wording is tested and the same in onboarding, the popover and the
/// menu bar.
public enum Disclosure {
    /// The company that receives data for a brain vendor prefix; nil when
    /// nothing leaves the Mac (a local model, the scripted Demo).
    public static func company(vendor: String) -> String? {
        switch vendor.lowercased() {
        case "openrouter": return "OpenRouter"
        case "openai", "openai-realtime", "realtime": return "OpenAI"
        case "chatgpt", "codex": return "OpenAI"  // ChatGPT plan: screenshots go to OpenAI through the Codex CLI
        case "anthropic": return "Anthropic"
        case "gemini", "gemini-live", "gemini-computer-use": return "Google"
        case "deepseek": return "DeepSeek"
        case "dashscope", "qwen", "qwen-omni": return "Alibaba Cloud"
        default: return nil
        }
    }

    /// The company behind a routed model id (`google/gemini-3.1-flash-lite`
    /// on OpenRouter -> Google); nil when the prefix is unknown.
    public static func modelCompany(_ model: String) -> String? {
        guard let prefix = model.split(separator: "/").first, model.contains("/") else { return nil }
        switch prefix.lowercased() {
        case "google": return "Google"
        case "openai": return "OpenAI"
        case "anthropic": return "Anthropic"
        case "meta-llama", "meta": return "Meta"
        case "mistralai", "mistral": return "Mistral"
        case "qwen": return "Alibaba Cloud"
        case "x-ai", "xai": return "xAI"
        case "deepseek": return "DeepSeek"
        case "moonshotai": return "Moonshot AI"
        case "z-ai": return "Zhipu AI"
        case "amazon": return "Amazon"
        case "microsoft": return "Microsoft"
        case "cohere": return "Cohere"
        default: return nil
        }
    }

    /// The planner's recipient as people read it: "OpenAI", or for a router
    /// that passes the request on, "OpenRouter (Google model)". With a custom
    /// endpoint (`via`), the gateway's host is named too: "Anthropic via
    /// gateway.example.com" — the screen, the voice and the key go there.
    public static func plannerName(provider: String, model: String?, via host: String? = nil) -> String? {
        guard let company = company(vendor: BrainLaunch.provider(named: provider).vendor) else { return nil }
        var name = company
        if let model, let routed = modelCompany(model), routed != company {
            name = "\(company) (\(routed) model)"
        }
        if let host { name += " via \(host)" }
        return name
    }

    /// The host of a custom base URL, as the disclosure names it; nil when it
    /// stays on this Mac (loopback, e.g. a local proxy) or cannot be read.
    /// `api.example.com:8443/v1` -> "api.example.com".
    public static func gatewayHost(_ baseURL: String?) -> String? {
        guard let raw = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let host = URL(string: raw)?.host, !host.isEmpty else { return nil }
        return isLoopback(host: host) ? nil : host
    }

    /// Who receives data while Freefall runs: the planner's company (with the
    /// model's company when a router forwards it), the Live model's (pass it
    /// only while Live is on), and OpenAI when its key is saved
    /// (push-to-talk speech-to-text and the safety check).
    /// `localBaseURL`: where the Local (Ollama) model runs. Only a loopback
    /// address keeps frames on this Mac; any other host is named.
    /// `customBaseURL`: where the planner's provider sends instead of the
    /// company's own API (a gateway or proxy). A loopback address keeps the
    /// company name alone; any other host is named after it.
    /// `voiceLocal`: the connected brain reported that speech-to-text runs on
    /// this Mac (`session.created.voice_local`). It refuses Live, so no voice
    /// goes to the Live model's company and it is not named. OpenAI stays
    /// named with its key saved: the safety check still uses it.
    /// `customEndpointUnknown`: a `base_urls` entry for the provider's vendor
    /// (or for Ollama) exists in the brain's config in a form the app cannot
    /// read, so the gateway's host cannot be named: "your configured
    /// endpoint" is added, and acceptance is required for it too.
    public static func recipients(provider: String, model: String? = nil, liveProvider: String?, openAIKey: Bool,
                                  localBaseURL: String? = nil, customBaseURL: String? = nil,
                                  customEndpointUnknown: Bool = false,
                                  voiceLocal: Bool = false) -> [String] {
        var out: [String] = []
        func add(_ name: String?) { if let name, !out.contains(name) { out.append(name) } }
        add(plannerName(provider: provider, model: model, via: gatewayHost(customBaseURL)))
        if customEndpointUnknown { add("your configured endpoint") }
        if BrainLaunch.provider(named: provider).vendor == "ollama" { add(localServer(baseURL: localBaseURL)) }
        if !voiceLocal, let live = liveProvider, let vendor = live.split(separator: ":").first {
            add(company(vendor: String(vendor)))
        }
        if openAIKey { add("OpenAI") }
        return out
    }

    /// True for localhost and loopback addresses (127.0.0.0/8, ::1), the same
    /// rule the brain uses; any other name may resolve off this Mac.
    public static func isLoopback(host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h == "::1" || h == "0:0:0:0:0:0:0:1" { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    /// The Local model's server when it is not on this Mac ("the Ollama
    /// server at gpu-box.lan"); nil for the default or a loopback address.
    public static func localServer(baseURL: String?) -> String? {
        guard let raw = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard let host = URL(string: raw)?.host, !host.isEmpty else { return "the Ollama server at \(raw)" }
        return isLoopback(host: host) ? nil : "the Ollama server at \(host)"
    }

    /// What the config file says about a vendor's base URL, resolved as far
    /// as the app can. `unknown` means the config configures a `base_urls`
    /// entry for the vendor in a form the app cannot read (for example an
    /// inline table with a shape this scanner misses); the disclosure then
    /// names "your configured endpoint" instead of claiming the company's
    /// own API receives the data. The brain reads the same file with a
    /// full TOML parser, so it would send the key there.
    public enum Resolution: Equatable, Sendable {
        case nothing, url(String), unknown
    }

    private static func sectionName(_ line: String) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .lowercased().replacingOccurrences(of: "-", with: "_")
    }

    private static func stripComment(_ raw: Substring) -> String {
        raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    /// Find `base[-_]urls = { ... }`, possibly spanning lines, and return
    /// the inner table's source. Braces inside quoted strings do not count
    /// toward the depth; TOML inline tables allow nesting.
    private static func inlineBaseURLsTable(in text: String) -> Substring? {
        guard let token = text.range(of: #"base[-_]urls\s*=\s*\{"#,
                                      options: [.regularExpression, .caseInsensitive]) else { return nil }
        let innerStart = token.upperBound
        var depth = 1
        var quote: Character?
        var i = innerStart
        while i < text.endIndex {
            let c = text[i]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "{" {
                depth += 1
            } else if c == "}" {
                depth -= 1
                if depth == 0 { return text[innerStart..<i] }
            }
            i = text.index(after: i)
        }
        return nil
    }

    /// Split an inline table's source into its `key = value` parts,
    /// respecting quoted strings (URLs can hold commas).
    private static func splitInlineTable(_ block: Substring) -> [Substring] {
        var parts: [Substring] = []
        var start = block.startIndex
        var quote: Character?
        var i = block.startIndex
        while i < block.endIndex {
            let c = block[i]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == "," && quote == nil {
                parts.append(block[start..<i])
                start = block.index(after: i)
            }
            i = block.index(after: i)
        }
        parts.append(block[start...])
        return parts
    }

    /// The plain and inline `base_urls` forms the line scanner can read.
    static func extractBaseURL(vendor: String, text: String) -> String? {
        let name = vendor.lowercased()
        if let block = inlineBaseURLsTable(in: text) {
            for part in splitInlineTable(block) {
                let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard kv.count == 2 else { continue }
                let key = kv[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    .lowercased().replacingOccurrences(of: "-", with: "_")
                let value = kv[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if key == name { return value.isEmpty ? nil : value }
            }
        }
        var section = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = stripComment(raw).trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") { section = sectionName(t); continue }
            guard let eq = t.firstIndex(of: "=") else { continue }
            let key = t[..<eq].trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "\"", with: "")
                .lowercased().replacingOccurrences(of: "-", with: "_")
            let value = t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if (section == "base_urls" && key == name) || (section.isEmpty && key == "base_urls.\(name)") {
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// Whether the config sets `base_urls` for the vendor in a form the
    /// scanner could not read. Conservative on purpose: "your configured
    /// endpoint" is named, so the disclosure asks before sharing there.
    static func mentionsBaseURL(vendor: String, text: String) -> Bool {
        let name = vendor.lowercased()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var section = ""
        var i = 0
        while i < lines.count {
            let t = stripComment(lines[i]).trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") { section = sectionName(t); i += 1; continue }
            if section == "base_urls", let eq = t.firstIndex(of: "=") {
                let key = t[..<eq].trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    .lowercased().replacingOccurrences(of: "-", with: "_")
                if key == name { return true }  // value in a form extractBaseURL rejected
            }
            if t.range(of: #"base[-_]urls"#, options: [.regularExpression, .caseInsensitive]) != nil {
                if t.range(of: #"base[-_]urls\s*=\s*\{"#, options: [.regularExpression, .caseInsensitive]) != nil {
                    // Inline table that extraction could not read: check the
                    // accumulated block (up to its closing brace).
                    if let block = inlineBaseURLsTable(in: text),
                       block.lowercased().contains(name) { return true }
                    return false
                }
                // Anything else mentioning base_urls with the vendor on the same line.
                if t.lowercased().contains(name) { return true }
            }
            i += 1
        }
        return false
    }

    /// A vendor's base URL as the brain the app starts will read it, resolved
    /// as far as the app can (`Config.base_url_unchecked`): the environment
    /// first, then the config file. `.unknown` when the config configures the
    /// vendor in a form this scanner cannot read.
    public static func resolveBaseURL(vendor: String, env: [String: String], configText: String?) -> Resolution {
        if let v = env[BrainLaunch.baseURLEnv(vendor: vendor)], !v.isEmpty { return .url(v) }
        guard let text = configText else { return .nothing }
        if let extracted = extractBaseURL(vendor: vendor, text: text) { return .url(extracted) }
        return mentionsBaseURL(vendor: vendor, text: text) ? .unknown : .nothing
    }

    /// The Ollama base URL the brain the app starts will use: the
    /// FREEFALL_OLLAMA_BASE_URL variable, else `ollama` under
    /// `[base_urls]` (or `base_urls.ollama`) in the brain's config file.
    public static func ollamaBaseURL(env: [String: String], configText: String?) -> String? {
        baseURL(vendor: "ollama", env: env, configText: configText)
    }

    /// A vendor's base URL as the brain the app starts will read it
    /// (`Config.base_url_unchecked`): FREEFALL_<VENDOR>_BASE_URL, else
    /// `<vendor>` under `[base_urls]` (or `base_urls.<vendor>`) in the config
    /// file. nil when neither is set (the brain's default), or when the
    /// config sets it in a form the app cannot read.
    public static func baseURL(vendor: String, env: [String: String], configText: String?) -> String? {
        if case .url(let u) = resolveBaseURL(vendor: vendor, env: env, configText: configText) { return u }
        return nil
    }

    /// "OpenAI", "OpenAI and Google", "OpenRouter, Google and OpenAI".
    public static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    /// The first-run screen, shown once before any frame is sent. With
    /// `voiceLocal`, speech becomes text on this Mac and the voice is not sent.
    /// With memory on (the default) it also says what memory sends.
    public static func firstRun(recipients: [String], voiceLocal: Bool = false, memoryOn: Bool = false) -> String {
        guard !recipients.isEmpty else {
            let base = "Freefall reads your screen, your voice and the text of the app you are using on this Mac only, while it is running."
            return memoryOn ? base + " " + memoryLocal : base
        }
        let base = voiceLocal
            ? "Freefall sends your screen and the text of the app you are using to \(list(recipients)), while it is running. Your voice stays on this Mac."
            : "Freefall sends your screen, your voice and the text of the app you are using to \(list(recipients)), while it is running."
        return memoryOn ? base + " " + memorySent : base
    }

    static let voiceStays = "; your voice stays on this Mac"

    /// Who receives per-app notes: the planner only (they go into its prompt),
    /// named as in `recipients`; for the Local model, its server when that is
    /// not on this Mac. nil: they stay on this Mac. When the configured
    /// endpoint cannot be read, notes name it too.
    public static func notesRecipient(provider: String, model: String?, localBaseURL: String?,
                                      customBaseURL: String? = nil,
                                      customEndpointUnknown: Bool = false) -> String? {
        if customEndpointUnknown { return "your configured endpoint" }
        if BrainLaunch.provider(named: provider).vendor == "ollama" { return localServer(baseURL: localBaseURL) }
        return plannerName(provider: provider, model: model, via: gatewayHost(customBaseURL))
    }

    /// Per-app notes (Settings > Privacy), in "What leaves your Mac" and the notes section.
    public static func appNotesLine(recipient: String?) -> String {
        guard let recipient else {
            return "Notes for one app stay on this Mac: the model you picked runs here."
        }
        return "Notes for one app go to \(recipient) with requests while that app is the one Freefall works in or the one in front."
    }

    /// Memory (Settings > Privacy), when the model is remote.
    public static let memorySent = "Memory is on: your requests also carry a short list of your recent tasks and stated preferences, kept only on this Mac in ~/.freefall."
    /// Memory with a model on this Mac: nothing leaves it.
    public static let memoryLocal = "Memory is on: your recent tasks and stated preferences stay on this Mac in ~/.freefall."

    /// The first-run screen for the current setup. The Live model's company
    /// is named only while Live is on: with Live off nothing goes to it, so
    /// the Demo model with Live off and no OpenAI key stays on this Mac.
    /// Turning Live on later asks again with it named (`Consent`).
    public static func firstRun(provider: String, model: String?, liveProvider: String, liveOn: Bool,
                                openAIKey: Bool, localBaseURL: String? = nil, customBaseURL: String? = nil,
                                voiceLocal: Bool = false, memoryOn: Bool = false) -> String {
        firstRun(recipients: recipients(provider: provider, model: model, liveProvider: liveOn ? liveProvider : nil,
                                        openAIKey: openAIKey, localBaseURL: localBaseURL,
                                        customBaseURL: customBaseURL, voiceLocal: voiceLocal),
                 voiceLocal: voiceLocal, memoryOn: memoryOn)
    }

    /// What the user agreed to: the set of companies named in the disclosure
    /// they accepted (nil before the first acceptance). Turning Live on or
    /// switching the model can add a company; nothing goes to it until the
    /// user accepts a disclosure that names it.
    public struct Consent: Equatable, Sendable {
        public private(set) var accepted: Set<String>?

        public init(accepted: Set<String>? = nil) { self.accepted = accepted }

        /// Companies in `recipients` not accepted yet (all of them before the
        /// first acceptance), in the order given.
        public func unaccepted(_ recipients: [String]) -> [String] {
            recipients.filter { !(accepted ?? []).contains($0) }
        }

        /// True when the disclosure was accepted once and covers everyone in
        /// `recipients`. An empty list (everything stays on this Mac) still
        /// needs the first acceptance.
        public func covers(_ recipients: [String]) -> Bool {
            accepted != nil && unaccepted(recipients).isEmpty
        }

        /// "I understand": the accepted set grows to include `recipients`.
        public mutating func accept(_ recipients: [String]) {
            accepted = (accepted ?? []).union(recipients)
        }

        /// The stored form (sorted names), nil before the first acceptance.
        public var stored: [String]? { accepted.map { $0.sorted() } }

        /// From UserDefaults. `legacyAccepted` is the old plain flag: an
        /// install that accepted before the set existed agreed to what that
        /// screen named, `legacyRecipients`.
        public static func load(stored: [String]?, legacyAccepted: Bool, legacyRecipients: () -> [String]) -> Consent {
            if let stored { return Consent(accepted: Set(stored)) }
            return legacyAccepted ? Consent(accepted: Set(legacyRecipients())) : Consent()
        }
    }

    /// The extra line when the disclosure is shown again: who is new.
    public static func newRecipientsLine(_ new: [String]) -> String? {
        new.isEmpty ? nil : "New since you last agreed: \(list(new))."
    }

    /// The line under it, next to the Private mode link.
    public static let privateModeHint = "Private mode sends only the windows of one app you pick."

    /// The menu-bar line. While Freefall works on something (a task, push to
    /// talk, Live): "Screen → OpenAI", "Safari → OpenAI, Google". While idle
    /// frames stay with the brain on this Mac until you ask: "Shared with
    /// OpenAI when you ask".
    public static func menuBarTitle(capture: CaptureMode, targetApp: String?, recipients: [String], active: Bool = true) -> String {
        let app = targetApp.flatMap { $0.isEmpty ? nil : $0 }
        if capture == .app && app == nil { return "Private: no app picked" }
        if recipients.isEmpty { return "Stays on this Mac" }
        guard active else { return "Shared with \(list(recipients)) when you ask" }
        return "\(capture == .screen ? "Screen" : app ?? "") → \(recipients.joined(separator: ", "))"
    }

    /// The indicator sentence (tooltip, popover, Settings): what is sent, and
    /// to whom; while idle, that it is shared only when you ask.
    public static func indicator(capture: CaptureMode, targetApp: String?, recipients: [String], active: Bool = true,
                                 voiceLocal: Bool = false) -> String {
        let stays = voiceLocal ? voiceStays : ""
        switch capture {
        case .screen:
            if recipients.isEmpty { return "Your screen, voice and app text stay on this Mac" }
            if voiceLocal {
                return active ? "Sending your screen and app text to \(list(recipients))\(stays)"
                    : "Shared with \(list(recipients)) when you ask: your screen and app text\(stays)"
            }
            return active ? "Sending your screen, voice and app text to \(list(recipients))"
                : "Shared with \(list(recipients)) when you ask: your screen, voice and app text"
        case .app:
            guard let app = targetApp, !app.isEmpty else { return "Private mode: pick an app to share in Settings" }
            if recipients.isEmpty { return "Private: only \(app), and it stays on this Mac" }
            return active ? "Private: sending only \(app) to \(list(recipients))\(stays)"
                : "Private: \(app) only, shared with \(list(recipients)) when you ask\(stays)"
        }
    }
}
