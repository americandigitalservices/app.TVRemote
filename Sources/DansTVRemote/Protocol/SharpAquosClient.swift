import Foundation

// MARK: - Sharp Aquos Errors & Models (TCP :10002 8-Character ASCII Protocol)

enum SharpAquosError: LocalizedError {
    case notConnected
    case authRequired
    case authFailed
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Could not connect to Sharp Aquos TV on port 10002"
        case .authRequired: return "Sharp Aquos TV requires Login credentials (configured in TV AQUOS Remote Control settings)"
        case .authFailed: return "Sharp Aquos TV rejected username/password"
        case .commandFailed(let msg): return "Sharp Aquos error: \(msg)"
        }
    }
}

struct SharpAquosDeviceInfo: Equatable {
    let id: String
    let name: String
    let model: String
    let os: String
    let port: UInt16
    let requiresAuth: Bool
}

// MARK: - Sharp Aquos IP Control Client (TCP :10002)

actor SharpAquosClient {
    let host: String
    let port: UInt16

    private var username: String?
    private var password: String?

    init(host: String, port: UInt16 = 10002) {
        self.host = host
        self.port = port
    }

    func configureAuth(username: String?, password: String?) {
        self.username = username
        self.password = password
    }

    // MARK: - Discovery Probe & Command Formatting (Testable)

    /// Formats a Sharp Aquos 4-char command + 4-char space-padded parameter + `\r`.
    static func formatCommand(_ cmd: String, param: String = "") -> String {
        let c = String(cmd.prefix(4)).padding(toLength: 4, withPad: " ", startingAt: 0)
        let p = String(param.prefix(4)).padding(toLength: 4, withPad: " ", startingAt: 0)
        return "\(c)\(p)\r"
    }

    /// Maps a universal remote action into an exact 9-byte Sharp Aquos TCP command (`XXXXPPPP\r`).
    static func mapCommandToAquosString(_ command: String) -> String? {
        switch command {
        case "turn_on": return formatCommand("POWR", param: "1")
        case "turn_off": return formatCommand("POWR", param: "0")
        case "hdmi1": return formatCommand("IAVD", param: "1")
        case "hdmi2": return formatCommand("IAVD", param: "2")
        case "hdmi3": return formatCommand("IAVD", param: "3")
        case "hdmi4": return formatCommand("IAVD", param: "4")
        case "tv_tuner": return formatCommand("ITVD", param: "0")
        case "channel_up": return formatCommand("CHUP", param: "1")
        case "channel_down": return formatCommand("CHDW", param: "1")
        case "mute": return formatCommand("MUTE", param: "0")
        // Standard Sharp Aquos RCKY remote key simulation codes
        case "num_0": return formatCommand("RCKY", param: "0")
        case "num_1": return formatCommand("RCKY", param: "1")
        case "num_2": return formatCommand("RCKY", param: "2")
        case "num_3": return formatCommand("RCKY", param: "3")
        case "num_4": return formatCommand("RCKY", param: "4")
        case "num_5": return formatCommand("RCKY", param: "5")
        case "num_6": return formatCommand("RCKY", param: "6")
        case "num_7": return formatCommand("RCKY", param: "7")
        case "num_8": return formatCommand("RCKY", param: "8")
        case "num_9": return formatCommand("RCKY", param: "9")
        case "num_dash": return formatCommand("RCKY", param: "10")
        case "channel_prev": return formatCommand("RCKY", param: "11")
        case "stop": return formatCommand("RCKY", param: "15")
        case "play", "play_pause": return formatCommand("RCKY", param: "16")
        case "pause": return formatCommand("RCKY", param: "17")
        case "skip_backward": return formatCommand("RCKY", param: "19")
        case "skip_forward": return formatCommand("RCKY", param: "20")
        case "volume_down": return formatCommand("RCKY", param: "32")
        case "volume_up": return formatCommand("RCKY", param: "33")
        case "input_source": return formatCommand("RCKY", param: "36")
        case "home", "home_hold", "settings_menu": return formatCommand("RCKY", param: "38")
        case "select": return formatCommand("RCKY", param: "40")
        case "up": return formatCommand("RCKY", param: "41")
        case "down": return formatCommand("RCKY", param: "42")
        case "left": return formatCommand("RCKY", param: "43")
        case "right": return formatCommand("RCKY", param: "44")
        case "menu": return formatCommand("RCKY", param: "45")
        case "exit": return formatCommand("RCKY", param: "46")
        case "info": return formatCommand("RCKY", param: "47")
        case "guide": return formatCommand("RCKY", param: "48")
        case "color_red": return formatCommand("RCKY", param: "50")
        case "color_green": return formatCommand("RCKY", param: "51")
        case "color_yellow": return formatCommand("RCKY", param: "52")
        case "color_blue": return formatCommand("RCKY", param: "53")
        case "captions": return formatCommand("RCKY", param: "55")
        default: return nil
        }
    }

    /// Parses `"user:pass"` (or empty string for unauthenticated Aquos TVs) entered in the pairing field.
    static func parseCredentialInput(_ input: String) -> (username: String, password: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colon = trimmed.firstIndex(of: ":") {
            let user = String(trimmed[..<colon])
            let pass = String(trimmed[trimmed.index(after: colon)...])
            return (user, pass)
        }
        return (trimmed, "")
    }

    static func isValidAquosProbeReply(_ reply: String) -> (valid: Bool, requiresAuth: Bool) {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.localizedCaseInsensitiveContains("login") {
            return (true, true)
        }
        if trimmed == "0" || trimmed == "1" || trimmed == "OK" || trimmed == "ERR" {
            return (true, false)
        }
        return (false, false)
    }

    /// Probes TCP `:10002` and verifies a genuine Sharp Aquos reply (`0`/`1`/`OK`/`ERR`/`Login:`).
    static func probeDeviceInfo(host: String, port: UInt16 = 10002, timeoutSeconds: TimeInterval = 1.4) async -> SharpAquosDeviceInfo? {
        let conn = TCPConnection(host: host, port: port, label: "sharp-probe")
        defer { conn.close() }
        var cont: AsyncStream<Data>.Continuation?
        let stream = AsyncStream<Data> { cont = $0 }
        conn.setHandlers(
            onData: { data in cont?.yield(data) },
            onClosed: { _ in cont?.finish() }
        )
        do {
            try await conn.connect(timeoutSeconds: min(1.0, timeoutSeconds))
            // Send a harmless power status query; TVs with login enabled will reply "Login:"
            try await conn.send(Data(formatCommand("POWR", param: "?").utf8))
            let timeoutTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                cont?.finish()
            }
            defer { timeoutTask.cancel() }
            for await chunk in stream {
                let text = String(decoding: chunk, as: UTF8.self)
                let check = isValidAquosProbeReply(text)
                if check.valid {
                    return SharpAquosDeviceInfo(
                        id: "sharp-\(host)",
                        name: "Sharp Aquos TV (\(host))",
                        model: "Sharp Aquos",
                        os: check.requiresAuth ? "Aquos IP (Login)" : "Aquos IP",
                        port: port,
                        requiresAuth: check.requiresAuth
                    )
                }
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - Command Dispatch

    func sendCommand(_ command: String) async throws {
        guard let wireCmd = Self.mapCommandToAquosString(command) else { return }
        _ = try await executeRawCommand(wireCmd)
    }

    func verifyCredentials(username: String, password: String) async throws {
        self.username = username
        self.password = password
        let reply = try await executeRawCommand(Self.formatCommand("POWR", param: "?"))
        if reply.localizedCaseInsensitiveContains("login") || reply.localizedCaseInsensitiveContains("err") && reply.localizedCaseInsensitiveContains("user") {
            throw SharpAquosError.authFailed
        }
    }

    private func executeRawCommand(_ wireCmd: String) async throws -> String {
        let conn = TCPConnection(host: host, port: port, label: "sharp-cmd")
        defer { conn.close() }
        var cont: AsyncStream<Data>.Continuation?
        let stream = AsyncStream<Data> { cont = $0 }
        conn.setHandlers(
            onData: { data in cont?.yield(data) },
            onClosed: { _ in cont?.finish() }
        )
        try await conn.connect(timeoutSeconds: 3.0)

        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            cont?.finish()
        }
        defer { timeoutTask.cancel() }

        // If credentials are configured, send username + password lines before the command if prompted
        var iterator = stream.makeAsyncIterator()
        try await conn.send(Data(wireCmd.utf8))
        guard let firstData = await iterator.next() else {
            return "OK"
        }
        let firstText = String(decoding: firstData, as: UTF8.self)
        if firstText.localizedCaseInsensitiveContains("login") {
            guard let user = username else { throw SharpAquosError.authRequired }
            try await conn.send(Data("\(user)\r\n".utf8))
            _ = await iterator.next() // "Password:"
            try await conn.send(Data("\(password ?? "")\r\n".utf8))
            _ = await iterator.next()
            try await conn.send(Data(wireCmd.utf8))
            if let replyData = await iterator.next() {
                return String(decoding: replyData, as: UTF8.self)
            }
        }
        return firstText
    }
}
