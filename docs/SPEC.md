# AKeyboard iOS 產品規格書（v0.1）

> **文件狀態**：Draft（開發前定案基準）
> **目標倉庫**：`Max97k/akeyboard-ios`（公開 Repo，與 Android 版 `voice-keyboard-pc-bridge` 獨立）
> **最後更新**：2026-12-25

---

## 1. 產品定位與範圍 (Product Overview & Scope)

### 1.1 目標與核心價值
* **使用對象**：個人自用，不上架 App Store。
* **目標裝置**：
  * **手機端**：iPhone 17（辦公室使用自有 **4G/5G** 行動網路）。
  * **電腦端**：公司 Dell Pro 14 Plus（**PB14250**，Intel Wi-Fi 7 BE201 / BT 5.4 或 AX211 / BT 5.3），Windows 10/11，Python 3.10+（允許 `pip install`）。
* **解決的痛點**：繞過公司 Wi-Fi 防火牆限制——iPhone 直接透過 4G/5G 連線 Google AI Studio（Gemini Live API）進行語音轉寫，再透過加密 **BLE 5.x** 將文字安全打進 Windows 游標所在視窗。

### 1.2 明確不做項目 (Non-Goals)
* ❌ 跨 App 懸浮泡泡視窗（iOS 系統不允許）
* ❌ iOS 自訂鍵盤延伸程式（Custom Keyboard Extension）
* ❌ App Store 上架流程、付費開發者帳號憑證託管
* ❌ 同時連接多台 Windows PC
* ❌ v0.1 不包含 Token 用量儀表板與 10 國語系翻譯（介面先固定繁體中文 / 英文技術標籤）

---

## 2. 系統架構與技術棧 (Architecture & Tech Stack)

```text
[iPhone 17 — Swift 6 + SwiftUI]
  ├── AVAudioEngine / AVAudioConverter  (16 kHz, 16-bit LE Mono PCM)
  ├── URLSessionWebSocketTask           (wss:// Gemini Live API, BYOK via 4G/5G)
  ├── Keychain Services                 (API Key, ThisDeviceOnly, 不同步 iCloud)
  ├── DiagnosticsStore                  (記憶體內 200 筆環形日誌 + 即時遙測)
  └── CBPeripheralManager               (BLE Peripheral, 加密配對 + MTU 分片 Notify)
             │
             ▼  Bluetooth 5.x LE (加密連線 + UTF-8 JSON Lines)
[Windows PC — Dell PB14250]
  └── bridge/akeyboard_ble_bridge.py
        ├── bleak (BleakScanner / BleakClient, BLE Central)
        ├── 行緩衝重組 (以 \n 結尾, 上限 64 KB)
        └── Win32 SendInput (ctypes, UTF-16 KEYEVENTF_UNICODE / Enter / Backspace)
             │
             ▼
[Windows 前景焦點視窗（Teams / Outlook / Word / 瀏覽器）]
```

### 開發與建置流程（無 Mac 方案）
* **專案生成**：使用 **XcodeGen**（`ios/project.yml`）動態產生 `.xcodeproj`，不在 Git 維護易衝突的 `.pbxproj`。
* **雲端編譯**：GitHub Actions（`macos-latest`，Apple Silicon）自動執行 `xcodegen generate`、Swift 單元測試，並輸出**未簽署 `.ipa`** Artifact（公開 repo 不存放任何 Apple ID、憑證或私鑰）。
* **側載安裝**：於 Windows 下載 `.ipa`，使用**備用 Apple ID** 搭配 **Sideloadly / AltStore** 側載至 iPhone 17（免費簽名每 7 天於家中 Wi-Fi 續簽）。

---

## 3. 核心功能規格 (MVP v0.1 Functional Specifications)

### 3.1 語音遙控主畫面 (Remote Dictation)
* **BLE 狀態列**：顯示目前狀態（`廣播中 / 等待連線`、`已連線 + 協商 MTU`、`藍牙未開啟`、`錯誤 + 代碼`）。
* **轉寫預覽區**：即時顯示 Gemini Live API 回傳的暫存字幕（Interim）與最終定稿（Final）。
* **按住說話按鈕 (Hold-to-Speak)**：按住開始錄音串流、放開結束語句（`activityEnd`），提供音量/狀態視覺回饋。
* **遠端快捷鍵**：`Backspace` 與 `Enter` 按鈕。
* **傳送失敗保護**：收到 PC 錯誤回應或斷線時保留待送內容，提供一鍵**重送（Resend）**。
* **最近 3 筆歷史**：僅存於記憶體（App 關閉即清除），支援一鍵重送 PC 或複製到剪貼簿。
* **螢幕防休眠**：停留在遙控畫面時啟用 `UIApplication.shared.isIdleTimerDisabled = true`，避免鎖屏導致 iOS 將自訂 BLE UUID 藏入 overflow area。

