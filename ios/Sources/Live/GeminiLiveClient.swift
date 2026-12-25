// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Combine
import Foundation

public enum GeminiLiveState: Equatable, Sendable {
    case idle
    case connecting
    case streaming
    case error(String)

    public var label: String {
        switch self {
        case .idle: "就緒"
        case .connecting: "連線中"
        case .streaming: "聆聽中"
        case .error(let code): "錯誤: \(code)"
        }
    }
}

@MainActor
public final class GeminiLiveClient: ObservableObject {
    @Published public private(set) var state: GeminiLiveState = .idle
    @Published public private(set) var lastCloseCode: Int?
    @Published public private(set) var lastSetupLatencyMs: Int?
    @Published public private(set) var lastProbeResult: String?

    public var onInterim: ((String) -> Void)?
    public var onFinal: ((String) -> Void)?
    public var onTurnComplete: (() -> Void)?
    public var onError: ((GeminiLiveError) -> Void)?

    private let diagnostics: DiagnosticsStore
    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveLoopTask: Task<Void, Never>?
    private var idleTimerTask: Task<Void, Never>?

    private var activeApiKey: String?
    private var activeModelId: String?
    private var activeLanguages: [String] = []
    private var activeMode: TranscriptionMode = .smart

    private var setupContinuation: CheckedContinuation<Bool, Never>?
    private var finalizeContinuation: CheckedContinuation<Void, Never>?
    private var finalizeDebounceTask: Task<Void, Never>?
    private var sessionGeneration: Int = 0
    private var isSetupComplete = false
    private var isFinalizing = false
    private var receivedFinalInCurrentUtterance = false
    private static let finalizeDebounceMs = 250

    public init(diagnostics: DiagnosticsStore) {
        self.diagnostics = diagnostics
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        self.session = URLSession(configuration: config)
    }

    public func warmUp(
        apiKey: String,
        modelId: String,
        languageCodes: [String],
        mode: TranscriptionMode
    ) async {
        guard state != .connecting && state != .streaming else { return }
        let canReuse = (webSocketTask != nil)
            && isSetupComplete
            && activeApiKey == apiKey
            && activeModelId == modelId
            && activeLanguages == languageCodes
            && activeMode == mode
        if canReuse {
            scheduleIdleTTL()
            return
        }
        disconnect()
        let ok = await connectAndSetup(
            apiKey: apiKey,
            modelId: modelId,
            languageCodes: languageCodes,
            mode: mode
        )
        if ok {
            state = .idle
            scheduleIdleTTL()
            diagnostics.log(.live, "pre-warm ready")
        }
    }

    public func startUtterance(
        apiKey: String,
        modelId: String,
        languageCodes: [String],
        mode: TranscriptionMode
    ) async -> Bool {
        idleTimerTask?.cancel()
        idleTimerTask = nil

        let canReuse = (webSocketTask != nil)
            && isSetupComplete
            && activeApiKey == apiKey
            && activeModelId == modelId
            && activeLanguages == languageCodes
            && activeMode == mode

        if !canReuse {
            disconnect()
            let connected = await connectAndSetup(
                apiKey: apiKey,
                modelId: modelId,
                languageCodes: languageCodes,
                mode: mode
            )
            if !connected {
                return false
            }
        }

        guard let ws = webSocketTask else { return false }
        receivedFinalInCurrentUtterance = false
        isFinalizing = false
        finalizeDebounceTask?.cancel()
        finalizeDebounceTask = nil
        state = .streaming
        sendTextFrame(GeminiLiveProtocol.activityStartJSON, on: ws)
        diagnostics.log(.live, "activityStart sent")
        return true
    }

    public nonisolated func sendAudioChunk(_ pcmData: Data, ws: URLSessionWebSocketTask?) {
        guard let ws else { return }
        let json = GeminiLiveProtocol.encodeAudioFrame(pcmData: pcmData)
        ws.send(.string(json)) { _ in }
    }

    public var currentWebSocketTask: URLSessionWebSocketTask? {
        guard state == .streaming else { return nil }
        return webSocketTask
    }

