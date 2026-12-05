//
//  AppleDeveloperServices.swift
//  iRAM-Plus
//
//  Direct Apple Developer Services requests for capability updates.
//

import Foundation
import StosSign_API
import StosSign_Common

enum AppleDeveloperServicesError: LocalizedError {
    case invalidResponse
    case rejected(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Apple returned a response that iRAM+ could not read."
        case .rejected(let statusCode, let message):
            return "Apple rejected the capability update (HTTP \(statusCode)): \(message)"
        }
    }
}

enum AppleDeveloperServices {
    private static let increasedMemoryEntitlement =
        "com.apple.developer.kernel.increased-memory-limit"

    static func updateCapabilities(
        for appID: AppID,
        capabilities: [String],
        team: Team,
        session: AppleAPISession
    ) async throws -> Int {
        let url = AppleAPI.shared.v1URL
            .appendingPathComponent("bundleIds")
            .appendingPathComponent(appID.identifier)

        let capabilityData: [[String: Any]] = capabilities.map { capabilityID in
            [
                "type": "bundleIdCapabilities",
                "attributes": ["enabled": true, "settings": []],
                "relationships": [
                    "capability": [
                        "data": ["type": "capabilities", "id": capabilityID]
                    ]
                ]
            ]
        }

        let payload: [String: Any] = [
            "data": [
                "type": "bundleIds",
                "id": appID.identifier,
                "attributes": [
                    "identifier": appID.bundleIdentifier,
                    "teamId": team.identifier,
                    "seedId": team.identifier,
                    "bundleType": "bundle",
                    "name": appID.name,
                    "hasExclusiveManagedCapabilities": false
                ],
                "relationships": [
                    "bundleIdCapabilities": ["data": capabilityData]
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 45

        let anisette = session.anisetteData
        let clientTime = ISO8601DateFormatter().string(from: anisette.date)

        let headers: [String: String] = [
            "Content-Type": "application/vnd.api+json",
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "en-us",
            "User-Agent": "Xcode",
            "X-Apple-App-Info": "com.apple.gs.xcode.auth",
            "X-Xcode-Version": "27.0 (27A5218g)",
            "X-Apple-I-Identity-Id": session.dsid,
            "X-Apple-GS-Token": session.authToken,
            "X-Apple-I-MD-M": anisette.machineID,
            "X-Apple-I-MD": anisette.oneTimePassword,
            "X-Apple-I-MD-LU": anisette.localUserID,
            "X-Apple-I-MD-RINFO": "\(anisette.routingInfo)",
            "X-Mme-Device-Id": anisette.deviceUniqueIdentifier,
            "X-MMe-Client-Info": anisette.deviceDescription,
            "X-Apple-I-Client-Time": clientTime,
            "X-Apple-Locale": anisette.locale.identifier,
            "X-Apple-I-Locale": anisette.locale.identifier,
            "X-Apple-I-TimeZone": anisette.timeZone.abbreviation() ?? "GMT"
        ]
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AppleDeveloperServicesError.invalidResponse
        }

        let responseJSON = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let statusCode = httpResponse.statusCode

        if let apiMessage = errorMessage(in: responseJSON) {
            throw AppleDeveloperServicesError.rejected(
                statusCode: statusCode,
                message: apiMessage
            )
        }

        guard (200..<300).contains(statusCode) else {
            let responseText = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let message = responseText.isEmpty
                ? "The server did not provide an error description."
                : String(responseText.prefix(1200))
            throw AppleDeveloperServicesError.rejected(
                statusCode: statusCode,
                message: message
            )
        }

        if responseJSON == nil && !data.isEmpty {
            let responseText = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AppleDeveloperServicesError.rejected(
                statusCode: statusCode,
                message: responseText.isEmpty
                    ? "Apple returned a non-JSON response."
                    : String(responseText.prefix(1200))
            )
        }

        return statusCode
    }

    static func verifyIncreasedMemoryLimit(
        for appID: AppID,
        team: Team,
        session: AppleAPISession
    ) async throws -> Bool {
        let profile = try await AppleAPI.shared.fetchProvisioningProfileForAppID(
            appID: appID,
            deviceType: .iPhone,
            team: team,
            session: session
        )

        return profile.entitlements[increasedMemoryEntitlement]?.value as? Bool == true
    }

    private static func errorMessage(in response: [String: Any]?) -> String? {
        guard let response else { return nil }

        if let errors = response["errors"] as? [[String: Any]], !errors.isEmpty {
            let messages = errors.compactMap { error -> String? in
                (error["detail"] as? String)
                    ?? (error["title"] as? String)
                    ?? (error["code"] as? String)
            }
            if !messages.isEmpty {
                return messages.joined(separator: "; ")
            }
            return "Apple returned an API error without a description."
        }

        return response["error"] as? String
    }
}
