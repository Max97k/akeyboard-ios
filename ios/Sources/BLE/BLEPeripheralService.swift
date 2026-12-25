// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Combine
@preconcurrency import CoreBluetooth
import Foundation

@MainActor
final class BLEPeripheralService: NSObject, ObservableObject {
    @Published private(set) var bluetoothStateText: String = "initializing"
    @Published private(set) var isAdvertising: Bool = false
    @Published private(set) var isSubscribed: Bool = false
    @Published private(set) var maxUpdateLength: Int = 0
    @Published private(set) var isSending: Bool = false
    @Published private(set) var lastStatus: String = "等待藍牙啟動"
    @Published private(set) var lastErrorCode: String?
    @Published private(set) var lastFailedCommand: BridgeCommand?

    private let diagnostics: DiagnosticsStore
    private var manager: CBPeripheralManager?
    private var txCharacteristic: CBMutableCharacteristic?
    private var rxCharacteristic: CBMutableCharacteristic?
    private var activeCentral: CBCentral?

    private var pendingChunks: [Data] = []
    private var inFlightCommand: BridgeCommand?
    private var ackTimeoutTask: Task<Void, Never>?
    private var rxLineBuffer = LineBuffer()

    private let serviceUUID = CBUUID(string: BridgeUUIDs.service)
    private let txUUID = CBUUID(string: BridgeUUIDs.tx)
    private let rxUUID = CBUUID(string: BridgeUUIDs.rx)

    var shouldKeepScreenAwake: Bool {
        !isSubscribed
    }

    init(diagnostics: DiagnosticsStore) {
        self.diagnostics = diagnostics
        super.init()
        self.manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func restartAdvertising() {
        guard let manager, manager.state == .poweredOn else {
            diagnostics.log(.ble, "restartAdvertising skipped (state=\(bluetoothStateText))")
            return
        }
        if isSubscribed {
            diagnostics.log(.ble, "restartAdvertising skipped (already subscribed)")
            return
        }
        manager.stopAdvertising()
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceUUID]])
        diagnostics.log(.ble, "startAdvertising uuid=\(BridgeUUIDs.service)")
    }

    func send(_ command: BridgeCommand) {
        guard let manager, let central = activeCentral, let tx = txCharacteristic else {
            lastFailedCommand = command
            lastErrorCode = "not_connected"
            lastStatus = "尚未連線 Windows PC"
            diagnostics.log(.err, "send blocked (no activeCentral) \(command.summary)")
            return
        }
        guard inFlightCommand == nil else {
            lastStatus = "上一筆傳送中，請稍候"
            diagnostics.log(.ble, "send dropped (single in-flight busy) \(command.summary)")
            return
        }
        do {
            let lineData = try command.encodeLine()
            let maxLen = max(BridgeProtocolConstants.minChunkBytes, central.maximumUpdateValueLength)
            maxUpdateLength = central.maximumUpdateValueLength
            pendingChunks = ByteChunker.chunk(lineData, maxChunkLength: maxLen)
            inFlightCommand = command
            isSending = true
            lastErrorCode = nil
            lastStatus = "傳送中 \(command.summary)..."
            diagnostics.log(.ble, "tx start \(command.summary) bytes=\(lineData.count) chunks=\(pendingChunks.count) maxLen=\(maxLen)")
            startAckTimeout()
            flushPendingChunks(manager: manager, central: central, tx: tx)
        } catch {
            lastFailedCommand = command
            lastErrorCode = "encode_failed"
            lastStatus = "編碼失敗：\(error.localizedDescription)"
            diagnostics.log(.err, "encode failed: \(error.localizedDescription)")
        }
    }

    func resendLastFailed() {
        guard let command = lastFailedCommand else { return }
        send(command)
    }

    private func setupService(on manager: CBPeripheralManager) {
        manager.removeAllServices()
        let tx = CBMutableCharacteristic(
            type: txUUID,
            properties: [.notifyEncryptionRequired],
            value: nil,
            permissions: [.readable]
        )
        let rx = CBMutableCharacteristic(
            type: rxUUID,
            properties: [.write],
            value: nil,
            permissions: [.writeEncryptionRequired]
        )
        let service = CBMutableService(type: serviceUUID, primary: true)
        service.characteristics = [tx, rx]
        txCharacteristic = tx
        rxCharacteristic = rx
        manager.add(service)
        diagnostics.log(.ble, "adding GATT service \(BridgeUUIDs.service)")
    }

    private func flushPendingChunks(manager: CBPeripheralManager, central: CBCentral, tx: CBMutableCharacteristic) {
        while let next = pendingChunks.first {
            let sent = manager.updateValue(next, for: tx, onSubscribedCentrals: [central])
            if sent {
                pendingChunks.removeFirst()
            } else {
                diagnostics.log(.ble, "updateValue queue full, waiting for isReady (\(pendingChunks.count) chunks left)")
                return
            }
        }
    }

    private func startAckTimeout() {
        ackTimeoutTask?.cancel()
        ackTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, let cmd = self.inFlightCommand else { return }
            self.failInFlight(command: cmd, code: "ack_timeout", message: "等待 PC 回應逾時（5 秒）")
        }
    }

    private func clearInFlight() {
        ackTimeoutTask?.cancel()
        ackTimeoutTask = nil
        pendingChunks.removeAll()
        inFlightCommand = nil
        isSending = false
    }

    private func failInFlight(command: BridgeCommand, code: String, message: String) {
        clearInFlight()
        lastFailedCommand = command
        lastErrorCode = code
        lastStatus = message
        diagnostics.log(.err, "tx failed \(command.summary) err=\(code) msg=\(message)")
    }

    private func handleIncomingRxData(_ data: Data) {
        do {
            let lines = try rxLineBuffer.feed(data)
            for line in lines {
                switch BridgeResponse.decodeLine(line) {
                case .success(let response):
                    if response.ok {
                        let cmd = inFlightCommand
                        clearInFlight()
                        lastFailedCommand = nil
                        lastErrorCode = nil
                        lastStatus = "PC 已接收"
                        diagnostics.log(.ble, "ack ok for \(cmd?.summary ?? "unknown")")
                    } else {
                        let code = response.err ?? "unknown"
                        if let cmd = inFlightCommand {
                            failInFlight(command: cmd, code: code, message: "PC 回報錯誤：\(code)")
                        } else {
                            lastErrorCode = code
                            lastStatus = "PC 回報錯誤：\(code)"
                            diagnostics.log(.err, "unsolicited ack err=\(code)")
                        }
                    }
                case .failure(let error):
                    diagnostics.log(.err, "rx decode failed: \(error)")
                }
            }
        } catch {
            rxLineBuffer.clear()
            diagnostics.log(.err, "rx buffer overflow: \(error)")
        }
    }

    private static func describeState(_ state: CBManagerState) -> String {
        switch state {
        case .unknown: "unknown"
        case .resetting: "resetting"
        case .unsupported: "unsupported"
        case .unauthorized: "unauthorized"
        case .poweredOff: "poweredOff"
        case .poweredOn: "poweredOn"
        @unknown default: "unknown(\(state.rawValue))"
        }
    }
}

