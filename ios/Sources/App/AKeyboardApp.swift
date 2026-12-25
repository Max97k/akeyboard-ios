// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import SwiftUI

@main
struct AKeyboardApp: App {
    @StateObject private var diagnostics: DiagnosticsStore
    @StateObject private var ble: BLEPeripheralService

    init() {
        let store = DiagnosticsStore()
        _diagnostics = StateObject(wrappedValue: store)
        _ble = StateObject(wrappedValue: BLEPeripheralService(diagnostics: store))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(ble: ble, diagnostics: diagnostics)
        }
    }
}