### 3.2 設定畫面 (Settings)
* **API Key**：使用 `SecureField` 輸入，支援貼上與連線驗證；儲存於 Keychain（`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`）。
* **模型選擇**：預設 `gemini-3.5-transcribe-live`，支援動態查詢 `models.list`（`bidiGenerateContent`）或手動輸入模型 ID。
* **語言設定**：預設 `zh-TW`；選項包含 `zh-TW`、`zh-TW + en-US`、自動偵測（留空）、`zh-CN`、`en-US`、`ja-JP`、`ko-KR`。
* **轉寫模式**：`SMART`（預設，去除口語贅字/重複）與 `VERBATIM`（逐字）。
* **Action Button 支援（M3）**：實作 `AppIntent` / 捷徑，供 iPhone 17 側邊動作按鈕一鍵開啟遙控器。

### 3.3 雙端詳盡除錯與錯誤介面 (First-Class Diagnostics — v0.1 優先)
由於開發環境無實體 Mac 可接 Xcode Console，雙端必須內建可直接排錯的診斷介面：

* **iOS 內建診斷頁 (In-App Diagnostics)**：
  * **即時遙測面板**：`CBManagerState`、廣播狀態、已訂閱 Central 與協商後的 `maximumUpdateValueLength`（MTU）、最近一次 TX→ACK 延遲（ms）、Gemini WebSocket 狀態與 close/HTTP code、音訊取樣格式與已送出影格數。
  * **環形日誌（記憶體內最新 200 筆）**：含時間戳記與分類標籤（`[BLE]` / `[LIVE]` / `[AUDIO]` / `[ERR]`），支援一鍵複製與清除。
  * **隱私遮罩原則**：**嚴禁**記錄 API Key（統一遮罩為 `key=REDACTED`）、原始音訊或轉寫明文。
* **Windows PC Bridge 終端機輸出**：
  * 結構化狀態標籤：`[START]`、`[SCAN]`、`[FOUND]`、`[CONN]`、`[RX]`、`[TYPE_OK]`、`[ACK]`、`[DISC]`、`[RETRY]`、`[ERR]`。
  * 每個錯誤均附上可執行的繁體中文排錯提示（例如 `no_focus`、`uipi`、藍牙關閉/權限遭拒、配對快取不一致等）。
  * 預設僅輸出字元數統計（不印出轉寫明文）；需顯式加上 `--verbose` 參數才輸出內容以利本地除錯。

---

## 4. 通訊協定規格 (Protocol Specifications)

### 4.1 Gemini Live API（對齊 Android 版）
* **WebSocket Endpoint**：
  `wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`
* **音訊格式**：`16 kHz`、16-bit signed little-endian、mono PCM，以 Base64 封裝於：
  ```json
  {"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":"<base64>"}}}
  ```
* **控制訊框**：
  * `setup`：`model`、`generationConfig.responseModalities`、`inputAudioTranscription`（`languageCodes` 與 `mode`）、`realtimeInputConfig.automaticActivityDetection.disabled = true`。
  * 語句邊界：`{"realtimeInput":{"activityStart":{}}}` 與 `{"realtimeInput":{"activityEnd":{}}}`。
* **逾時常數**：`setup` 逾時 **10 秒**、閒置保活 TTL **45 秒**、收尾等待 **2 秒**。
* **錯誤分類映射**：`InvalidKey`、`QuotaExceeded`、`RegionNotSupported`、`Network`。

### 4.2 BLE GATT 協定（iPhone Peripheral ↔ Windows Central）

#### 專屬 UUID（與 Android RFCOMM `8e7b3f20-...` 區隔）
| 項目 | UUID | 屬性 / 方向 |
| :--- | :--- | :--- |
| **Service UUID** | `8e7b3f21-4c6a-4d8e-9a1b-2c3d4e5f6a7b` | Primary Service（廣播用） |
| **TX Characteristic** | `8e7b3f22-4c6a-4d8e-9a1b-2c3d4e5f6a7b` | `notifyEncryptionRequired`（iPhone → PC） |
| **RX Characteristic** | `8e7b3f23-4c6a-4d8e-9a1b-2c3d4e5f6a7b` | `writeEncryptionRequired`（Write with Response，PC → iPhone） |

