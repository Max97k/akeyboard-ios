// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Combine
import Foundation
import UIKit

struct RecentTranscriptItem: Identifiable, Equatable, Sendable {
    let id = UUID()
    let text: String
    let timestamp: Date
}

@MainActor
final class DictationCoordinator: ObservableObject {
    static let maxManualRecordingSeconds = 90
    private static let maxRecentItems = 3

    @Published private(set) var isManualListening: Bool = false
    @Published private(set) var isHandsFreeActive: Bool = false
    @Published private(set) var elapsedSeconds: Int = 0
    @Published private(set) var interimText: String = ""
    @Published private(set) var finalText: String = ""
    @Published private(set) var statusBanner: String?
    @Published private(set) var infoBanner: String?
    @Published private(set) var recentHistory: [RecentTranscriptItem] = []
    @Published private(set) var completionHapticCount: Int = 0

    let settings: AppSettings
    let ble: BLEPeripheralService
    let audio: AudioCaptureManager
    let live: GeminiLiveClient
    let diagnostics: DiagnosticsStore

    private var utteranceFinalBuffer: String = ""
    private var sentCurrentUtterance: Bool = false
    private var utteranceSeq: Int = 0
    private var activeStartTask: Task<Void, Never>?
    private var manualTimerTask: Task<Void, Never>?
    private var silenceDetector = SilenceDetector()

    var isListeningActive: Bool {
        isManualListening || isHandsFreeActive
    }

    var shouldKeepScreenAwake: Bool {
        ble.shouldKeepScreenAwake || isListeningActive || live.state == .streaming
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

    func warmUpIfReady() {
        guard !isListeningActive, let apiKey = settings.currentApiKey() else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.isListeningActive else { return }
            await self.live.warmUp(
                apiKey: apiKey,
                modelId: self.settings.modelId,
                languageCodes: self.settings.languagePreset.codes,
                mode: self.settings.transcriptionMode
            )
        }
    }

    func consumePendingHandsFreeTrigger() {
        if HandsFreeTriggerBridge.consumePending() {
            triggerHandsFreeToggle()
        }
    }

    func triggerHandsFreeToggle() {
        if isListeningActive {
            endActiveDictation()
            return
        }
        startDictation(handsFree: true)
    }

    func toggleManualDictation() {
        if isListeningActive {
            endActiveDictation()
            return
        }
        startDictation(handsFree: false)
    }

    func endActiveDictation() {
        guard isListeningActive else { return }
        let seq = utteranceSeq
        let wasConnecting = (live.state == .connecting) || !audio.isCapturing

        activeStartTask?.cancel()
        activeStartTask = nil
        stopManualTimer()
        isManualListening = false
        isHandsFreeActive = false
        audio.stop()

        if wasConnecting {
            live.disconnect()
            diagnostics.log(.live, "cancelled while connecting")
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.live.finishUtterance()
            guard self.utteranceSeq == seq else { return }
            self.flushFinalToBLEIfNeeded()
        }
    }

