# AKeyboard iOS

Native SwiftUI iOS voice dictation remote for Windows PC over Bluetooth Low Energy (BLE), powered by Google AI Studio (Gemini Live API, BYOK).

## Planned Architecture

- **iOS app (Swift + SwiftUI)**: Acts as a BLE Peripheral (`CBPeripheralManager`) with encrypted pairing, captures voice audio, streams directly to Gemini Live API (`wss://`), and sends finalized transcript/key commands as newline-delimited JSON.
- **Windows PC bridge (Python + `bleak`)**: Acts as a BLE Central (`BleakScanner` / `BleakClient`), reassembles chunked JSON commands, and types into the active Windows window via Win32 `SendInput`.
- **Build & CI**: Project generated via [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`project.yml`) and built on GitHub Actions (`macos-latest`) to produce unsigned `.ipa` artifacts for local sideloading (no Apple signing keys stored in the repo).

## Documentation

- [Product Specification (v0.1, 繁體中文)](docs/SPEC.md)

## Related

- Android & Classic Bluetooth PC bridge: [voice-keyboard-pc-bridge](https://github.com/Max97k/voice-keyboard-pc-bridge)

## License

Distributed under the Apache License 2.0. See [LICENSE](LICENSE) for details.
