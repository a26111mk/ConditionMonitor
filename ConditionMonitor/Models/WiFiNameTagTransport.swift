import Foundation

// MARK: - Wire JSON Model (Common Specification with Raspberry Pi)

struct NameTagWirePayload: Codable, Equatable, Sendable {
    let mode: String
    let name: String
    let company: String?
    let department: String?
    let role: String?
    let fatigueScore: Int?
    let fatigueLevel: String?
    let sleepinessScore: Int?
    let sleepinessLevel: String?
    let message: String?
    let updatedAt: String

    private enum CodingKeys: String, CodingKey {
        case mode
        case name
        case company
        case department
        case role
        case fatigueScore
        case fatigueLevel
        case sleepinessScore
        case sleepinessLevel
        case message
        case updatedAt
    }

    init(
        mode: String,
        name: String,
        company: String?,
        department: String?,
        role: String?,
        fatigueScore: Int?,
        fatigueLevel: String?,
        sleepinessScore: Int?,
        sleepinessLevel: String?,
        message: String?,
        updatedAt: String
    ) {
        self.mode = mode
        self.name = name
        self.company = company
        self.department = department
        self.role = role
        self.fatigueScore = fatigueScore
        self.fatigueLevel = fatigueLevel
        self.sleepinessScore = sleepinessScore
        self.sleepinessLevel = sleepinessLevel
        self.message = message
        self.updatedAt = updatedAt
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mode, forKey: .mode)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(company, forKey: .company)
        try container.encodeIfPresent(department, forKey: .department)
        try container.encodeIfPresent(role, forKey: .role)

        if mode == "business" {
            // In BUSINESS mode, explicitly encode null for missing scores so nil is never mistaken for 0.
            try container.encode(fatigueScore, forKey: .fatigueScore)
            try container.encode(fatigueLevel, forKey: .fatigueLevel)
            try container.encode(sleepinessScore, forKey: .sleepinessScore)
            try container.encode(sleepinessLevel, forKey: .sleepinessLevel)
        } else {
            // In CASUAL mode, health scores and levels must never be included in the wire JSON.
            try container.encodeIfPresent(message, forKey: .message)
        }

        try container.encode(updatedAt, forKey: .updatedAt)
    }

    static func make(
        from payload: NameTagPayload,
        profile: UserProfile? = nil,
        timeZone: TimeZone = .current
    ) -> NameTagWirePayload {
        let modeString = payload.displayMode == .business ? "business" : "casual"
        let trimmedName = payload.name.trimmingCharacters(in: .whitespacesAndNewlines)

        let company: String?
        let department: String?
        let role: String?

        if let profile {
            company = normalizedOptional(profile.company)
            department = normalizedOptional(profile.department)
            role = normalizedOptional(profile.title)
        } else {
            let lines = payload.optionalAffiliationLines.map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
            company = lines.indices.contains(0) ? lines[0] : nil
            department = lines.indices.contains(1) ? lines[1] : nil
            role = lines.indices.contains(2) ? lines[2] : nil
        }

        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        let updatedAtString = formatter.string(from: payload.updatedAt)

        if payload.displayMode == .casual {
            return NameTagWirePayload(
                mode: modeString,
                name: trimmedName,
                company: company,
                department: department,
                role: role,
                fatigueScore: nil,
                fatigueLevel: nil,
                sleepinessScore: nil,
                sleepinessLevel: nil,
                message: payload.casualMessageText,
                updatedAt: updatedAtString
            )
        }

        return NameTagWirePayload(
            mode: modeString,
            name: trimmedName,
            company: company,
            department: department,
            role: role,
            fatigueScore: payload.fatigueScore,
            fatigueLevel: normalizedOptional(payload.fatigueLevelText),
            sleepinessScore: payload.sleepinessScore,
            sleepinessLevel: normalizedOptional(payload.sleepinessLevelText),
            message: nil,
            updatedAt: updatedAtString
        )
    }

    private static func normalizedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// Only these synthetic values may be sent over the prototype HTTP transport.
