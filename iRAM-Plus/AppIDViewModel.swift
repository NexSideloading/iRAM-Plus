//
//  AppIDViewModel.swift
//  iRAM-Plus
//
//  Created by NovaDev404
//

import SwiftUI
import Foundation
import StosSign_API
import StosSign_Common

final class AppIDModel: ObservableObject, Hashable {
    static func == (lhs: AppIDModel, rhs: AppIDModel) -> Bool {
        lhs === rhs
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }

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
        @Sendable func logging(text: String) {
            Task { @MainActor [weak self] in
                self?.result += "\(text)\n"
            }
        }

        logging(text: "=== Starting Memory Limit Enablement ===")

        guard let team = DataManager.shared.model.team,
              let session = DataManager.shared.model.session else {
            logging(text: "ERROR: No team or session found. Please log in first.")
            throw "Please Login First"
        }

        let enableIncreasedMemoryLimit = UserDefaults.standard.bool(
            forKey: "enableIncreasedMemoryLimit"
        )
        let enableExtendedVirtualAddressing = UserDefaults.standard.bool(
            forKey: "enableExtendedVirtualAddressing"
        )

        var capabilities: [String] = []
        if enableIncreasedMemoryLimit {
            // Keep IML isolated. The upstream direct Developer Services flow sends
            // this capability on its own rather than combining it with EVA.
            capabilities = ["INCREASED_MEMORY_LIMIT"]
        } else if enableExtendedVirtualAddressing {
            capabilities = ["EXTENDED_VIRTUAL_ADDRESSING"]
        }

        guard !capabilities.isEmpty else {
            throw "Enable at least one capability in Settings before continuing."
        }

        logging(text: "Team: \(team.identifier.prefix(8))...")
        logging(text: "App ID: \(appID.name) (\(appID.bundleIdentifier))")
        logging(text: "Capabilities requested: \(capabilities.joined(separator: ", "))")
        if enableIncreasedMemoryLimit && enableExtendedVirtualAddressing {
            logging(text: "Extended Virtual Addressing was not included; Increased Memory Limit is prioritised.")
        }
        logging(text: "Sending a direct Apple Developer Services request...")

        do {
            let statusCode = try await AppleDeveloperServices.updateCapabilities(
                for: appID,
                capabilities: capabilities,
                team: team,
                session: session
            )

            logging(text: "Apple accepted the capability update (HTTP \(statusCode)).")
            var successMessage = "Apple accepted the capability update."

            if enableIncreasedMemoryLimit && enableExtendedVirtualAddressing {
                successMessage += "\n\nExtended Virtual Addressing was not included in this request. iRAM+ sends one capability at a time and prioritises Increased Memory Limit when both options are selected."
            }

            if enableIncreasedMemoryLimit {
                logging(text: "Checking the downloaded provisioning profile...")
                do {
                    let isEnabled = try await AppleDeveloperServices.verifyIncreasedMemoryLimit(
                        for: appID,
                        team: team,
                        session: session
                    )

                    if isEnabled {
                        logging(text: "Verified: the provisioning profile contains the Increased Memory Limit entitlement.")
                        successMessage += "\n\nVerified: Increased Memory Limit is present in the downloaded provisioning profile."
                    } else {
                        logging(text: "The profile was downloaded, but the Increased Memory Limit entitlement was not present yet.")
                        successMessage += "\n\nThe profile check has not picked up Increased Memory Limit yet. Refresh or regenerate the provisioning profile, then sign and reinstall the app."
                    }
                } catch {
                    logging(text: "Profile verification could not be completed: \(error.localizedDescription)")
                    successMessage += "\n\nApple accepted the request, but iRAM+ could not verify the downloaded provisioning profile: \(error.localizedDescription)"
                }
            }

            if UserDefaults.standard.bool(forKey: "enableDebugging") {
                successMessage += "\n\nApple response: HTTP \(statusCode)"
            }

            result = successMessage
            logging(text: "=== Capability update request completed ===")
        } catch {
            logging(text: "ERROR: \(error.localizedDescription)")
            logging(text: "=== Capability update failed ===")
            throw error
        }
    }
}

final class AppIDViewModel: ObservableObject {
    @Published var appIDs: [AppIDModel] = []

    func fetchAppIDs() async throws {
        guard let team = DataManager.shared.model.team,
              let session = DataManager.shared.model.session else {
            throw "Please Login First"
        }

        let ids = try await AppleAPI.shared.fetchAppIDsForTeam(
            team: team,
            session: session
        )

        await MainActor.run {
            appIDs = ids.map { AppIDModel(appID: $0) }
        }
    }
}
