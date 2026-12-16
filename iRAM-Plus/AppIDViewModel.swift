//
//  AppIDViewModel.swift
//  iRAM-Plus
//
//  Created by NovaDev404
//

import SwiftUI
import Foundation
import SideSign
import AnisetteKit

@MainActor
final class AppIDModel: ObservableObject, Hashable {
    nonisolated static func == (lhs: AppIDModel, rhs: AppIDModel) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    let appID: AppID
    @Published var bundleID: String
    @Published var name: String
    @Published var result: String = ""

    init(appID: AppID) {
        self.appID = appID
        bundleID = appID.bundleIdentifier
        name = appID.name
    }

    func addIncreasedMemory() async throws {
        guard let team = DataManager.shared.model.team,
              let session = DataManager.shared.model.session else {
            throw "Please Login First"
        }

        result = "=== Starting Memory Limit Enablement ===\n"
        result += "Team: \(team.identifier)\nApp ID: \(appID.name) (\(appID.bundleIdentifier))\n"

        let enableIML = UserDefaults.standard.bool(forKey: "enableIncreasedMemoryLimit")
        let enableEVA = UserDefaults.standard.bool(forKey: "enableExtendedVirtualAddressing")
        let capabilities: [String]
        if enableIML {
            capabilities = ["INCREASED_MEMORY_LIMIT"]
        } else if enableEVA {
            capabilities = ["EXTENDED_VIRTUAL_ADDRESSING"]
        } else {
            throw "Enable at least one capability in Settings before continuing."
        }

        if enableIML && enableEVA {
            result += "Increased Memory Limit is submitted separately. Extended Virtual Addressing was not included.\n"
        }

        result += "Requesting: \(capabilities.joined(separator: ", "))\n"
        let statusCode = try await DeveloperPortal.shared.enableCapabilities(
            capabilities, for: appID, team: team, session: session
        )
        result += "Apple accepted the request (HTTP \(statusCode)).\n"

        var successMessage = "Apple accepted the capability update."
        if enableIML && enableEVA {
            successMessage += "\n\nExtended Virtual Addressing was not included. iRAM+ submits one capability at a time and prioritises Increased Memory Limit."
        }

        if enableIML {
            result += "Downloading a provisioning profile to verify the entitlement...\n"
            do {
                let profile = try await DeveloperPortal.shared.downloadProvisioningProfile(
                    for: appID, team: team, session: session
                )
                let enabled = profile.entitlements[
                    "com.apple.developer.kernel.increased-memory-limit"
                ] as? Bool == true
                if enabled {
                    result += "Verified: provisioning profile contains Increased Memory Limit.\n"
                    successMessage += "\n\nVerified: Increased Memory Limit is present in the downloaded provisioning profile."
                } else {
                    result += "The downloaded profile does not contain the entitlement yet.\n"
                    successMessage += "\n\nThe downloaded profile does not contain the entitlement yet. Refresh or regenerate the profile, then sign and reinstall the app."
                }
            } catch {
                result += "Profile verification could not be completed: \(error.localizedDescription)\n"
                successMessage += "\n\nApple accepted the request, but profile verification failed: \(error.localizedDescription)"
            }
        }

        if UserDefaults.standard.bool(forKey: "enableDebugging") {
            successMessage += "\n\nApple response: HTTP \(statusCode)"
        }
        result += "\n" + successMessage + "\n=== Capability update completed ==="
    }
}

@MainActor
final class AppIDViewModel: ObservableObject {
    @Published var appIDs: [AppIDModel] = []

    func fetchAppIDs() async throws {
        guard let team = DataManager.shared.model.team,
              let session = DataManager.shared.model.session else {
            throw "Please Login First"
        }
        let ids = try await DeveloperPortal.shared.fetchAppIDs(for: team, session: session)
        guard !ids.isEmpty else { throw "No App IDs were found for this developer team." }
        appIDs = ids.map { AppIDModel(appID: $0) }
    }
}

private extension DeveloperPortal {
    func enableCapabilities(
        _ capabilities: [String],
        for appID: AppID,
        team: Team,
        session: Session
    ) async throws -> Int {
        let url = servicesBaseURL.appendingPathComponent("bundleIds").appendingPathComponent(appID.identifier)
        let capabilityPayload: [[String: Any]] = capabilities.map { capabilityID in
            [
                "type": "bundleIdCapabilities",
                "attributes": ["enabled": true, "settings": []],
                "relationships": ["capability": ["data": ["type": "capabilities", "id": capabilityID]]]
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
                "relationships": ["bundleIdCapabilities": ["data": capabilityPayload]]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 45

        let anisetteData = try await DataManager.fetchAnisetteData()
        AnisetteDataManager.toHTTPHeaders(data: anisetteData).forEach {
            request.setValue($0.value, forHTTPHeaderField: $0.key)
        }

        let headers = customHeaders
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("en-us", forHTTPHeaderField: "Accept-Language")
        request.setValue(headers.developerServices.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(headers.grandSlam.authApp, forHTTPHeaderField: "X-Apple-App-Info")
        request.setValue(session.xcodeVersion, forHTTPHeaderField: "X-Xcode-Version")
        request.setValue(session.dsid, forHTTPHeaderField: "X-Apple-I-Identity-Id")
        request.setValue(session.authToken, forHTTPHeaderField: "X-Apple-GS-Token")
        request.setValue(anisetteData.locale, forHTTPHeaderField: "X-Apple-I-Locale")

        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let errors = body?["errors"] as? [[String: Any]], !errors.isEmpty {
            let message = errors.compactMap {
                ($0["detail"] as? String) ?? ($0["title"] as? String) ?? ($0["code"] as? String)
            }.joined(separator: "; ")
            throw "Apple rejected the capability update (HTTP \(statusCode)): \(message.isEmpty ? "Unknown Apple API error" : message)"
        }
        guard (200..<300).contains(statusCode), body?["data"] is [String: Any] else {
            let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw "Unable to update the App ID (HTTP \(statusCode)): \(raw.isEmpty ? "No server error details were returned." : String(raw.prefix(1200)))"
        }
        return statusCode
    }
}