// This factory never reads HealthKit, profile, history, or caller-provided text.
enum NameTagDemo {
    static func payload(mode: DisplayMode, now: Date = .now) -> NameTagPayload {
        NameTagPayload(
            displayMode: mode,
            name: "DEMO",
            optionalAffiliationLines: ["SAMPLE"],
            fatigueScore: mode == .business ? 35 : nil,
            fatigueLevelText: mode == .business ? "デモ" : nil,
            sleepinessScore: mode == .business ? 55 : nil,
            sleepinessLevelText: mode == .business ? "デモ" : nil,
            casualMessageText: "デモ表示です",
            updatedAt: now
        )
    }
}

// MARK: - Wi-Fi Configuration & LAN Validation

struct NameTagWiFiConfiguration: Equatable, Sendable {
    static let defaultPort = 5001
    static let defaultTimeoutSeconds: TimeInterval = 5.0

    var host: String
    var fallbackHost: String
    var port: Int
    var authToken: String
    var timeoutSeconds: TimeInterval

    init(
        host: String = "",
        fallbackHost: String = "",
        port: Int = defaultPort,
        authToken: String = "",
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds
    ) {
        self.host = host
        self.fallbackHost = fallbackHost
        self.port = port
        self.authToken = authToken
        self.timeoutSeconds = timeoutSeconds
    }

    var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedFallbackHost: String {
        fallbackHost.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedToken: String {
        authToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isConfigured: Bool {
        !trimmedHost.isEmpty || !trimmedFallbackHost.isEmpty
    }

    func validatedBaseURL(requireAuthToken: Bool = true) throws -> URL {
        let candidates = try validatedCandidateURLs(requireAuthToken: requireAuthToken)
        return candidates[0].url
    }

    func validatedCandidateURLs(
        requireAuthToken: Bool = true,
        preferredHost: String? = nil
    ) throws -> [(host: String, url: URL)] {
        guard (1...65535).contains(port) else {
            throw WiFiNameTagTransportError.invalidConfiguration("ポート番号は 1〜65535 の範囲で指定してください。")
        }

        let primary = trimmedHost
        let fallback = trimmedFallbackHost
        guard !primary.isEmpty || !fallback.isEmpty else {
            throw WiFiNameTagTransportError.invalidConfiguration("Raspberry Pi の IP アドレスまたはホスト名を入力してください。")
        }

        var orderedPairs: [(host: String, url: URL)] = []
        var seenLowerHosts = Set<String>()

        for candidate in [primary, fallback] where !candidate.isEmpty {
            let url = try Self.validatedHostURL(for: candidate, port: port)
            let key = candidate.lowercased()
            if seenLowerHosts.insert(key).inserted {
                orderedPairs.append((host: candidate, url: url))
            }
        }

        if requireAuthToken && trimmedToken.isEmpty {
            throw WiFiNameTagTransportError.invalidConfiguration("Raspberry Pi 側と一致する認証トークンを入力してください。")
        }

        if let preferred = preferredHost?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty,
           let preferredIndex = orderedPairs.firstIndex(where: { $0.host.caseInsensitiveCompare(preferred) == .orderedSame }),
           preferredIndex != 0 {
            let promoted = orderedPairs.remove(at: preferredIndex)
            orderedPairs.insert(promoted, at: 0)
        }

        return orderedPairs
    }

    static func validationErrorMessage(for host: String, allowEmpty: Bool = false) -> String? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return allowEmpty ? nil : "Raspberry Pi の IP アドレスまたはホスト名を入力してください。"
        }
        do {
            _ = try validatedHostURL(for: trimmed, port: defaultPort)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func validatedHostURL(for candidateHost: String, port: Int) throws -> URL {
        guard !candidateHost.isEmpty else {
            throw WiFiNameTagTransportError.invalidConfiguration("Raspberry Pi の IP アドレスまたはホスト名を入力してください。")
        }

        if candidateHost.contains("://") || candidateHost.contains("/") || candidateHost.contains("?") || candidateHost.contains(" ") {
            throw WiFiNameTagTransportError.invalidConfiguration("IP アドレスまたは .local ホスト名のみを入力してください（http:// やパスは不要です）。")
        }

        guard Self.isAllowedLocalHost(candidateHost) else {
            throw WiFiNameTagTransportError.nonLocalHostRejected(candidateHost)
        }

        var components = URLComponents()
        components.scheme = "http"
        components.host = candidateHost
        components.port = port
        guard let url = components.url else {
            throw WiFiNameTagTransportError.invalidConfiguration("接続先 URL を構築できませんでした。")
        }
        return url
    }

    static func isAllowedLocalHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }

        if lower == "localhost" || lower == "::1" || lower == "[::1]" {
            return true
        }

        // Allow mDNS .local hostnames (e.g. raspberrypi.local)
        if lower.hasSuffix(".local") && lower.count > 6 && !lower.contains("..") {
            return true
        }

        // Check IPv4 private / loopback / link-local ranges
        if let ipv4Octets = parseIPv4Octets(lower) {
            let b0 = ipv4Octets[0]
            let b1 = ipv4Octets[1]
            if b0 == 127 { return true }                          // Loopback 127.0.0.0/8
            if b0 == 10 { return true }                           // Private 10.0.0.0/8
            if b0 == 172 && (16...31).contains(b1) { return true } // Private 172.16.0.0/12
            if b0 == 192 && b1 == 168 { return true }             // Private 192.168.0.0/16
            if b0 == 169 && b1 == 254 { return true }             // Link-local 169.254.0.0/16
            return false
        }

        // Allow IPv6 link-local (fe80::) or unique-local (fc00::/7)
        let bareIPv6 = lower.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if bareIPv6.contains(":") {
            return bareIPv6.hasPrefix("fe80:") || bareIPv6.hasPrefix("fc") || bareIPv6.hasPrefix("fd")
        }

        // Allow single-label local hostname without dots (e.g., raspberrypi)
        if !lower.contains(".") {
            let allowedChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
            return lower.unicodeScalars.allSatisfy { allowedChars.contains($0) }
        }

        return false
    }

