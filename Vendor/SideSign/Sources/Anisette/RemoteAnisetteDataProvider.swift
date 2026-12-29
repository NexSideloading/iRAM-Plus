//
//  RemoteAnisetteDataProvider.swift
//  SideSign
//
//  Created by Magesh K on 07/09/26.
//  Copyright © 2026 SideSign. All rights reserved.
//

import Foundation
import AnisetteKit

public struct RemoteAnisetteDataProvider: AnisetteDataProvider, Sendable {
    public var requiresLocalLibraries: Bool { false }

    public let serverURL: URL

    private final class ProvisioningSessionManager: @unchecked Sendable {
        private let lock = NSLock()
        private var counter: UInt32 = 0
        private var activeSessions: [UInt32: URLSessionWebSocketTask] = [:]

        func store(_ task: URLSessionWebSocketTask) -> UInt32 {
            lock.withLock {
                counter &+= 1
                if counter == 0 { counter = 1 }
                activeSessions[counter] = task
                return counter
            }
        }

        func retrieve(for session: UInt32) -> URLSessionWebSocketTask? {
            lock.withLock {
                activeSessions.removeValue(forKey: session)
            }
        }

        func cancelAll() {
            lock.withLock {
                for task in activeSessions.values {
                    task.cancel(with: .normalClosure, reason: nil)
                }
                activeSessions.removeAll()
            }
        }
    }

    private static let sessionManager = ProvisioningSessionManager()

    public init(serverURL: URL) {
        self.serverURL = serverURL
    }

    public func getAnisetteHeaders(
        libDir: String,
        provisioningDir: String,
        identifier: [UInt8],
        adiPb: [UInt8]
    ) async throws -> AnisetteDataResponse {
        // The V3 protocol uses Base64-encoded raw identifier bytes. This matches
        // isideload and StosSign; hex-encoding the UUID changes the server identity.
        let encodedIdentifier = Data(identifier).base64EncodedString()
        let baseURL = serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        // Prefer the V3 API. Only fall back to the legacy root endpoint when the
        // server explicitly does not expose the V3 route.
        if !adiPb.isEmpty {
            guard let v3HeadersURL = URL(string: "\(baseURL)/\(Constants.URLs.v3GetHeaders)") else {
                throw AnisetteError.invalidURL
            }

            var postReq = URLRequest(url: v3HeadersURL)
            postReq.timeoutInterval = Constants.Anisette.remoteRequestTimeout
            postReq.httpMethod = "POST"
            postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            postReq.setValue("application/json", forHTTPHeaderField: "Accept")
            postReq.cachePolicy = .reloadIgnoringLocalCacheData

            let payload: [String: String] = [
                "identifier": encodedIdentifier,
                "adi_pb": Data(adiPb).base64EncodedString()
            ]
            postReq.httpBody = try JSONSerialization.data(withJSONObject: payload)

            let (data, httpResp) = try await performRequestWithTransientRetry(
                postReq,
                endpoint: "V3 /get_headers"
            )

            if httpResp.isSuccess {
                let json = try decodeAnisetteJSON(
                    data,
                    response: httpResp,
                    endpoint: "V3 /get_headers"
                )
                if json["result"] == "GetHeadersError" {
                    let message = json["message"] ?? "GetHeadersError"
                    throw AnisetteError.badServerResponse(
                        statusCode: httpResp.statusCode,
                        payload: message
                    )
                }
                return try AnisetteDataResponse(from: json)
            }

            guard httpResp.statusCode == 404 || httpResp.statusCode == 405 else {
                throw AnisetteError.badServerResponse(
                    statusCode: httpResp.statusCode,
                    payload: responseDetails(data: data, response: httpResp)
                )
            }

            debugLog("[RemoteAnisetteDataProvider] V3 endpoint is unavailable (HTTP \(httpResp.statusCode)); trying legacy root endpoint.")
        }

        // Legacy V1 fallback. A malformed HTML/text response is reported as a
        // structured server error rather than leaking NSJSONSerialization 3840.
        var request = URLRequest(url: serverURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = Constants.Anisette.remoteRequestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, httpResp) = try await performRequestWithTransientRetry(
            request,
            endpoint: "legacy root"
        )
        guard httpResp.isSuccess else {
            throw AnisetteError.badServerResponse(
                statusCode: httpResp.statusCode,
                payload: responseDetails(data: data, response: httpResp)
            )
        }

        let json = try decodeAnisetteJSON(
            data,
            response: httpResp,
            endpoint: "legacy root"
        )
        return try AnisetteDataResponse(from: json)
    }

    public func startProvision(
        libDir: String,
        provisioningDir: String,
        identifier: [UInt8],
        spim: [UInt8]
    ) async throws -> (cpim: Data, session: UInt32) {
        let baseURL = serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let httpURL = URL(string: "\(baseURL)/\(Constants.URLs.v3ProvisioningSession)"),
              var webSocketComponents = URLComponents(url: httpURL, resolvingAgainstBaseURL: true) else {
            throw AnisetteError.invalidURL
        }
        webSocketComponents.scheme = (webSocketComponents.scheme == "http") ? "ws" : "wss"
        guard let webSocketURL = webSocketComponents.url else {
            throw AnisetteError.invalidURL
        }

        let webSocketTask = URLSession.shared.webSocketTask(with: webSocketURL)
        webSocketTask.resume()

        // Remote V3 provisioning expects the raw 16-byte identifier in Base64 form.
        let encodedIdentifier = Data(identifier).base64EncodedString()

        do {
            while true {
                let json = try await receiveWebSocketJSON(from: webSocketTask)
                guard let result = json["result"] as? String else {
                    throw AnisetteError.badServerResponse(statusCode: -1, payload: "Missing result in WebSocket response")
                }

                switch result {
                case "GiveIdentifier":
                    try await sendWebSocketJSON(["identifier": encodedIdentifier], to: webSocketTask)

                case "GiveStartProvisioningData":
                    let spimBase64 = Data(spim).base64EncodedString()
                    try await sendWebSocketJSON(["spim": spimBase64], to: webSocketTask)

                case "GiveEndProvisioningData":
                    guard let cpimBase64 = json["cpim"] as? String,
                          let cpimData = Data(base64Encoded: cpimBase64) else {
                        throw AnisetteError.badServerResponse(statusCode: -1, payload: "Missing or invalid cpim in GiveEndProvisioningData")
                    }
                    let sessionKey = Self.sessionManager.store(webSocketTask)
                    return (cpimData, sessionKey)

                default:
                    let msg = json["message"] as? String ?? result
                    throw AnisetteError.badServerResponse(statusCode: -1, payload: "Unexpected remote provisioning step: \(msg)")
                }
            }
        } catch {
            webSocketTask.cancel(with: .normalClosure, reason: nil)
            throw error
        }
    }

