# AKeyboard iOS 產品規格書（v0.1）

> **文件狀態**：v0.1 定案基準（經 EGM 審查修訂）
> **目標倉庫**：`Max97k/akeyboard-ios`（公開獨立倉庫；本規格書與本地測試向量為此倉庫之唯一基準，不假設與 Android 版 [voice-keyboard-pc-bridge](https://github.com/Max97k/voice-keyboard-pc-bridge) 自動同步）
> **最後更新**：2026-12-25

---

## 1. 產品定位與範圍 (Product Overview & Scope)

### 1.1 目標與核心價值
* **使用對象**：個人自用，不上架 App Store。
* **目標裝置**：
  * **手機端**：iPhone 17（辦公室使用自有 **4G/5G** 行動網路）。
  * **電腦端**：公司 Dell Pro 14 Plus（**PB14250**，Intel Wi-Fi 7 BE201 / BT 5.4 或 AX211 / BT 5.3），Windows 10/11，Python 3.10+（允許 `pip install`）。
* **解決的痛點**：繞過公司 Wi-Fi 防火牆限制——iPhone 直接透過 4G/5G 連線 Google AI Studio（Gemini Live API，採 BYOK「Bring Your Own Key」自備金鑰模式）進行語音轉寫，再經加密 **BLE 5.x** 將文字輸入至 Windows 前景焦點視窗。

### 1.2 明確不做項目 (Non-Goals)
* 不實作跨 App 懸浮泡泡視窗（iOS 系統不允許）
* 不實作 iOS 自訂鍵盤延伸程式（Custom Keyboard Extension）
* 不進行 App Store 上架流程，亦不在倉庫託管付費開發者憑證
* 不支援同時連接多台 Windows PC
* v0.1 不包含 Token 用量儀表板與 10 國語系介面翻譯（介面先固定繁體中文與英文技術標籤）

---

## 2. 系統架構與技術棧 (Architecture & Tech Stack)

```text
[iPhone 17 — Swift 6 + SwiftUI]
  ├── AVAudioEngine / AVAudioConverter  (16 kHz, 16-bit LE Mono PCM, 100 ms 區塊)
  ├── URLSessionWebSocketTask           (wss:// Gemini Live API, BYOK via 4G/5G)
  ├── Keychain Services                 (API Key, ThisDeviceOnly, 不同步 iCloud)
  ├── DiagnosticsStore                  (記憶體內 200 筆環形日誌 + 精簡狀態)
  └── CBPeripheralManager               (BLE Peripheral, 單一 Central, 單筆 in-flight,
                                         maximumUpdateValueLength 位元組分片 Notify)
             │
             ▼  Bluetooth 5.x LE (加密配對連線 + UTF-8 JSON Lines)
[Windows PC — Dell PB14250]
  └── bridge/akeyboard_ble_bridge.py
        ├── bleak (BleakScanner / BleakClient, BLE Central, 僅依 Service UUID 掃描)
        ├── 位元組緩衝重組 (以 \n 結尾, 上限 8 KiB) + asyncio.Queue
        └── Win32 SendInput (ctypes, UTF-16 LE code units / Enter / Backspace)
             │
             ▼
[Windows 前景焦點視窗（Teams / Outlook / Word / 瀏覽器）]
```

*(建置、CI 與側載流程見 [§6](#6-專案目錄ci-與側載流程-repo-layout-ci--sideloading)。)*

### 2.1 iOS 權限與生命週期
* **必備 `Info.plist` 鍵值**：
  * `NSBluetoothAlwaysUsageDescription`（BLE 廣播與連線說明）
  * `NSMicrophoneUsageDescription`（語音轉寫麥克風說明）
* **前景錄音原則**：v0.1 採前景運作；手動鎖屏、來電、Siri 或切換至背景時，若正在錄音則立即中止並送出 `activityEnd`。
* **藍牙重置恢復**：每次 `CBManagerState` 經 `.poweredOff` / `.resetting` 回到 `.poweredOn` 時，必須重新註冊 GATT Service 與 Characteristics。
* **螢幕防休眠**：僅於「廣播中／未連線」狀態動態啟用 `UIApplication.shared.isIdleTimerDisabled = true`（避免 iOS 將自訂 Service UUID 移至 overflow area 導致掃描不到）；已連線後可依系統預設休眠或提供手動保持喚醒開關。

---

## 3. 核心功能規格 (MVP v0.1 Functional Specifications)

> **範圍說明**：`v0.1` 涵蓋 **M1 + M2**（見 §9）；標註 `（見 §9 M3）` 者為 `v0.1` 之後的進階里程碑。

### 3.1 語音遙控主畫面 (Remote Dictation)
* **狀態摘要卡**：清楚並排顯示 `Windows 電腦`（BLE 連線狀態）與 `Google 語音`（Live 狀態），點擊開啟診斷頁。
* **轉寫預覽區**：即時顯示 `Interim`（暫存字幕）與 `Final`（定稿）。**`Interim` 僅供 iPhone 預覽，絕不送往 PC；僅 `Final` 定稿透過 BLE 送往 Windows。**
* **點擊切換錄音按鈕 (Tap-to-Toggle)**：採精簡 **4 狀態機**（`Idle → Connecting → Streaming → Error`）。點一下「開始錄音」並待收到 `setupComplete` 後送出音訊；再點一下「停止並送出」送出 `activityEnd`（連線中再點一下直接取消）。手動模式設 **90 秒**硬上限自動停止並提示。
* **遠端控制鍵**：`刪除`（`Backspace`）、`換行`（`Enter`）按鈕。
* **最後一筆失敗重送（單槽）**：傳送失敗（收到錯誤 ACK、逾時或斷線）時保留最後一筆待送內容並顯示「重送」按鈕；不建立背景 FIFO 重試佇列。
* **最近 3 筆記憶體歷史（見 §9 M3）**：僅存於 RAM（App 行程終止即清除），提供 `44×44 pt` 以上觸控熱區的複製與重送按鈕。

### 3.2 設定畫面 (Settings)
* **API Key**：提供連結直達 `https://aistudio.google.com/apikey`；使用 `SecureField` 輸入，支援貼上（自動去除頭尾空白）與「驗證並儲存」按鈕（**驗證通過後**才存入 Keychain `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`）。
  * **驗證方式**：以 HTTPS `GET https://generativelanguage.googleapis.com/v1beta/models` 並帶入 `x-goog-api-key` header 探測；`200` 判定通過、`400/401/403` 判定 `InvalidKey`、`429` 判定 `QuotaExceeded`、其餘失敗歸類為 `Network`。
* **模型選擇**：原生 `Picker`（預設 `gemini-3.5-transcribe-live`／`自訂模型 ID`），選擇自訂時才顯示輸入欄（不做動態 `models.list` 篩選）。
* **語言設定**：預設 `zh-TW`；選項包含 `zh-TW`、`zh-TW + en-US`、自動偵測（`[]`）、`zh-CN`、`en-US`、`ja-JP`、`ko-KR`。
* **轉寫模式**：`SMART`（預設，去除口語贅字與重複）與 `VERBATIM`（逐字）。
* **未連電腦時自動複製到剪貼簿**：預設開啟；未連接 Windows PC 時，定稿自動靜默寫入 `UIPasteboard.general.string` 並顯示提示。
* **Windows 電腦程式**：提供 GitHub 下載連結、完整安裝／啟動指令（`pip install bleak==3.1.0` + `python akeyboard_ble_bridge.py`，支援複製按鈕）與 ENG 輸入法提醒。
* **關於 AKeyboard**：顯示 `Bundle.main` 的版本號與 Build 編號，並附 GitHub 原始碼連結。
* **Action Button 支援（見 §9 M3）**：實作 `AppIntent` / 捷徑，供 iPhone 17 側邊動作按鈕啟動免觸碰語音輸入（停頓 1.2 秒自動停止並送出）。

### 3.3 雙端診斷與錯誤顯示 (Diagnostics & Error Reporting)
由於開發環境無實體 Mac 可接 Xcode Console，雙端必須內建可直接排錯的診斷介面（v0.1 僅保留排錯必要欄位，暫不納入延遲統計或音訊區塊計數器）：

* **iOS 內建診斷頁 (In-App Diagnostics)**：
  * **狀態摘要**：`CBManagerState`、廣播狀態、活躍 Central 與 `maximumUpdateValueLength`（ATT Notify 最大酬載長度，即 `ATT_MTU - 3`）、Gemini WebSocket 狀態與 close/HTTP code、最後錯誤碼。
  * **環形日誌（RAM 最新 200 筆）**：含時間戳記與分類標籤（`[BLE]` / `[LIVE]` / `[AUDIO]` / `[ERR]`），提供「複製」與「清除」按鈕。
  * **隱私遮罩原則**：**嚴禁**記錄 API Key（同時遮罩 `key=REDACTED` 與原始 Key 子字串）、原始音訊或轉寫明文。
* **Windows PC Bridge 終端機輸出**：
  * 輸出結構化狀態標籤、錯誤代碼與具體繁體中文排錯步驟（涵蓋 `no_focus`、`uipi`、藍牙關閉/權限遭拒、配對快取失效等）。
  * 預設僅輸出字元數統計（不印出轉寫明文）；明確指定 `--verbose` 參數時才輸出明文供本地除錯。

---

## 4. 通訊協定規格 (Protocol Specifications)

### 4.1 Gemini Live API
* **WebSocket Endpoint**：
  `wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`
* **認證方式**：固定透過 **`x-goog-api-key` HTTP header** 傳遞（已於 Build 4 實機驗證通過，不將金鑰置於 URL；日誌仍維持遮罩 `key=REDACTED` 與原始 Key 子字串）。
* **`setup` JSON 範例**：
  ```json
  {
    "setup": {
      "model": "models/gemini-3.5-transcribe-live",
      "generationConfig": {
        "responseModalities": ["TEXT"]
      },
      "inputAudioTranscription": {
        "languageCodes": ["zh-TW"],
        "mode": "SMART"
      },
      "realtimeInputConfig": {
        "automaticActivityDetection": {
          "disabled": true
        }
      }
    }
  }
  ```
  * 非 `transcribe` 模型：`responseModalities` 設為 `["AUDIO"]`，`inputAudioTranscription` 設為 `{}`。
  * 自動偵測語言時 `languageCodes` 傳入 `[]`；逐字模式 `mode` 設為 `"VERBATIM"`。
  * **前置驗證**：M2 開始前必須以實機金鑰驗證 `gemini-3.5-transcribe-live` 在帳號區域支援 `bidiGenerateContent`。
* **音訊採集與傳輸**：
  * `AVAudioSession` 設為 `.record`（搭配 `.measurement` 或 `.voiceChat`），使用 `AVAudioEngine` + `AVAudioConverter` 轉為 `16 kHz / 16-bit signed LE / mono PCM`。
  * 每 `100 ms`（`3,200 bytes`）打包 Base64 送出：
    ```json
    {"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":"<base64>"}}}
    ```
  * 必須監聽 `AVAudioEngineConfigurationChange`（耳機/藍牙路由切換時重設 tap 與 converter）、處理 `AVAudioSession.interruptionNotification`（來電/Siri 中止錄音並送 `activityEnd`），並在麥克風權限遭拒時提供前往系統設定的引導按鈕。
* **語句邊界與回應解析**：
  * 開始／結束語句：`{"realtimeInput":{"activityStart":{}}}` 與 `{"realtimeInput":{"activityEnd":{}}}`。
  * 暫存字幕：`serverContent.interimInputTranscription.text`（僅更新 iPhone 預覽）。
  * 定稿文字：`serverContent.inputTranscription.text`（顯示並於定稿／`serverContent.turnComplete` 時觸發 BLE 送出；單次按住週期內避免重複送出相同文字）。
* **逾時動作**：
  * `setup` 逾時 **10 秒**：關閉 WebSocket、回到 `Error` 狀態並顯示錯誤碼。
  * 閒置 TTL **45 秒**：非錄音狀態下逾時主動關閉 WebSocket，下次按住時重新連線。
  * `activityEnd` 收尾等待 **2 秒**：逾時後結束等待，保留並處理已收到的定稿內容。
* **錯誤分類映射**：

| 來源條件 | 分類 |
| :--- | :--- |
| HTTP `401` / `403`、HTTP `400` 含 `API_KEY_INVALID`、WS close 含 `API key` / `unauthorized` / `permission` | `InvalidKey` |
| HTTP `429`、訊息含 `quota` | `QuotaExceeded` |
| 訊息含 `location is not supported`、`Regional restrictions`、或 `FAILED_PRECONDITION` 且含 `location` | `RegionNotSupported` |
| 逾時、斷線、其餘非 `1000` WS close code | `Network` |

### 4.2 BLE GATT 協定

#### 專屬 UUID
本組 UUID 專供 BLE 使用，與 Android Classic Bluetooth RFCOMM（串流序列埠協定）UUID `8e7b3f20-...` 區隔：

| 項目 | UUID | 屬性 / 方向 |
| :--- | :--- | :--- |
| Service | `8e7b3f21-4c6a-4d8e-9a1b-2c3d4e5f6a7b` | Primary Service（廣播用） |
| TX Characteristic | `8e7b3f22-4c6a-4d8e-9a1b-2c3d4e5f6a7b` | `notifyEncryptionRequired`（iPhone → PC） |
| RX Characteristic | `8e7b3f23-4c6a-4d8e-9a1b-2c3d4e5f6a7b` | `writeEncryptionRequired`（`response=True`，PC → iPhone） |

#### 連線、配對與單一 Central 保護
* **廣播酬載**：Legacy BLE 廣告封包上限 31 bytes（128-bit UUID 已佔 18 bytes），因此僅廣播 `CBAdvertisementDataServiceUUIDsKey`；不依賴裝置名稱匹配。
* **探索原則**：Windows `bleak` **嚴格僅依 Service UUID 掃描**，禁止快取 MAC 位址（因應 iOS 隨機位址 RPA 輪換）。
* **配對與失效處理**：首次配對觸發方式（Windows 系統設定配對 vs `client.pair()`）於 M0/M1 實機確認；若存取受保護特徵值出現 `AccessDenied` / `InsufficientAuthentication` / 配對快取失效，終端機應明確提示使用者在 Windows 與 iPhone 雙方移除裝置後重新配對。
* **重連退避**：透過 `bleak` `disconnected_callback` 偵測斷線，以指數退避（`1s → 2s → 5s` 上限）重新掃描與探索服務。
* **單一 Central 擁有權**：iOS 端僅維護一個 `activeCentral: CBCentral?`：
  * `updateValue` **必傳 `[activeCentral]`**（禁止傳 `nil`）。
  * 忽略來自非 `activeCentral` 的所有寫入請求。
  * 進入訂閱狀態後立即停止廣播；於 `didUnsubscribeFrom` 清空狀態與待送佇列並重新開始廣播。

#### 分片、序列化與重組
* **嚴格單筆 in-flight**：iPhone 端一次僅允許 **1 筆**未完成指令（等待 RX ACK 或 **5 秒逾時**後才允許送出下一筆），因此無需額外 `id` 關聯欄位。
* **位元組層級分片**：訊息採 UTF-8 編碼並以 `\n` 結尾。iPhone 依 `CBCentral.maximumUpdateValueLength`（保護下限 `>= 20` bytes）對 UTF-8 **bytes** 切塊呼叫 `updateValue`；若回傳 `false`，則暫停並等待 `peripheralManagerIsReady(toUpdateSubscribers:)` 續傳，避免因發送緩衝區已滿而遺失分片。
* **接收端重組與上限**：Windows 累積 `start_notify` 收到的位元組直到 `\n` 後才執行 UTF-8 解碼，單行緩衝上限為 **`8 KiB`（8,192 bytes）**。
  * **超長確定行為**：若累積超過 `8,192 bytes` 仍未收到 `\n`，回傳 `{"ok":false,"err":"line_too_long"}\n`、清空緩衝區並**主動斷線重連**。
  * **連線重置**：每次連線與斷線時必清空接收緩衝區。
* **並發隔離**：Windows 端將 `Win32 SendInput` 交由 `asyncio.Queue` worker 執行（脫離 `start_notify` callback）；RX ACK 寫入（`write_gatt_char(..., response=True)`）以 `asyncio.Lock` 序列化。

#### 指令、回應與內嵌錯誤碼表
* **手機 → 電腦指令**：
  * 文字輸入：`{"type":"text","value":"你好世界"}`
  * 按鍵：`{"type":"key","key":"ENTER"}` 或 `{"type":"key","key":"BACKSPACE"}`
* **電腦 → 手機回應**：
  * 成功：`{"ok":true}`
  * 失敗：`{"ok":false,"err":"<code>"}`
* **Win32 `SendInput` 注入規範**：
  * 以 `utf-16-le` code units 逐一注入 `KEYEVENTF_UNICODE` 事件（支援 emoji 與 CJK Extension B surrogate pairs）。
  * 檢查 `SendInput` 回傳事件數與 `GetLastError()`，不符預期即回報失敗。
  * 拒絕或剝除 `text` 欄位中的原始 `\n` / `\r` / `\t`，避免誤觸終端機送出。
  * **Windows 輸入法注意事項**：語音輸入時目標視窗須切換為**英文輸入法（ENG）**，避免注音／倉頡等 IME 攔截 Unicode 注入字元或將半形標點轉換為全形。
* **固定驗證順序與錯誤代碼**（`line_too_long → utf8 → bad_json → bad_payload → unknown_type → bad_value / bad_key → no_focus → uipi / send_failed`）：

| 錯誤代碼 | 觸發條件 | 連線動作 | 排錯提示 |
| :--- | :--- | :--- | :--- |
| `line_too_long` | 單行累積超過 `8 KiB`（8,192 bytes）仍無 `\n` | 清空緩衝並斷線重連 | 縮短單次送出文字長度 |
| `utf8` | 位元組無法以 UTF-8 解碼 | 維持連線 | 檢查發送端 UTF-8 位元組分片邏輯 |
| `bad_json` | 無法解析為合法 JSON | 維持連線 | 檢查訊息是否截斷或損壞 |
| `bad_payload` | JSON 根物件非 object（dict） | 維持連線 | 確認格式為 `{"type": ...}` |
| `unknown_type` | `type` 非 `"text"` 亦非 `"key"` | 維持連線 | 僅支援 `text` 與 `key` |
| `bad_value` | `type="text"` 但缺少 `value` 或非字串 | 維持連線 | 確認 `value` 為字串型別 |
| `bad_key` | `type="key"` 但非 `"ENTER"` / `"BACKSPACE"` | 維持連線 | 確認按鍵名稱拼寫與大寫 |
| `no_focus` | `GetForegroundWindow() == 0` | 維持連線 | 點擊目標視窗使其取得焦點後重送 |
| `uipi` | 目標為高權限管理員視窗，遭 UIPI 阻擋（`SendInput == 0`） | 維持連線 | 改以系統管理員身分啟動 bridge，或切換至一般視窗 |
| `send_failed` | `SendInput` 回傳事件數與預期不符 | 維持連線 | 檢查終端機 `GetLastError()` 並重試 |

---

## 5. 安全與隱私設計 (Security & Privacy)

* **零開發者後端**：音訊僅由 iPhone 經 TLS（`wss://`）直連 Google AI Studio，不寫入磁碟。
* **金鑰防護**：API Key 儲存於 iOS Keychain `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`，排除 iCloud 備份與裝置移轉；優先以 HTTP header 傳送，日誌同時遮罩 `key=REDACTED` 與原始 Key 子字串。
* **BLE 鏈路加密**：TX / RX 強制 `EncryptionRequired`，透過系統配對程序建立信任後加密重連。
* **公開倉庫機密防護（Repo Hygiene）**：嚴禁提交 `.p12`、`.mobileprovision`、Apple ID、私鑰或 API Key 至倉庫。
* **記憶體暫存**：最近 3 筆歷史與 200 筆診斷日誌皆只存於 RAM，App 行程終止即清空。

---

## 6. 專案目錄、CI 與側載流程 (Repo Layout, CI & Sideloading)

```text
akeyboard-ios/
├── .github/workflows/
│   └── ci.yml                    # CI：產出未簽署 .ipa 與執行 Python 單元測試
├── docs/
│   └── SPEC.md                   # 本文件
├── ios/
│   ├── project.yml               # XcodeGen 定義檔
│   ├── Sources/                  # SwiftUI 介面、BLE、Gemini Live、Keychain、Diagnostics
│   └── Tests/                    # XCTest 單元測試（純邏輯：分片、Live 解析、錯誤映射）
├── bridge/
│   ├── requirements.txt          # 釘選 bleak 版本
│   ├── akeyboard_ble_bridge.py   # Windows BLE Central (bleak + Win32 SendInput)
│   └── test_ble_bridge.py        # Python unittest（分片重組、驗證順序、錯誤碼）
├── .gitignore
├── LICENSE
└── README.md
```

* **CI 分流**（分片、解析、錯誤映射等純邏輯必須與 UIKit/CoreBluetooth/Win32 解耦）：
  1. `ios` Job（預設 `macos-26`／Xcode 26 + iOS 26 SDK；手動觸發可切換 `macos-15` 或 `macos-15-intel` 備援）：`xcodegen generate` → `xcodebuild test` → 編譯無簽名 `.app` 打包成未簽署 `.ipa` 上傳 Artifact。
  2. `bridge` Job（`windows-latest`）：安裝 `bridge/requirements.txt` → 執行 `python -m unittest discover -s bridge -p "test_*.py"`。

### 6.1 側載與續簽流程
* 自 GitHub Actions 下載未簽署 `.ipa`，於 Windows 使用**備用 Apple ID** 搭配 **Sideloadly / AltStore** 簽名並側載至 iPhone 17。
* 免費 Personal Team 簽名有效期限為 **7 天**，到期前透過 **USB 或與簽名電腦同一區域 Wi-Fi** 續簽。
* 前置需求：iPhone 17 須先開啟「設定 → 隱私權與安全性 → 開發者模式」。

---

## 7. 替代方案評估 (Alternatives Considered)

| 替代方案 | 否決理由與取捨 |
| :--- | :--- |
| **iOS 自訂鍵盤（Custom Keyboard Extension）** | 企業 App（Teams/Outlook）可能封鎖第三方鍵盤；延伸程式記憶體限制嚴格且無法直接長駐錄音，按麥克風仍須跳轉回主 App。 |
| **Wi-Fi / 區網 WebSocket** | 公司內網防火牆與 AP Isolation 阻擋裝置直連，不符合辦公室實際使用環境。 |
| **Windows 當 BLE Peripheral / iOS 當 Central** | Windows `bleak` 為 Central 函式庫；Python 標準庫不支援 BLE GATT Server，且 WinRT Server 模式在企業筆電上快取與權限問題較多。 |
| **付費 Apple Developer（\$99/年）+ TestFlight / 購入 Mac** | 個人自用單機工具無上架需求，初期先以 GitHub Actions 免費額度 + 備用帳號側載驗證價值；若長期維護成本過高再評估購入二手 Apple Silicon Mac mini。 |

---

## 8. 風險與限制 (Risks & Limits)

| 風險 / 限制 | 影響 | 緩解措施 |
| :--- | :--- | :--- |
| **公司 IT GPO / EDR 阻擋 BLE 或 `SendInput`** | 無法掃描配對或無法注入按鍵 | 列為 **M0 Go/No-Go 關卡**，先在 Dell PB14250 實測通過再投入 iOS 開發。 |
| **免費 Apple ID 側載限制** | 每 7 天過期、同時最多 3 個側載 App、每 7 天最多 10 個 App ID | 僅保留單一 App，固定每週透過 USB 或區域 Wi-Fi 續簽（AltServer 可自動刷新）。 |
| **BLE 配對快取不一致 / RPA 輪換** | 重簽或藍牙重啟後無法重連 | 掃描僅認 Service UUID（禁存 MAC）；於終端機明確提供雙端移除重配提示。 |
| **iOS 鎖屏或背景中斷** | 廣播移至 overflow area 或錄音被系統終止 | 廣播期間動態保持螢幕喚醒；錄音中斷時乾淨送出 `activityEnd` 並顯示錯誤。 |
| **Windows UIPI 高權限視窗阻擋** | 無法向管理員視窗輸入文字 | 偵測 `SendInput == 0` 回傳 `uipi`，提示改以管理員權限啟動 bridge。 |
| **BYOK API 配額與區域限制** | 受 Google AI Studio 免費額度與支援區域限制 | 4G/5G 確認在支援區域內使用，於診斷頁完整呈現 `QuotaExceeded` / `RegionNotSupported`。 |

---

## 9. 分階段開發里程碑 (Milestones & Acceptance Criteria)

| 里程碑 | 目標與驗收標準 |
| :--- | :--- |
| **M0 — 環境驗證（Go/No-Go）** | 在公司 Dell PB14250 實測：(1) `pip install bleak` 並確認能完成加密 BLE 配對與雙向 GATT Notify/Write（可用任意測試 Peripheral）；(2) Python `ctypes` Win32 `SendInput` Unicode 打字未被公司 EDR 攔截。兩項皆通過才進入 M1。 |
| **M1 — BLE 端到端打通** | 完成最小 SwiftUI App、`ios/project.yml`、GitHub Actions 未簽署 `.ipa` 與 `bridge/akeyboard_ble_bridge.py`；側載至 iPhone 17 後完成加密配對，能傳送中英文、emoji 與 `Enter` / `Backspace` 至 Windows 游標，且雙端診斷頁與終端機完整顯示狀態與錯誤碼。 |
| **M2 — Gemini Live 語音（v0.1 完工基準）** | 實測預設模型可用性，串接 `AVAudioEngine` 16 kHz PCM、`URLSessionWebSocketTask` Gemini Live API、Keychain 與設定畫面；完成 4G/5G 語音轉寫並僅將 `Final` 定稿輸入至 Windows PC 前景焦點視窗。 |
| **M3 — 進階操作與穩定性（v0.1 之後）** | 補齊 iPhone 17 Action Button `AppIntent`、最近 3 筆記憶體歷史；驗證藍牙開關切換或 bridge 重啟後於 10 秒內自動恢復連線。 |
