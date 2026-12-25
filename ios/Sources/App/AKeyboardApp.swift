// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@main
struct AKeyboardApp: App {
    @StateObject private var diagnostics: DiagnosticsStore
    @StateObject private var settings: AppSettings
    @StateObject private var ble: BLEPeripheralService
    @StateObject private var audio: AudioCaptureManager
    @StateObject private var live: GeminiLiveClient
    @StateObject private var coordinator: DictationCoordinator

    init() {
        let store = DiagnosticsStore()
        let settings = AppSettings()
        let ble = BLEPeripheralService(diagnostics: store)
        let audio = AudioCaptureManager(diagnostics: store)
        let live = GeminiLiveClient(diagnostics: store)
        let coordinator = DictationCoordinator(
            settings: settings,
            ble: ble,
            audio: audio,
            live: live,
            diagnostics: store
        )

        _diagnostics = StateObject(wrappedValue: store)
        _settings = StateObject(wrappedValue: settings)
        _ble = StateObject(wrappedValue: ble)
        _audio = StateObject(wrappedValue: audio)
        _live = StateObject(wrappedValue: live)
        _coordinator = StateObject(wrappedValue: coordinator)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(
                coordinator: coordinator,
                settings: settings,
                ble: ble,
                audio: audio,
                live: live,
                diagnostics: diagnostics
            )
        }
    }
}
