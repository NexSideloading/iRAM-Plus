//
//  Shared.swift
//  iRAM-Plus
//
//  SideSign / AnisetteKit integration.
//

import SwiftUI
import CryptoKit
import SideSign
import AnisetteKit

class AlertHelper<T>: ObservableObject {
    @Published var show = false
    private var result: T?
    private var continuation: CheckedContinuation<Void, Never>?

    func open() async -> T? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            Task { @MainActor [weak self] in self?.show = true }
        }
        return result
    }

    func close(result: T?) {
        if let continuation {
            self.result = result
            continuation.resume()
            self.continuation = nil
        }
        DispatchQueue.main.async { self.show = false }
    }
}

typealias YesNoHelper = AlertHelper<Bool>

class InputHelper: AlertHelper<String> {
    @Published var initVal = ""
    func open(initVal: String) async -> String? {
        self.initVal = initVal
        return await super.open()
    }
    override func open() async -> String? {
        initVal = ""
        return await super.open()
    }
}

extension String: @retroactive Error {}
extension String: @retroactive LocalizedError {
    public var errorDescription: String? { self }
    var loc: String { self }
    func localizeWithFormat(_ arguments: CVarArg...) -> String {
        String.localizedStringWithFormat(self.loc, arguments)
    }
}

class SharedModel: ObservableObject {
    @Published var isLogin = false
    @AppStorage("AnisetteServer") var anisetteServerURL = "https://new.ani.sidestore.io"
    @AppStorage("AnisetteClientInfoV3") var anisetteClientInfo = "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    @AppStorage("AnisetteUAV3") var anisetteUA = "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0"
    @Published var anisetteHeader: AnisetteRequestHeaders?
    var session: Session?
    var account: Account?
    var team: Team?
}

class DataManager {
    static let shared = DataManager()
    let model = SharedModel()

    static func fetchAnisetteData(
        logger: (((String) async -> Void))? = nil
    ) async throws -> AnisetteData {
        let sharedModel = DataManager.shared.model
        let server = sharedModel.anisetteServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: server),
              url.host != nil,
              let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme) else {
            throw SideSign.AnisetteError.invalidURL
        }

        await logger?("Anisette URL: \(url.absoluteString)\n")
        let keychain = Keychain.shared
        let savedIdentifier = keychain.anisetteDeviceIdentifier
        let identifier = savedIdentifier ?? UUID()
        let savedBlob = savedIdentifier == nil ? nil : keychain.adiPb.flatMap { Data(base64Encoded: $0) }

        let manager = AnisetteDataManager(mode: .remote(server: url))
        // Keep Apple's provisioning identity consistent with the UUID sent to
        // the remote V3 service. StosSign and isideload derive MD-LU from these bytes.
        let identifierBytes = withUnsafeBytes(of: identifier.uuid) { Data($0) }
        let localUserID = SHA256.hash(data: identifierBytes)
            .map { String(format: "%02x", Int($0)) }
            .joined()

        let headers = AnisetteRequestHeaders().with {
            $0.clientInfo = sharedModel.anisetteClientInfo
            $0.userAgent = sharedModel.anisetteUA
            $0.deviceID = identifier.uuidString.uppercased()
            $0.localUserID = localUserID
            $0.serialNumber = "C02000000000"
        }
        sharedModel.anisetteHeader = headers

        let result: (data: AnisetteData, newAdiBlob: Data?)
        do {
            result = try await manager.fetchAnisetteData(
                identifier: identifier,
                existingAdiBlob: savedBlob,
                headers: headers
            )
        } catch SideSign.AnisetteError.badServerResponse(_, let payload)
            where savedBlob != nil && payload.contains("-45061") && !Task.isCancelled {
            await logger?("Anisette provisioning expired. Retrying with a fresh provisioning session...\n")
            keychain.adiPb = nil
            result = try await manager.fetchAnisetteData(identifier: identifier, headers: headers)
        }

        guard !Task.isCancelled else { throw CancellationError() }
        if let newBlob = result.newAdiBlob {
            keychain.identifier = withUnsafeBytes(of: identifier.uuid) {
                Data($0).base64EncodedString()
            }
            keychain.adiPb = newBlob.base64EncodedString()
        }
        await logger?("Successfully fetched Anisette data\n")
        return result.data
    }
}

extension Error {
    var detailedDescription: String {
        let localizedError = self as? LocalizedError
        var lines: [String] = []
        if let description = localizedError?.errorDescription, !description.isEmpty {
            lines.append(description)
        } else {
            lines.append((self as NSError).localizedDescription)
        }
        if let failureReason = localizedError?.failureReason { lines.append("Reason: \(failureReason)") }
        if let recoverySuggestion = localizedError?.recoverySuggestion { lines.append("Suggestion: \(recoverySuggestion)") }
        let nsError = self as NSError
        if nsError.domain != NSCocoaErrorDomain || nsError.code != 0 {
            lines.append("Domain: \(nsError.domain)")
            lines.append("Code: \(nsError.code)")
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            lines.append("Underlying: \(underlying.detailedDescription)")
        }
        return lines.joined(separator: "\n")
    }
}
