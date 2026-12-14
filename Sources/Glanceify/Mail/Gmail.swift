import AppKit
import CryptoKit
import Network
import Security

/// Refresh tokens live in the login keychain, one item per Gmail address.
nonisolated enum Keychain {
    private static let service = "app.glanceify.Glanceify.gmail"

    static func set(_ value: String, account: String) -> Bool {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData] = Data(value.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func get(account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(query as CFDictionary)
    }
}

nonisolated struct MailItem: Identifiable, Equatable, Sendable {
    var id: String
    var account: String
    var sender: String
    var subject: String
    var date: Date
    var snippet: String = ""
}

nonisolated enum GmailError: Error, Equatable {
    /// The refresh token was revoked or expired: the account must be connected again.
    case needsReconnect
    case network
    case http(Int)
    case badResponse
}

/// Gmail REST calls with the read-only metadata scope: headers only, never message bodies.
nonisolated enum GmailAPI {
    static let scope = "https://www.googleapis.com/auth/gmail.metadata"
    static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    static let base = "https://gmail.googleapis.com/gmail/v1/users/me"

    static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").utf8)
    }

    static func token(_ fields: [String: String]) async throws -> [String: Any] {
        guard let url = URL(string: tokenEndpoint) else { throw GmailError.badResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(fields)
        request.timeoutInterval = 20
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch { throw GmailError.network }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if status == 400 || status == 401, object["error"] as? String == "invalid_grant" { throw GmailError.needsReconnect }
        guard status == 200 else { throw GmailError.http(status) }
        return object
    }

    static func get(_ path: String, accessToken: String) async throws -> [String: Any] {
        guard let url = URL(string: base + path) else { throw GmailError.badResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch { throw GmailError.network }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw GmailError.http(status) }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw GmailError.badResponse }
        return object
    }

    /// "Ana Pérez <ana@x.com>" -> "Ana Pérez"; a bare address stays as it is.
    static func senderName(_ header: String) -> String {
        guard let open = header.lastIndex(of: "<") else { return header.trimmingCharacters(in: .whitespaces) }
        let name = header[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        return name.isEmpty ? header[header.index(after: open)...].trimmingCharacters(in: CharacterSet(charactersIn: "> ")) : name
    }
}

/// OAuth 2.0 for installed apps: system browser, loopback redirect on 127.0.0.1, PKCE.
final class GmailAuthorizer {
    private var listener: NWListener?
    private var completion: ((Result<String, GmailError>) -> Void)?
    private var verifier = ""
    private var state = ""
    private var redirect = ""
    private var clientID = ""
    private var clientSecret = ""

    private static func randomToken(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Opens the Google consent page. Completes with the connected address.
    func connect(clientID: String, clientSecret: String, completion: @escaping (Result<String, GmailError>) -> Void) {
        cancel()
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.completion = completion
        verifier = Self.randomToken(48)
        state = Self.randomToken(16)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        guard let listener = try? NWListener(using: parameters) else {
            finish(.failure(.network))
            return
        }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] update in
            MainActor.assumeIsolated {
                if case .ready = update, let port = listener.port?.rawValue { self?.openBrowser(port: port) }
                if case .failed = update { self?.finish(.failure(.network)) }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.handle(connection) }
        }
        listener.start(queue: .main)
    }

    func cancel() {
        listener?.cancel()
        listener = nil
        completion = nil
    }

    private func openBrowser(port: UInt16) {
        redirect = "http://127.0.0.1:\(port)"
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var components = URLComponents(string: GmailAPI.authEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: GmailAPI.scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        if let url = components?.url { NSWorkspace.shared.open(url) } else { finish(.failure(.badResponse)) }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            MainActor.assumeIsolated {
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let items = URLComponents(string: "http://127.0.0.1" + target)?.queryItems ?? []
                let code = items.first { $0.name == "code" }?.value
                let ok = code != nil && items.first { $0.name == "state" }?.value == self?.state
                let message = ok
                    ? loc("Account connected. You can close this tab.", "Cuenta conectada. Ya puedes cerrar esta pestaña.")
                    : loc("Couldn't connect the account. Go back to Glanceify and try again.", "No se pudo conectar la cuenta. Vuelve a Glanceify e inténtalo de nuevo.")
                let body = "<html><body style='font:17px -apple-system;padding:48px'>\(message)</body></html>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                // Browsers also ask for /favicon.ico; only the request carrying the code counts.
                guard target.contains("code=") || target.contains("error=") else { return }
                if ok, let code { self?.exchange(code) } else { self?.finish(.failure(.badResponse)) }
            }
        }
    }

    private func exchange(_ code: String) {
        var fields = [
            "grant_type": "authorization_code", "code": code, "code_verifier": verifier,
            "client_id": clientID, "redirect_uri": redirect,
        ]
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        Task {
            do {
                let tokens = try await GmailAPI.token(fields)
                guard let access = tokens["access_token"] as? String, let refresh = tokens["refresh_token"] as? String else {
                    throw GmailError.badResponse
                }
                let profile = try await GmailAPI.get("/profile", accessToken: access)
                guard let address = profile["emailAddress"] as? String, Keychain.set(refresh, account: address) else {
                    throw GmailError.badResponse
                }
                self.finish(.success(address))
            } catch let error as GmailError {
                self.finish(.failure(error))
            } catch {
                self.finish(.failure(.network))
            }
        }
    }

    private func finish(_ result: Result<String, GmailError>) {
        let callback = completion
        cancel()
        callback?(result)
    }
}