    func abortActiveDictation(reason: String) {
        guard isListeningActive || audio.isCapturing || live.state == .streaming || live.state == .connecting else { return }
        let wasConnecting = (live.state == .connecting) && !audio.isCapturing

        activeStartTask?.cancel()
        activeStartTask = nil
        stopManualTimer()
        isManualListening = false
        isHandsFreeActive = false
        audio.stop()
        statusBanner = reason
        diagnostics.log(.audio, "aborted: \(reason)")

        if wasConnecting {
            live.disconnect()
            return
        }

        let seq = utteranceSeq
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.live.finishUtterance()
            guard self.utteranceSeq == seq else { return }
            self.flushFinalToBLEIfNeeded()
        }
    }

    func resendHistoryItem(_ item: RecentTranscriptItem) {
        ble.send(.text(item.text))
    }

    private func startDictation(handsFree: Bool) {
        // Flush any un-sent final text from a rapid previous utterance before resetting.
        flushFinalToBLEIfNeeded()

        utteranceSeq += 1
        let seq = utteranceSeq
        statusBanner = nil
        infoBanner = nil
        interimText = ""
        utteranceFinalBuffer = ""
        sentCurrentUtterance = false
        elapsedSeconds = 0

        guard let apiKey = settings.currentApiKey() else {
            statusBanner = "尚未設定 Gemini API Key，請先點左上角設定。"
            return
        }

        if handsFree {
            isHandsFreeActive = true
            silenceDetector.start(at: ProcessInfo.processInfo.systemUptime)
            diagnostics.log(.audio, "hands-free started (silence=\(silenceDetector.silenceDuration)s)")
        } else {
            isManualListening = true
            startManualTimer(seq: seq)
        }

        activeStartTask?.cancel()
        activeStartTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let granted = await self.audio.requestPermissionIfNeeded()
            guard granted else {
                self.stopManualTimer()
                self.isManualListening = false
                self.isHandsFreeActive = false
                self.statusBanner = "尚未開啟麥克風權限，請前往系統設定允許。"
                return
            }
            guard !Task.isCancelled, self.isListeningActive, self.utteranceSeq == seq else { return }

            let ready = await self.live.startUtterance(
                apiKey: apiKey,
                modelId: self.settings.modelId,
                languageCodes: self.settings.languagePreset.codes,
                mode: self.settings.transcriptionMode
            )
            guard ready, !Task.isCancelled, self.isListeningActive, self.utteranceSeq == seq else {
                if self.utteranceSeq == seq {
                    self.stopManualTimer()
                    self.isManualListening = false
                    self.isHandsFreeActive = false
                }
                return
            }

            let ws = self.live.currentWebSocketTask
            let liveClient = self.live
            do {
                try self.audio.start { [weak self] chunk, level in
                    liveClient.sendAudioChunk(chunk, ws: ws)
                    if handsFree {
                        let now = ProcessInfo.processInfo.systemUptime
                        Task { @MainActor [weak self] in
                            self?.handleHandsFreeLevel(level, at: now, seq: seq)
                        }
                    }
                }
            } catch {
                self.stopManualTimer()
                self.isManualListening = false
                self.isHandsFreeActive = false
                self.statusBanner = "麥克風啟動失敗：\(error.localizedDescription)"
                await self.live.finishUtterance()
            }
        }
    }

    private func startManualTimer(seq: Int) {
        manualTimerTask?.cancel()
        manualTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.isManualListening, self.utteranceSeq == seq else { return }
                self.elapsedSeconds += 1
                if self.elapsedSeconds >= Self.maxManualRecordingSeconds {
                    self.statusBanner = "已達 \(Self.maxManualRecordingSeconds) 秒上限，自動停止並送出"
                    self.diagnostics.log(.audio, "manual recording hit \(Self.maxManualRecordingSeconds)s cap")
                    self.endActiveDictation()
                    return
                }
            }
        }
    }

    private func stopManualTimer() {
        manualTimerTask?.cancel()
        manualTimerTask = nil
    }

    private func handleHandsFreeLevel(_ level: Float, at now: TimeInterval, seq: Int) {
        guard isHandsFreeActive, utteranceSeq == seq else { return }
        switch silenceDetector.feed(level: level, at: now) {
        case .continueListening:
            break
        case .finishSpeech:
            diagnostics.log(.audio, "hands-free silence detected, finishing utterance")
            endActiveDictation()
        case .timeoutNoSpeech:
            diagnostics.log(.audio, "hands-free no speech timeout")
            abortActiveDictation(reason: "未偵測到說話，已自動停止")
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
            if self.isListeningActive {
                self.stopManualTimer()
                self.isManualListening = false
                self.isHandsFreeActive = false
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
        recordHistory(trimmed)
        completionHapticCount += 1
        if !ble.isSubscribed && settings.autoCopyWhenPCDisconnected {
            UIPasteboard.general.string = trimmed
            infoBanner = "已複製到剪貼簿（未連接電腦）"
            diagnostics.log(.ble, "auto-copied final to clipboard (pc disconnected)")
            return
        }
        ble.send(.text(trimmed))
    }

    private func recordHistory(_ text: String) {
        if recentHistory.first?.text == text {
            return
        }
        recentHistory.insert(RecentTranscriptItem(text: text, timestamp: Date()), at: 0)
        if recentHistory.count > Self.maxRecentItems {
            recentHistory.removeLast(recentHistory.count - Self.maxRecentItems)
        }
    }
}