    private static func parseIPv4Octets(_ string: String) -> [Int]? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard !part.isEmpty, let value = Int(part), (0...255).contains(value) else {
                return nil
            }
            octets.append(value)
        }
        return octets
    }
}

// MARK: - HTTP Session Abstraction & Responses

protocol WiFiNameTagHTTPSessionProtocol: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: WiFiNameTagHTTPSessionProtocol {}

struct NameTagHealthResponse: Codable, Equatable, Sendable {
    let status: String
    let service: String?
    let displayBackend: String?
    let touchAvailable: Bool?
    let activeDisplayMode: String?
}

struct NameTagServerStatusResponse: Codable, Equatable, Sendable {
    let status: String
    let hasPayload: Bool
    let iphoneMode: String?
    let activeDisplayMode: String?
    let localModeOverride: Bool
    let updatedAt: String?
    let lastReceivedAt: String?
    let isStale: Bool
    let displayBackend: String?
    let rotation: Int?
    let touchAvailable: Bool?
    let touchStatus: String?
    let touchEventCount: Int?
}

struct NameTagSendResponse: Codable, Equatable, Sendable {
    let status: String
    let mode: String?
    let receivedAt: String?
    let rendered: Bool?
}

private struct NameTagServerErrorBody: Codable {
    let error: String?
}