    public func endProvision(
        libDir: String,
        provisioningDir: String,
        identifier: [UInt8],
        session: UInt32,
        ptm: [UInt8],
        tk: [UInt8]
    ) async throws -> Data {
        guard let webSocketTask = Self.sessionManager.retrieve(for: session) else {
            throw AnisetteError.badServerResponse(statusCode: -1, payload: "Active WebSocket session not found for id \(session)")
        }
        defer {
            webSocketTask.cancel(with: .normalClosure, reason: nil)
        }

        let ptmBase64 = Data(ptm).base64EncodedString()
        let tkBase64 = Data(tk).base64EncodedString()
        try await sendWebSocketJSON(["ptm": ptmBase64, "tk": tkBase64], to: webSocketTask)

        while true {
            let json = try await receiveWebSocketJSON(from: webSocketTask)
            guard let result = json["result"] as? String else {
                throw AnisetteError.badServerResponse(statusCode: -1, payload: "Missing result in WebSocket response")
            }

            switch result {
            case "ProvisioningSuccess":
                guard let adiPbStr = json["adi_pb"] as? String,
                      let adiPbData = Data(base64Encoded: adiPbStr), !adiPbData.isEmpty else {
                    throw AnisetteError.badServerResponse(statusCode: -1, payload: "Missing/invalid adi_pb in ProvisioningSuccess")
                }
                return adiPbData

            default:
                let msg = json["message"] as? String ?? result
                throw AnisetteError.badServerResponse(statusCode: -1, payload: "Remote provisioning end error: \(msg)")
            }
        }
    }

    private func performRequestWithTransientRetry(
        _ request: URLRequest,
        endpoint: String
    ) async throws -> (Data, HTTPURLResponse) {
        let retryableStatuses: Set<Int> = [500, 502, 503, 504]
        let retryableURLErrorCodes: Set<Int> = [-1001, -1003, -1004, -1005]
        let maximumAttempts = 3
        var lastError: Error?

        for attempt in 1...maximumAttempts {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw AnisetteError.badServerResponse(
                        statusCode: -1,
                        payload: "\(endpoint) returned a non-HTTP response."
                    )
                }

                if retryableStatuses.contains(httpResponse.statusCode), attempt < maximumAttempts {
                    debugLog("[RemoteAnisetteDataProvider] \(endpoint) returned HTTP \(httpResponse.statusCode); retrying (\(attempt + 1)/\(maximumAttempts)).")
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000)
                    continue
                }

                return (data, httpResponse)
            } catch {
                lastError = error
                let nsError = error as NSError
                let isTransientNetworkError =
                    nsError.domain == NSURLErrorDomain
                    && retryableURLErrorCodes.contains(nsError.code)

                guard isTransientNetworkError, attempt < maximumAttempts else {
                    throw error
                }

                debugLog("[RemoteAnisetteDataProvider] \(endpoint) network error (\(nsError.code)); retrying (\(attempt + 1)/\(maximumAttempts)).")
                try await Task.sleep(nanoseconds: UInt64(attempt) * 400_000_000)
            }
        }

        throw lastError ?? AnisetteError.badServerResponse(
            statusCode: -1,
            payload: "\(endpoint) failed without an HTTP response."
        )
    }

    private func decodeAnisetteJSON(
        _ data: Data,
        response: HTTPURLResponse,
        endpoint: String
    ) throws -> [String: String] {
        do {
            return try JSONDecoder().decode([String: String].self, from: data)
        } catch {
            let details = responseDetails(data: data, response: response)
            throw AnisetteError.badServerResponse(
                statusCode: response.statusCode,
                payload: "\(endpoint) did not return a valid JSON object of string values. \(details) Parser: \(error.localizedDescription)"
            )
        }
    }

    private func responseDetails(data: Data, response: HTTPURLResponse) -> String {
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? "unknown"
        let body = String(
            decoding: data.prefix(512),
            as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return "Content-Type: \(contentType); response: \(body.isEmpty ? "<empty>" : body)"
    }

    private func sendWebSocketJSON(_ dict: [String: String], to webSocketTask: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: dict)
        guard let str = String(data: data, encoding: .utf8) else {
            throw AnisetteError.invalidAnisetteData
        }
        try await webSocketTask.send(.string(str))
    }

    private func receiveWebSocketJSON(from webSocketTask: URLSessionWebSocketTask) async throws -> [String: Any] {
        let msg = try await webSocketTask.receive()
        let str: String
        switch msg {
        case .string(let s):
            str = s
        case .data(let d):
            str = String(data: d, encoding: .utf8) ?? ""
        @unknown default:
            str = ""
        }
        guard let jsonData = str.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw AnisetteError.invalidAnisetteData
        }
        return json
    }
}