    public func finishUtterance() async {
        // Never send activityEnd on an unready socket; cancel cleanly instead.
        guard let ws = webSocketTask, isSetupComplete, state != .connecting else {
            disconnect()
            return
        }
        let gen = sessionGeneration
        isFinalizing = true
        sendTextFrame(GeminiLiveProtocol.activityEndJSON, on: ws)
        diagnostics.log(.live, "activityEnd sent (debounce \(Self.finalizeDebounceMs)ms, max \(Int(GeminiLiveProtocol.finalizeWaitSeconds))s)")

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            finalizeContinuation = cont
            if receivedFinalInCurrentUtterance {
                scheduleFinalizeDebounce()
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(GeminiLiveProtocol.finalizeWaitSeconds))
                guard let self, self.sessionGeneration == gen else { return }
                self.resolveFinalizeIfPending()
            }
        }

        guard sessionGeneration == gen else { return }
        if case .error = state {
            return
        }
        state = .idle
        scheduleIdleTTL()
    }

    public func disconnect() {
        sessionGeneration += 1
        idleTimerTask?.cancel()
        idleTimerTask = nil
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        resolveSetupIfPending(success: false)
        resolveFinalizeIfPending()
        if let ws = webSocketTask {
            ws.cancel(with: .normalClosure, reason: nil)
            webSocketTask = nil
        }
        isSetupComplete = false
        if state != .idle {
            state = .idle
        }
    }

    public func validateApiKey(_ apiKey: String) async -> Result<Int, GeminiLiveError> {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: GeminiLiveProtocol.modelsListURL) else {
            return .failure(.invalidKey)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(trimmed, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 10

        do {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 200 {
                let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let models = obj?["models"] as? [[String: Any]]
                let count = models?.count ?? 0
                diagnostics.log(.live, "models.list HTTP 200 count=\(count)")
                return .success(count)
            }
            let body = String(data: data, encoding: .utf8) ?? ""
            let mapped = GeminiLiveProtocol.classifyError(httpStatus: status, message: body)
            diagnostics.log(.err, "models.list HTTP \(status) -> \(mapped.code)", secret: trimmed)
            return .failure(mapped)
        } catch {
            let mapped = GeminiLiveProtocol.classifyError(message: error.localizedDescription)
            diagnostics.log(.err, "models.list failed: \(error.localizedDescription)", secret: trimmed)
            return .failure(mapped)
        }
    }

    public func runHandshakeProbe(
        apiKey: String,
        modelId: String,
        languageCodes: [String],
        mode: TranscriptionMode
    ) async -> String {
        let start = Date()
        diagnostics.log(.live, "probe start model=\(modelId)")
        var report: [String] = []

        switch await validateApiKey(apiKey) {
        case .success(let count):
            report.append("API Key: 正常（\(count) 個模型）")
        case .failure(let err):
            let msg = "API Key 驗證失敗：\(err.code) - \(err.userMessage)"
            lastProbeResult = msg
            return msg
        }

        disconnect()
        let ok = await connectAndSetup(
            apiKey: apiKey,
            modelId: modelId,
            languageCodes: languageCodes,
            mode: mode
        )
        let elapsed = Int(Date().timeIntervalSince(start) * 1000)
        if ok {
            report.append("Google 語音握手: 正常（\(lastSetupLatencyMs ?? elapsed) ms）")
            disconnect()
            let summary = report.joined(separator: "\n")
            lastProbeResult = summary
            diagnostics.log(.live, "probe ok: \(summary.replacingOccurrences(of: "\n", with: " | "))")
            return summary
        } else {
            report.append("Google 語音握手失敗（close=\(lastCloseCode.map(String.init) ?? "N/A"), state=\(state.label)）")
            disconnect()
            let summary = report.joined(separator: "\n")
            lastProbeResult = summary
            diagnostics.log(.err, "probe failed: \(summary.replacingOccurrences(of: "\n", with: " | "))")
            return summary
        }
    }

    private func connectAndSetup(
        apiKey: String,
        modelId: String,
        languageCodes: [String],
        mode: TranscriptionMode
    ) async -> Bool {
        sessionGeneration += 1
        let gen = sessionGeneration
        state = .connecting
        isSetupComplete = false
        lastCloseCode = nil
        activeApiKey = apiKey
        activeModelId = modelId
        activeLanguages = languageCodes
        activeMode = mode

        let request: URLRequest
        let setupJSON: String
        do {
            request = try GeminiLiveProtocol.makeWebSocketRequest(apiKey: apiKey)
            setupJSON = try GeminiLiveProtocol.makeSetupJSON(
                modelId: modelId,
                languageCodes: languageCodes,
                mode: mode
            )
        } catch let err as GeminiLiveError {
            fail(err)
            return false
        } catch {
            fail(.network(error.localizedDescription))
            return false
        }

        let start = Date()
        let ws = session.webSocketTask(with: request)
        webSocketTask = ws
        ws.resume()
        diagnostics.log(.live, "ws connecting model=\(GeminiLiveProtocol.cleanModelId(modelId))")

        startReceiveLoop(on: ws, apiKey: apiKey)
        sendTextFrame(setupJSON, on: ws)

        let succeeded = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            setupContinuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(GeminiLiveProtocol.setupTimeoutSeconds))
                guard let self, self.sessionGeneration == gen, self.setupContinuation != nil else { return }
                self.diagnostics.log(.err, "setup timeout (\(Int(GeminiLiveProtocol.setupTimeoutSeconds))s)")
                self.resolveSetupIfPending(success: false)
                self.fail(.network("setup 逾時（10 秒）"))
            }
        }

        guard sessionGeneration == gen else { return false }
        if succeeded {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            lastSetupLatencyMs = ms
            diagnostics.log(.live, "setupComplete in \(ms)ms")
        }
        return succeeded
    }

    private func startReceiveLoop(on ws: URLSessionWebSocketTask, apiKey: String) {
        receiveLoopTask?.cancel()
        receiveLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    guard let self, self.webSocketTask === ws else { return }
                    let text: String?
                    switch message {
                    case .string(let s): text = s
                    case .data(let d): text = String(data: d, encoding: .utf8)
                    @unknown default: text = nil
                    }
                    if let text {
                        self.handleServerText(text, apiKey: apiKey)
                    }
                } catch {
                    guard let self, self.webSocketTask === ws else { return }
                    let closeCode = ws.closeCode.rawValue
                    if closeCode != 0 {
                        self.lastCloseCode = closeCode
                    }
                    let detail = DiagnosticsStore.redact(error.localizedDescription, secret: apiKey)
                    self.diagnostics.log(.err, "ws receive ended close=\(closeCode) err=\(detail)", secret: apiKey)
                    let mapped = GeminiLiveProtocol.classifyError(
                        closeCode: (closeCode != 0) ? closeCode : nil,
                        message: detail
                    )
                    self.resolveSetupIfPending(success: false)
                    self.resolveFinalizeIfPending()
                    self.webSocketTask = nil
                    self.isSetupComplete = false
                    self.fail(mapped)
                    return
                }
            }
        }
    }

    private func handleServerText(_ text: String, apiKey: String) {
        switch GeminiLiveProtocol.parseServerMessage(text) {
        case .setupComplete:
            isSetupComplete = true
            resolveSetupIfPending(success: true)
        case .interim(let value):
            onInterim?(value)
        case .finalText(let value):
            receivedFinalInCurrentUtterance = true
            onFinal?(value)
            if isFinalizing {
                scheduleFinalizeDebounce()
            }
        case .turnComplete:
            onTurnComplete?()
            resolveFinalizeIfPending()
        case .serverError(let code, let status, let message):
            let clean = DiagnosticsStore.redact(message, secret: apiKey)
            diagnostics.log(.err, "server error code=\(code.map(String.init) ?? "nil") status=\(status ?? "") msg=\(clean)", secret: apiKey)
            let mapped = GeminiLiveProtocol.classifyError(
                httpStatus: code,
                message: clean,
                status: status ?? ""
            )
            resolveSetupIfPending(success: false)
            resolveFinalizeIfPending()
            fail(mapped)
        case .ignored:
            break
        }
    }

    private func sendTextFrame(_ text: String, on ws: URLSessionWebSocketTask) {
        Self.sendTextFrame(text, on: ws) { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.diagnostics.log(.err, "ws send error: \(msg)")
            }
        }
    }

    // Create the URLSessionWebSocketTask completion closure outside @MainActor so Swift 6
    // does not trap when URLSession invokes it on a background queue.
    nonisolated private static func sendTextFrame(
        _ text: String,
        on ws: URLSessionWebSocketTask,
        onError: @escaping @Sendable (String) -> Void
    ) {
        ws.send(.string(text)) { error in
            guard let error else { return }
            onError(error.localizedDescription)
        }
    }

    private func scheduleIdleTTL() {
        idleTimerTask?.cancel()
        idleTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(GeminiLiveProtocol.idleTTLSeconds))
            guard let self, !Task.isCancelled, self.state == .idle else { return }
            self.diagnostics.log(.live, "idle TTL (45s) reached, closing WS")
            self.disconnect()
        }
    }

    private func scheduleFinalizeDebounce() {
        finalizeDebounceTask?.cancel()
        finalizeDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.finalizeDebounceMs))
            guard let self, !Task.isCancelled else { return }
            self.resolveFinalizeIfPending()
        }
    }

    private func resolveSetupIfPending(success: Bool) {
        if let cont = setupContinuation {
            setupContinuation = nil
            cont.resume(returning: success)
        }
    }

    private func resolveFinalizeIfPending() {
        finalizeDebounceTask?.cancel()
        finalizeDebounceTask = nil
        isFinalizing = false
        if let cont = finalizeContinuation {
            finalizeContinuation = nil
            cont.resume()
        }
    }

    private func fail(_ error: GeminiLiveError) {
        state = .error(error.code)
        onError?(error)
    }
}
