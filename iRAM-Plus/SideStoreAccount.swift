//
//  SideStoreAccount.swift
//  iRAM-Plus
//
//  Supports legacy JSON and encrypted SideStore 2.0 .sideconf exports.
//

import Foundation
import CryptoKit
import SideSign

struct SideStoreAccount: Decodable {
    let version: String
    let email: String
    let password: String?
    let adiPB: String
    let localUser: String

    enum CodingKeys: String, CodingKey {
        case version
        case email
        case password
        case anisetteAdiBlob
        case anisetteIdentifier
        case adiPB
        case adiPb
        case adipb
        case localUser = "local_user"
        case localuser
        case localUserCamel = "localUser"
    }

    init(
        version: String = "2.0",
        email: String,
        password: String?,
        adiPB: String,
        localUser: String
    ) {
        self.version = version
        self.email = email
        self.password = password
        self.adiPB = adiPB
        self.localUser = localUser
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
        email = try container.decodeIfPresent(String.self, forKey: .email) ?? ""
        password = try container.decodeIfPresent(String.self, forKey: .password)
        adiPB = try container.decodeIfPresent(String.self, forKey: .anisetteAdiBlob)
            ?? container.decodeIfPresent(String.self, forKey: .adiPB)
            ?? container.decodeIfPresent(String.self, forKey: .adiPb)
            ?? container.decodeIfPresent(String.self, forKey: .adipb)
            ?? ""
        localUser = try container.decodeIfPresent(String.self, forKey: .anisetteIdentifier)
            ?? container.decodeIfPresent(String.self, forKey: .localUser)
            ?? container.decodeIfPresent(String.self, forKey: .localuser)
            ?? container.decodeIfPresent(String.self, forKey: .localUserCamel)
            ?? ""
    }
}

enum SideStoreAccountImportError: LocalizedError {
    case missingRequiredField(String)
    case invalidLocalUser
    case invalidFileFormat
    case passwordRequired
    case decryptionFailed

    var errorDescription: String? {
        switch self {
        case .missingRequiredField(let field):
            return "The SideStore account file is missing \(field)."
        case .invalidLocalUser:
            return "The SideStore account file has an invalid anisette identifier."
        case .invalidFileFormat:
            return "This file is not a readable SideStore account export."
        case .passwordRequired:
            return "This SideStore account export is encrypted and needs its export password."
        case .decryptionFailed:
            return "The password was incorrect, or the SideStore account file is damaged."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .missingRequiredField:
            return "Export the account again from SideStore and include its anisette account data."
        case .invalidLocalUser:
            return "The anisette identifier should be a base64-encoded 16-byte value."
        case .invalidFileFormat:
            return "Choose a plain SideStore account JSON file or an encrypted .sideconf export."
        case .passwordRequired:
            return "Enter the password you chose when exporting the .sideconf file from SideStore."
        case .decryptionFailed:
            return "Check the export password and try importing the original SideStore file again."
        }
    }
}

enum SideStoreConfigurationFile {
    private static let saltLength = 16
    private static let iterationCount = 10_000
    private static let minimumSealedBoxLength = 28

    private static func normalizedJSONData(_ data: Data) -> Data {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return Data(data.dropFirst(3))
        }
        return data
    }

    static func isPlainJSON(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: normalizedJSONData(data))) != nil
    }

    static func isEncrypted(_ data: Data) -> Bool {
        !isPlainJSON(data)
    }

    static func decrypt(_ data: Data, password: String) throws -> Data {
        guard data.count > saltLength else {
            throw SideStoreAccountImportError.invalidFileFormat
        }
        guard !password.isEmpty else {
            throw SideStoreAccountImportError.passwordRequired
        }

        let salt = Data(data.prefix(saltLength))
        let sealedBoxData = Data(data.dropFirst(saltLength))
        guard sealedBoxData.count >= minimumSealedBoxLength else {
            throw SideStoreAccountImportError.invalidFileFormat
        }

        let key = deriveKey(password: password, salt: salt)

        do {
            let sealedBox = try AES.GCM.SealedBox(combined: sealedBoxData)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw SideStoreAccountImportError.decryptionFailed
        }
    }

    /// PBKDF2-HMAC-SHA256, matching SideStore's 10,000-iteration 32-byte key.
    private static func deriveKey(password: String, salt: Data) -> SymmetricKey {
        let passwordKey = SymmetricKey(data: Data(password.utf8))

        var firstBlock = salt
        firstBlock.append(contentsOf: [0, 0, 0, 1])

        var u = Data(HMAC<SHA256>.authenticationCode(
            for: firstBlock,
            using: passwordKey
        ))
        var derived = u

        for _ in 1..<iterationCount {
            u = Data(HMAC<SHA256>.authenticationCode(for: u, using: passwordKey))
            for index in derived.indices {
                derived[index] ^= u[index]
            }
        }

        return SymmetricKey(data: derived)
    }
}

enum SideStoreAccountImporter {
    static func requiresPassword(for data: Data) -> Bool {
        SideStoreConfigurationFile.isEncrypted(data)
    }

    @discardableResult
    static func importAccount(
        from data: Data,
        filePassword: String? = nil
    ) throws -> SideStoreAccount {
        let jsonData: Data

        if SideStoreConfigurationFile.isEncrypted(data) {
            guard let filePassword, !filePassword.isEmpty else {
                throw SideStoreAccountImportError.passwordRequired
            }
            jsonData = try SideStoreConfigurationFile.decrypt(
                data,
                password: filePassword
            )
        } else if SideStoreConfigurationFile.isPlainJSON(data) {
            jsonData = SideStoreConfigurationFile.normalizedJSONData(data)
        } else {
            throw SideStoreAccountImportError.invalidFileFormat
        }

        let decoded: SideStoreAccount
        do {
            decoded = try JSONDecoder().decode(SideStoreAccount.self, from: jsonData)
        } catch {
            throw SideStoreAccountImportError.invalidFileFormat
        }

        let email = decoded.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let adiPB = decoded.adiPB.trimmingCharacters(in: .whitespacesAndNewlines)
        let localUser = decoded.localUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPassword = decoded.password?.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = (cleanPassword?.isEmpty == false) ? cleanPassword : nil

        guard !email.isEmpty else {
            throw SideStoreAccountImportError.missingRequiredField("email")
        }
        guard !adiPB.isEmpty else {
            throw SideStoreAccountImportError.missingRequiredField("anisetteAdiBlob / adiPB")
        }
        guard !localUser.isEmpty else {
            throw SideStoreAccountImportError.missingRequiredField("anisetteIdentifier / local_user")
        }
        guard let decodedLocalUser = Data(base64Encoded: localUser),
              decodedLocalUser.count == 16 else {
            throw SideStoreAccountImportError.invalidLocalUser
        }

        let account = SideStoreAccount(
            version: decoded.version,
            email: email,
            password: password,
            adiPB: adiPB,
            localUser: localUser
        )

        Keychain.shared.appleAccountEmailAddress = account.email
        Keychain.shared.appleAccountPassword = account.password
        Keychain.shared.adiPb = account.adiPB
        Keychain.shared.identifier = account.localUser
        AnisetteDataManager.shared.clearCache()

        return account
    }
}
