import CryptoKit
import Foundation
import Security

/// The P-256 key a session's tokens are bound to. It never leaves the Secure Enclave where there is one.
public enum DPoPKey: Sendable {
    case enclave(SecureEnclave.P256.Signing.PrivateKey)
    case software(P256.Signing.PrivateKey)

    public static func make() throws -> DPoPKey {
        guard SecureEnclave.isAvailable else { return .software(P256.Signing.PrivateKey()) }
        // Uploads refresh in the background, so the key has to work while the phone is locked.
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil) else {
            throw AtprotoError.keychain
        }
        do { return .enclave(try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)) } catch { throw AtprotoError.keychain }
    }

    struct Stored: Codable, Sendable {
        let enclave: Bool
        /// For an enclave key, an encrypted blob only this device's enclave can use.
        let data: Data
    }

    var stored: Stored {
        switch self {
        case .enclave(let key): Stored(enclave: true, data: key.dataRepresentation)
        case .software(let key): Stored(enclave: false, data: key.rawRepresentation)
        }
    }

    init(_ stored: Stored) throws {
        do {
            self = stored.enclave
                ? .enclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: stored.data))
                : .software(try P256.Signing.PrivateKey(rawRepresentation: stored.data))
        } catch { throw AtprotoError.keychain }
    }

    private var publicKey: P256.Signing.PublicKey {
        switch self {
        case .enclave(let key): key.publicKey
        case .software(let key): key.publicKey
        }
    }

    private func sign(_ content: Data) throws -> Data {
        switch self {
        case .enclave(let key): try key.signature(for: content).rawRepresentation
        case .software(let key): try key.signature(for: content).rawRepresentation
        }
    }

    /// An RFC 9449 proof for one request. `accessToken` is set for calls to the PDS.
    func proof(method: String, url: URL, nonce: String?, accessToken: String? = nil, now: Date = .now) throws -> String {
        struct Key: Encodable { let crv = "P-256", kty = "EC"; let x, y: String }
        struct Header: Encodable { let typ = "dpop+jwt", alg = "ES256"; let jwk: Key }
        struct Claims: Encodable { let jti, htm, htu: String; let iat: Int; let nonce, ath: String? }

        guard var target = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw AtprotoError.invalidResponse }
        target.query = nil
        target.fragment = nil
        let point = publicKey.rawRepresentation
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let header = try encoder.encode(Header(jwk: Key(x: point.prefix(32).base64URL, y: point.suffix(32).base64URL)))
        let claims = try encoder.encode(Claims(
            jti: randomToken(), htm: method, htu: target.string ?? "", iat: Int(now.timeIntervalSince1970), nonce: nonce,
            ath: accessToken.map { Data(SHA256.hash(data: Data($0.utf8))).base64URL }
        ))
        let content = "\(header.base64URL).\(claims.base64URL)"
        return "\(content).\(try sign(Data(content.utf8)).base64URL)"
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// 256 random bits. `UInt8.random` uses the system's cryptographic generator.
func randomToken() -> String {
    Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64URL
}
