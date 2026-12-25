// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import AppIntents
import Foundation

extension Notification.Name {
    static let akeyboardStartHandsFree = Notification.Name("com.max97k.akeyboard.startHandsFree")
}

@MainActor
enum HandsFreeTriggerBridge {
    private static var pending = false

    static func requestStart() {
        pending = true
        NotificationCenter.default.post(name: .akeyboardStartHandsFree, object: nil)
    }

    static func consumePending() -> Bool {
        guard pending else { return false }
        pending = false
        return true
    }
}

struct StartVoiceDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "開始語音輸入"
    static let description = IntentDescription("開啟 AKeyboard 並立即開始免觸碰語音轉寫，講完停頓自動輸入至 Windows PC。")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        HandsFreeTriggerBridge.requestStart()
        return .result()
    }
}

struct AKeyboardShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartVoiceDictationIntent(),
            phrases: [
                "用 \(.applicationName) 語音輸入",
                "Start \(.applicationName) dictation",
            ],
            shortTitle: "語音輸入",
            systemImageName: "mic.fill"
        )
    }
}