enum WiFiNameTagTransportError: LocalizedError, Equatable {
    case invalidConfiguration(String)
    case nonLocalHostRejected(String)
    case unauthorized
    case invalidPayloadRejected(String)
    case serverError(statusCode: Int, message: String)
    case timedOut
    case unreachable(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let message):
            return message
        case .nonLocalHostRejected(let host):
            return "セキュリティ保護のためローカルネットワーク外のホスト（\(host)）へは送信できません。"
        case .unauthorized:
            return "認証に失敗しました（401/403）。Raspberry Pi 側の認証トークンを確認してください。"
        case .invalidPayloadRejected(let detail):
            return "名札データの形式エラーにより拒否されました（\(detail)）。"
        case .serverError(let code, let message):
            return "Raspberry Pi 側エラー（HTTP \(code)）: \(message)"
        case .timedOut:
            return "接続がタイムアウトしました。同一 Wi-Fi 接続とサーバー起動状態を確認してください。"
        case .unreachable(let detail):
            return "Raspberry Pi に接続できませんでした（\(detail)）。"
        case .invalidResponse:
            return "Raspberry Pi から不正なレスポンスが返されました。"
        }
    }
}

// MARK: - Wi-Fi NameTag Transport

struct WiFiNameTagTransport: NameTagTransportProtocol {
    let configuration: NameTagWiFiConfiguration
    let defaultProfile: UserProfile?
    let lastConnectionSucceeded: Bool?
    let preferredHost: String?
    private let session: any WiFiNameTagHTTPSessionProtocol

    init(
        configuration: NameTagWiFiConfiguration,
        defaultProfile: UserProfile? = nil,
        lastConnectionSucceeded: Bool? = nil,
        preferredHost: String? = nil,
        session: any WiFiNameTagHTTPSessionProtocol = URLSession.shared
    ) {
        self.configuration = configuration
        self.defaultProfile = defaultProfile
        self.lastConnectionSucceeded = lastConnectionSucceeded
        self.preferredHost = preferredHost
        self.session = session
    }

    var isConnected: Bool {
        configuration.isConfigured && lastConnectionSucceeded == true
    }

    var deviceStatusDescription: String {
        guard configuration.isConfigured else {
            return "未設定（Raspberry Pi の IP アドレスを入力してください）"
        }
        let endpoint = endpointSummary
        switch lastConnectionSucceeded {
        case true:
            return "接続確認済み（\(endpoint)）"
        case false:
            return "接続失敗・未接続（\(endpoint)）"
        default:
            return "設定済み・未確認（\(endpoint)）"
        }
    }

    private var endpointSummary: String {
        let primary = configuration.trimmedHost
        let fallback = configuration.trimmedFallbackHost
        if lastConnectionSucceeded == true,
           let preferred = preferredHost?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty,
           [primary, fallback].contains(where: { !$0.isEmpty && $0.caseInsensitiveCompare(preferred) == .orderedSame }) {
            return "\(preferred):\(configuration.port)"
        }
        if !primary.isEmpty && !fallback.isEmpty && primary.caseInsensitiveCompare(fallback) != .orderedSame {
            return "\(primary) / \(fallback):\(configuration.port)"
        }
        let singleHost = primary.isEmpty ? fallback : primary
        return "\(singleHost):\(configuration.port)"
    }

    func testConnection() async throws -> NameTagHealthResponse {
        try await testConnectionWithHost().value
    }

    func testConnectionWithHost() async throws -> (value: NameTagHealthResponse, host: String) {
        try await executeWithFallback(pathComponents: ["health"], method: "GET")
    }

    func fetchStatus() async throws -> NameTagServerStatusResponse {
        try await fetchStatusWithHost().value
    }

    func fetchStatusWithHost() async throws -> (value: NameTagServerStatusResponse, host: String) {
        try await executeWithFallback(pathComponents: ["api", "status"], method: "GET")
    }

    func sendPreviewPayload(_ payload: NameTagPayload) async throws {
        _ = try await sendNameTagPayload(payload, profile: defaultProfile)
    }

    @discardableResult
    func sendNameTagPayload(
        _ payload: NameTagPayload,
        profile: UserProfile?
    ) async throws -> NameTagSendResponse {
        try await sendNameTagPayloadWithHost(payload, profile: profile).value
    }