#### 分片與重組 (Framing)
* 採用 **UTF-8 JSON Lines**，每筆訊息以 `\n` 結尾，單行緩衝上限 **64 KB（65,536 bytes）**。
* **發送端（iPhone）**：依 `CBCentral.maximumUpdateValueLength` 切塊呼叫 `updateValue`；若回傳 `false`，則暫停並等待 `peripheralManagerIsReady(toUpdateSubscribers:)` 續傳，確保不掉包。
* **接收端（Windows）**：累積 `start_notify` 收到的位元組直到 `\n` 才解析；若超過 64 KB 仍無 `\n`，回傳 `line_too_long` 並清空緩衝/斷線保護。

#### 指令與回應格式（完全對齊 Android 版 `ERROR_CODES.md`）
* **手機 → 電腦指令**：
  * 輸入文字：`{"type":"text","value":"你好世界"}`
  * 按鍵：`{"type":"key","key":"ENTER"}` 或 `{"type":"key","key":"BACKSPACE"}`
* **電腦 → 手機回應**：
  * 成功：`{"ok":true}`
  * 失敗：`{"ok":false,"err":"<code>"}`
* **固定驗證順序與錯誤代碼**：
  `utf8` → `bad_json` → `bad_payload` → `unknown_type` → `bad_value` / `bad_key` → `no_focus` → `uipi` / `send_failed`（另有超長防護 `line_too_long`）。

> **Windows 輸入法注意事項**：語音打字時目標視窗須切換為**英文輸入法（ENG）**，避免注音/倉頡等 IME 攔截 Unicode 注入字元或把半形標點轉為全形。

---

## 5. 安全與隱私設計 (Security & Privacy)

* **零開發者後端**：音訊僅由 iPhone 經 TLS (`wss://`) 直連 Google AI Studio，不寫入磁碟。
* **金鑰防護**：API Key 儲存於 iOS Keychain `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`，排除 iCloud 備份與裝置移轉。
* **BLE 鏈路加密**：TX / RX 皆強制 `EncryptionRequired`，首次透過系統配對碼建立信任後自動加密重連。
* **公開 Repo Hygiene**：嚴禁提交 `.p12`、`.mobileprovision`、Apple ID、私鑰或 API Key 至倉庫。
* **記憶體暫存**：最近 3 筆歷史與 200 筆診斷日誌皆只存於 RAM，App 關閉即清空。

---

## 6. 專案目錄、CI 與側載流程 (Repo Layout, CI & Sideloading)

```text
akeyboard-ios/
├── .github/workflows/
│   └── ci.yml                    # macos-latest 產出未簽署 .ipa + Python 單元測試
├── docs/
│   └── SPEC.md                   # 本文件
├── ios/
│   ├── project.yml               # XcodeGen 定義檔
│   ├── Sources/                  # SwiftUI 介面、BLE、Gemini Live、Keychain、Diagnostics
│   └── Tests/                    # XCTest 單元測試（JSON 分片、Live 解析、錯誤映射）
├── bridge/
│   ├── akeyboard_ble_bridge.py   # Windows BLE Central (bleak + Win32 SendInput)
│   └── test_ble_bridge.py        # Python unittest（分片重組、驗證順序、錯誤碼）
├── .gitignore
├── LICENSE
└── README.md
```

* **CI 分流**：
  1. `ios` Job（`macos-latest`）：`xcodegen generate` → `xcodebuild test` → 編譯無簽名 `.app` 打包成未簽署 `.ipa` 上傳 Artifact。
  2. `bridge` Job（`ubuntu-latest` 或 `windows-latest`）：執行 `python -m unittest discover -s bridge -p "test_*.py"`。

---

## 7. 分階段開發里程碑 (Milestones & Acceptance Criteria)

| 里程碑 | 目標與驗收標準 |
| :--- | :--- |
| **M0 — 環境驗證** | 在公司 Dell PB14250 執行 `pip install bleak`，確認可成功掃描附近 BLE 裝置且未被 IT 群組原則阻擋。 |
| **M1 — BLE 端到端打通** | 完成最小 SwiftUI App、`ios/project.yml`、GitHub Actions 未簽署 `.ipa` 與 `bridge/akeyboard_ble_bridge.py`；側載至 iPhone 17 後完成加密配對，能傳送測試文字、`Enter`、`Backspace` 至 Windows 游標，且雙端診斷頁/終端機完整顯示狀態與錯誤碼。 |
| **M2 — Gemini Live 語音** | 串接 `AVAudioEngine` 16 kHz PCM 與 `URLSessionWebSocketTask` Gemini Live API、Keychain API Key 與設定畫面，完成 4G/5G 實機語音轉文字直打 PC。 |
| **M3 — 日常體驗打磨** | 補齊 iPhone 17 Action Button `AppIntent`、斷線待送重試佇列、最近 3 筆記憶體歷史與自動重連強化。 |
