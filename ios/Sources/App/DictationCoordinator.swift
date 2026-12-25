// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Combine
import Foundation

@MainActor
final class DictationCoordinator: ObservableObject {
    @Published private(set) var isHoldingMic: Bool = false
    @Published private(set) var interimText: String = ""
    @Published private(set) var finalText: String = ""
    @Published private(set) var statusBanner: String?

    let settings: AppSettings
    let ble: BLEPeripheralService
    let audio: AudioCaptureManager
    let live: GeminiLiveClient
    let diagnostics: DiagnosticsStore

    private var utteranceFinalBuffer: String = ""
    private var sentCurrentUtterance: Bool = false
    private var activeHoldTask: Task<Void, Never>?

    var shouldKeepScreenAwake: Bool {
        ble.shouldKeepScreenAwake || isHoldingMic || live.state == .streaming
    }

    init(
        settings: AppSettings,
        ble: BLEPeripheralService,
        audio: AudioCaptureManager,
        live: GeminiLiveClient,
        diagnostics: DiagnosticsStore
    ) {
        self.settings = settings
        self.ble = ble
        self.audio = audio
        self.live = live
        self.diagnostics = diagnostics

        bindCallbacks()
    }

    func beginHoldToSpeak() {
        guard !isHoldingMic else { return }
        statusBanner = nil
        interimText = ""
        utteranceFinalBuffer = ""
        sentCurrentUtterance = false

        guard let apiKey = settings.currentApiKey() else {
            statusBanner = "尚未設定 Gemini API Key，請先點右上角設定。"
            return
        }

        isHoldingMic = true
        activeHoldTask?.cancel()
        activeHoldTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let granted = await self.audio.requestPermissionIfNeeded()
            guard granted else {
                self.isHoldingMic = false
                self.statusBanner = "尚未開啟麥克風權限，請前往系統設定允許。"
                return
            }
            guard self.isHoldingMic else { return }

            let ready = await self.live.startUtterance(
                apiKey: apiKey,
                modelId: self.settings.modelId,
                languageCodes: self.settings.languagePreset.codes,
                mode: self.settings.transcriptionMode,
                authMode: self.settings.authMode
            )
            guard ready, self.isHoldingMic else {
                if self.isHoldingMic {
                    self.isHoldingMic = false
                }
                return
            }

            let ws = self.live.currentWebSocketTask
            let liveClient = self.live
            do {
                try self.audio.start { chunk, _ in
                    liveClient.sendAudioChunk(chunk, ws: ws)
                }
            } catch {
                self.isHoldingMic = false
                self.statusBanner = "麥克風啟動失敗：\(error.localizedDescription)"
                await self.live.finishUtterance()
            }
        }
    }

    func endHoldToSpeak() {
        guard isHoldingMic else { return }
        isHoldingMic = false
        audio.stop()

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.live.finishUtterance()
            self.flushFinalToBLEIfNeeded()
        }
    }

    func abortActiveDictation(reason: String) {
        guard isHoldingMic || audio.isCapturing || live.state == .streaming else { return }
        isHoldingMic = false
        activeHoldTask?.cancel()
        activeHoldTask = nil
        audio.stop()
        statusBanner = reason
        diagnostics.log(.audio, "aborted: \(reason)")
        Task { @MainActor [weak self] in
            await self?.live.finishUtterance()
        }
    }

    private func bindCallbacks() {
        audio.onInterrupted = { [weak self] reason in
            self?.abortActiveDictation(reason: reason)
        }

        live.onInterim = { [weak self] text in
            // Interim is strictly preview-only; never send to Windows PC.
            self?.interimText = text
        }

        live.onFinal = { [weak self] text in
            guard let self else { return }
            self.interimText = ""
            self.utteranceFinalBuffer += text
            self.finalText = self.utteranceFinalBuffer
        }

        live.onTurnComplete = { [weak self] in
            self?.flushFinalToBLEIfNeeded()
        }

        live.onError = { [weak self] error in
            guard let self else { return }
            self.statusBanner = error.userMessage
            if self.isHoldingMic {
                self.isHoldingMic = false
                self.audio.stop()
            }
        }
    }

    private func flushFinalToBLEIfNeeded() {
        guard !sentCurrentUtterance else { return }
        let trimmed = utteranceFinalBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sentCurrentUtterance = true
        finalText = trimmed
        ble.send(.text(trimmed))
    }
}