    func sendNameTagPayloadWithHost(
        _ payload: NameTagPayload,
        profile: UserProfile?
    ) async throws -> (value: NameTagSendResponse, host: String) {
        // Treat every caller, including manual, recovery, retry, and auto-sync, as untrusted.
        // Only the mode is used; never serialize the caller's profile or measurements.
        let demoPayload = NameTagDemo.payload(mode: payload.displayMode)
        let wirePayload = NameTagWirePayload.make(from: demoPayload)
        let encodedBody = try JSONEncoder().encode(wirePayload)
        return try await executeWithFallback(
            pathComponents: ["api", "nametag"],
            method: "POST",
            body: encodedBody
        )
    }

    private func executeWithFallback<ResponseType: Decodable>(
        pathComponents: [String],
        method: String,
        body: Data? = nil
    ) async throws -> (value: ResponseType, host: String) {
        let candidates = try configuration.validatedCandidateURLs(
            requireAuthToken: true,
            preferredHost: preferredHost
        )

        for (index, candidate) in candidates.enumerated() {
            var targetURL = candidate.url
            for component in pathComponents {
                targetURL = targetURL.appendingPathComponent(component)
            }
            let request = makeAuthorizedJSONRequest(url: targetURL, method: method, body: body)

            do {
                let (data, response) = try await performRequest(request)
                try validateHTTPStatus(response, data: data)

                do {
                    let decoded = try JSONDecoder().decode(ResponseType.self, from: data)
                    return (decoded, candidate.host)
                } catch {
                    throw WiFiNameTagTransportError.invalidResponse
                }
            } catch let error as WiFiNameTagTransportError {
                let hasNextCandidate = index < (candidates.count - 1)
                if hasNextCandidate && Self.shouldFallbackToNextHost(for: error) {
                    continue
                }
                throw error
            }
        }

        throw WiFiNameTagTransportError.invalidConfiguration("接続先が設定されていません。")
    }

    private static func shouldFallbackToNextHost(for error: WiFiNameTagTransportError) -> Bool {
        switch error {
        case .timedOut, .unreachable:
            return true
        case .invalidConfiguration, .nonLocalHostRejected, .unauthorized, .invalidPayloadRejected, .serverError, .invalidResponse:
            return false
        }
    }

    private func makeAuthorizedJSONRequest(
        url: URL,
        method: String,
        body: Data? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = configuration.timeoutSeconds
        request.setValue("Bearer \(configuration.trimmedToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch let urlError as URLError {
            if urlError.code == .timedOut {
                throw WiFiNameTagTransportError.timedOut
            }
            throw WiFiNameTagTransportError.unreachable(urlError.localizedDescription)
        } catch let transportError as WiFiNameTagTransportError {
            throw transportError
        } catch {
            throw WiFiNameTagTransportError.unreachable(error.localizedDescription)
        }
    }

    private func validateHTTPStatus(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WiFiNameTagTransportError.invalidResponse
        }
        switch httpResponse.statusCode {
        case 200...299:
            return
        case 401, 403:
            throw WiFiNameTagTransportError.unauthorized
        case 400, 413, 415, 422:
            let detail = decodeServerErrorMessage(from: data) ?? "HTTP \(httpResponse.statusCode)"
            throw WiFiNameTagTransportError.invalidPayloadRejected(detail)
        default:
            let detail = decodeServerErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode)
            throw WiFiNameTagTransportError.serverError(statusCode: httpResponse.statusCode, message: detail)
        }
    }

    private func decodeServerErrorMessage(from data: Data) -> String? {
        guard !data.isEmpty,
              let body = try? JSONDecoder().decode(NameTagServerErrorBody.self, from: data),
              let msg = body.error?.trimmingCharacters(in: .whitespacesAndNewlines),
              !msg.isEmpty else {
            return nil
        }
        return msg
    }
}
