// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

@preconcurrency import AVFoundation
import Combine
import Foundation

/// Converts arbitrary hardware audio buffers into 16 kHz, 16-bit signed LE, mono PCM
/// chunks of exactly 3,200 bytes (100 ms) on the audio tap thread.
private final class AudioTapProcessor: @unchecked Sendable {
    static let targetSampleRate: Double = 16_000
    static let chunkBytes = 3_200 // 16,000 samples/s * 2 bytes * 0.1 s

    private let converter: AVAudioConverter
    private let targetFormat: AVAudioFormat
    private let onChunk: @Sendable (Data, Float) -> Void
    private var accumulator = Data()

    init?(inputFormat: AVAudioFormat, onChunk: @escaping @Sendable (Data, Float) -> Void) {
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            return nil
        }
        self.converter = converter
        self.targetFormat = outputFormat
        self.onChunk = onChunk
    }

    func process(buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let ratio = Self.targetSampleRate / max(1, buffer.format.sampleRate)
        let capacity = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 64))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return
        }

        var error: NSError?
        nonisolated(unsafe) var consumed = false
        nonisolated(unsafe) let inputRef = buffer
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return inputRef
        }

        guard status != .error, error == nil, outBuffer.frameLength > 0,
              let int16Ptr = outBuffer.int16ChannelData?[0] else {
            return
        }

        let frameCount = Int(outBuffer.frameLength)
        let byteCount = frameCount * MemoryLayout<Int16>.size
        accumulator.append(Data(bytes: int16Ptr, count: byteCount))

        while accumulator.count >= Self.chunkBytes {
            let chunk = Data(accumulator.prefix(Self.chunkBytes))
            accumulator.removeFirst(Self.chunkBytes)
            let rms = Self.computeNormalizedRMS(chunk)
            onChunk(chunk, rms)
        }
    }

    func flushRemaining() {
        guard !accumulator.isEmpty else { return }
        let chunk = accumulator
        accumulator.removeAll(keepingCapacity: false)
        let rms = Self.computeNormalizedRMS(chunk)
        onChunk(chunk, rms)
    }

    private static func computeNormalizedRMS(_ pcm: Data) -> Float {
        let sampleCount = pcm.count / 2
        guard sampleCount > 0 else { return 0 }
        var sumSquares: Double = 0
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for s in samples {
                let normalized = Double(s) / 32768.0
                sumSquares += normalized * normalized
            }
        }
        let rms = sqrt(sumSquares / Double(sampleCount))
        return Float(min(1.0, rms * 4.0))
    }
}

@MainActor
public final class AudioCaptureManager: ObservableObject {
    @Published public private(set) var isCapturing: Bool = false
    @Published public private(set) var micLevel: Float = 0
    @Published public private(set) var hardwareSampleRate: Double = 0
    @Published public private(set) var chunksEmitted: Int = 0
    @Published public private(set) var permissionDenied: Bool = false
    @Published public private(set) var lastError: String?

    public var onInterrupted: ((String) -> Void)?

    private let diagnostics: DiagnosticsStore
    private let engine = AVAudioEngine()
    private var activeProcessor: AudioTapProcessor?
    private var observers: [NSObjectProtocol] = []

    public init(diagnostics: DiagnosticsStore) {
        self.diagnostics = diagnostics
        installNotifications()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func refreshPermissionStatus() {
        permissionDenied = (AVAudioApplication.shared.recordPermission == .denied)
    }

    public func requestPermissionIfNeeded() async -> Bool {
        let status = AVAudioApplication.shared.recordPermission
        switch status {
        case .granted:
            permissionDenied = false
            return true
        case .denied:
            permissionDenied = true
            return false
        case .undetermined:
            let granted = await AVAudioApplication.requestRecordPermission()
            permissionDenied = !granted
            diagnostics.log(.audio, "mic permission granted=\(granted)")
            return granted
        @unknown default:
            permissionDenied = true
            return false
        }
    }

    public func start(onChunk: @escaping @Sendable (Data, Float) -> Void) throws {
        stop()
        lastError = nil
        chunksEmitted = 0

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [])
        try session.setPreferredSampleRate(AudioTapProcessor.targetSampleRate)
        try session.setActive(true)

        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        hardwareSampleRate = hwFormat.sampleRate
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            let msg = "無效麥克風格式 (rate=\(hwFormat.sampleRate), ch=\(hwFormat.channelCount))"
            lastError = msg
            diagnostics.log(.err, msg)
            throw NSError(domain: "AKeyboard.Audio", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        guard let processor = Self.makeProcessor(
            inputFormat: hwFormat,
            onChunk: onChunk,
            onTelemetry: { [weak self] level in
                Task { @MainActor [weak self] in
                    guard let self, self.isCapturing else { return }
                    self.chunksEmitted += 1
                    self.micLevel = level
                }
            }
        ) else {
            let msg = "無法建立 AVAudioConverter"
            lastError = msg
            diagnostics.log(.err, msg)
            throw NSError(domain: "AKeyboard.Audio", code: -2, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        activeProcessor = processor
        inputNode.removeTap(onBus: 0)
        Self.installAudioTap(on: inputNode, format: hwFormat, processor: processor)

        engine.prepare()
        try engine.start()
        isCapturing = true
        diagnostics.log(.audio, "capture started hwRate=\(Int(hwFormat.sampleRate))Hz ch=\(hwFormat.channelCount)")
    }

    // Create tap and processor closures outside @MainActor so Swift 6 does not insert
    // main-queue assertions that SIGTRAP on CoreAudio's real-time audio thread.
    nonisolated private static func makeProcessor(
        inputFormat: AVAudioFormat,
        onChunk: @escaping @Sendable (Data, Float) -> Void,
        onTelemetry: @escaping @Sendable (Float) -> Void
    ) -> AudioTapProcessor? {
        AudioTapProcessor(inputFormat: inputFormat) { chunk, level in
            onChunk(chunk, level)
            onTelemetry(level)
        }
    }

    nonisolated private static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        processor: AudioTapProcessor
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            processor.process(buffer: buffer)
        }
    }

    public func stop() {
        guard isCapturing || engine.isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        activeProcessor?.flushRemaining()
        activeProcessor = nil
        isCapturing = false
        micLevel = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        diagnostics.log(.audio, "capture stopped chunks=\(chunksEmitted)")
    }

    private func installNotifications() {
        let interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard typeRaw == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isCapturing else { return }
                self.diagnostics.log(.audio, "audio interrupted (call/Siri)")
                self.stop()
                self.onInterrupted?("音訊被系統中斷（來電或 Siri）")
            }
        }

        let configChange = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isCapturing else { return }
                self.diagnostics.log(.audio, "audio route/configuration changed; stopping cleanly")
                self.stop()
                self.onInterrupted?("音訊裝置已變更，請重新按住說話")
            }
        }

        observers = [interruption, configChange]
    }
}