extension BLEPeripheralService: CBPeripheralManagerDelegate {
    nonisolated func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated {
            let stateText = Self.describeState(peripheral.state)
            bluetoothStateText = stateText
            diagnostics.log(.ble, "state=\(stateText)")

            if peripheral.state == .poweredOn {
                setupService(on: peripheral)
            } else {
                isAdvertising = false
                isSubscribed = false
                activeCentral = nil
                maxUpdateLength = 0
                rxLineBuffer.clear()
                if let cmd = inFlightCommand {
                    failInFlight(command: cmd, code: "ble_\(stateText)", message: "藍牙狀態：\(stateText)")
                } else {
                    lastStatus = "藍牙狀態：\(stateText)"
                }
            }
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                lastErrorCode = "add_service_failed"
                lastStatus = "建立 GATT Service 失敗"
                diagnostics.log(.err, "didAddService error=\(error.localizedDescription)")
                return
            }
            diagnostics.log(.ble, "didAddService ok")
            peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceUUID]])
        }
    }

    nonisolated func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                isAdvertising = false
                lastErrorCode = "adv_failed"
                lastStatus = "廣播失敗"
                diagnostics.log(.err, "startAdvertising error=\(error.localizedDescription)")
                return
            }
            isAdvertising = true
            lastStatus = "廣播中，等待 Windows PC 連線..."
            diagnostics.log(.ble, "advertising active")
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        MainActor.assumeIsolated {
            if let existing = activeCentral, existing.identifier != central.identifier {
                diagnostics.log(.ble, "ignoring extra central subscribe")
                return
            }
            activeCentral = central
            isSubscribed = true
            isAdvertising = false
            maxUpdateLength = central.maximumUpdateValueLength
            rxLineBuffer.clear()
            peripheral.stopAdvertising()
            lastErrorCode = nil
            lastStatus = "已連線 Windows PC"
            diagnostics.log(.ble, "subscribed maxUpdateValueLength=\(central.maximumUpdateValueLength)")
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        MainActor.assumeIsolated {
            guard activeCentral?.identifier == central.identifier else { return }
            activeCentral = nil
            isSubscribed = false
            maxUpdateLength = 0
            rxLineBuffer.clear()
            if let cmd = inFlightCommand {
                failInFlight(command: cmd, code: "disconnected", message: "PC 已斷線")
            } else {
                lastStatus = "PC 已斷線，重新廣播中..."
            }
            diagnostics.log(.ble, "unsubscribed, restarting advertising")
            if peripheral.state == .poweredOn {
                peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceUUID]])
            }
        }
    }

    nonisolated func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        MainActor.assumeIsolated {
            guard let central = activeCentral, let tx = txCharacteristic, !pendingChunks.isEmpty else { return }
            flushPendingChunks(manager: peripheral, central: central, tx: tx)
        }
    }

    nonisolated func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        // CoreBluetooth delivers delegate callbacks on queue: .main.
        nonisolated(unsafe) let safeRequests = requests
        MainActor.assumeIsolated {
            for request in safeRequests {
                guard let active = activeCentral, request.central.identifier == active.identifier else {
                    peripheral.respond(to: request, withResult: .insufficientAuthorization)
                    diagnostics.log(.ble, "rejected write from non-active central")
                    continue
                }
                guard request.characteristic.uuid == rxUUID, let value = request.value else {
                    peripheral.respond(to: request, withResult: .attributeNotFound)
                    continue
                }
                handleIncomingRxData(value)
                peripheral.respond(to: request, withResult: .success)
            }
        }
    }
}
