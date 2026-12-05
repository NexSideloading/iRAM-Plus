//
//  LoginViewModel.swift
//  iRAM-Plus
//
//  SideSign authentication with cancellable two-factor continuation.
//

import SwiftUI
import SideSign
import AnisetteKit

@MainActor
final class LoginViewModel: ObservableObject {
    @Published var appleAccount = ""
    @Published var password = ""
    @Published var needVerificationCode = false
    @Published var verificationCode = ""
    @Published var loginModalShow = false
    @Published var teamSelectionShow = false
    @Published var isLoginInProgress = false
    @Published private(set) var isVerificationCodeSubmitting = false
    @Published var logs = ""
    @Published var availableTeams: [Team] = []
    var progressCallback: ((Double, String) -> Void)?
    private var verificationCodeContinuation: CheckedContinuation<TwoFactorResponse, Never>?
    private var isAuthenticationCancellationRequested = false

    func submitVerificationCode() {
        guard !isVerificationCodeSubmitting,
              let continuation = verificationCodeContinuation else { return }
        verificationCodeContinuation = nil
        isVerificationCodeSubmitting = true
        continuation.resume(returning: .verificationCode(verificationCode))
    }

    func cancelAuthentication() {
        guard isLoginInProgress else { return }
        isAuthenticationCancellationRequested = true
        let continuation = verificationCodeContinuation
        verificationCodeContinuation = nil
        needVerificationCode = false
        verificationCode = ""
        isVerificationCodeSubmitting = false
        continuation?.resume(returning: .cancel)
    }

    func authenticate() async throws -> Bool {
        guard !isLoginInProgress else { return false }
        logs = ""
        isLoginInProgress = true
        isAuthenticationCancellationRequested = false
        DataManager.shared.model.isLogin = false
        progressCallback?(0, "Starting authentication...")

        defer {
            verificationCodeContinuation = nil
            appleAccount = ""
            password = ""
            needVerificationCode = false
            verificationCode = ""
            isLoginInProgress = false
            isVerificationCodeSubmitting = false
            isAuthenticationCancellationRequested = false
        }

        do {
            DeveloperPortal.shared.customHeaders.grandSlam.userAgent = DataManager.shared.model.anisetteUA
            DeveloperPortal.shared.customHeaders.appleAuth.userAgent = DataManager.shared.model.anisetteUA

            progressCallback?(0.1, "Fetching Anisette data...")
            logs += "Fetching Anisette data...\n"
            let anisetteData = try await DataManager.fetchAnisetteData { [weak self] message in
                await MainActor.run { self?.logs += message }
            }
            guard !isAuthenticationCancellationRequested else { throw CancellationError() }

            progressCallback?(0.35, "Authenticating with Apple...")
            logs += "Starting Apple authentication...\n"
            let authentication = try await DeveloperPortal.shared.authenticate(
                appleID: appleAccount,
                password: password,
                anisetteData: anisetteData,
                xcodeVersion: "26.0",
                verificationHandler: { [weak self] request in
                    guard let self else { return .cancel }
                    return await self.respondToVerification(request)
                }
            )
            guard !isAuthenticationCancellationRequested else { throw CancellationError() }

            progressCallback?(0.7, "Fetching developer teams...")
            logs += "Apple authentication succeeded.\nFetching developer teams...\n"
            let teams = try await DeveloperPortal.shared.fetchTeams(
                for: authentication.account,
                session: authentication.session
            )
            guard !isAuthenticationCancellationRequested else { throw CancellationError() }

            DataManager.shared.model.account = authentication.account
            DataManager.shared.model.session = authentication.session
            availableTeams = teams
            guard let firstTeam = teams.first else {
                throw "No developer teams were returned for this Apple Account."
            }

            DataManager.shared.model.team = firstTeam
            DataManager.shared.model.isLogin = true
            logs += "Fetched \(teams.count) developer team(s).\n"
            logs += "Selected team: \(firstTeam.name) (\(firstTeam.identifier)).\n"
            progressCallback?(1, "Successfully signed in")
            return true
        } catch {
            if isAuthenticationCancellationRequested { throw CancellationError() }
            logs += "Authentication failed: \(error.localizedDescription)\n"
            if let localized = error as? LocalizedError,
               let reason = localized.failureReason {
                logs += "Reason: \(reason)\n"
            }
            throw error
        }
    }

    private func respondToVerification(_ request: TwoFactorRequest) async -> TwoFactorResponse {
        guard !isAuthenticationCancellationRequested else { return .cancel }
        if case .selectDeliveryMethod(let preferredMode, let phoneNumbers) = request {
            switch preferredMode {
            case .trustedDevice: return .requestTrustedDevice
            case .sms: return .requestSMS(phoneID: phoneNumbers.first?.id ?? "1")
            case .voice: return .requestVoice(phoneID: phoneNumbers.first?.id ?? "1")
            }
        }
        if let error = request.error { logs += "\(error)\n" }
        return await withCheckedContinuation { continuation in
            verificationCodeContinuation = continuation
            verificationCode = ""
            needVerificationCode = true
            isVerificationCodeSubmitting = false
        }
    }

    func login() async throws { _ = try await authenticate() }

    func resetVerificationCodeState() {
        isVerificationCodeSubmitting = false
        verificationCode = ""
    }
}
