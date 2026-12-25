# Copyright 2026 Max97k
# SPDX-License-Identifier: Apache-2.0

"""M0 Go/No-Go verification script for AKeyboard iOS on Windows 10/11 (Dell PB14250).

Checks:
  1. Win32 ctypes SendInput Unicode injection (including UTF-16 surrogate pairs).
  2. bleak BLE scanning (no admin rights required; detects GPO/Bluetooth off).
  3. Optional BLE GATT round-trip with iPhone 17 running LightBlue Virtual Peripheral
     (encrypted pairing, notify subscription, and write with response=True).
"""

from __future__ import annotations

import argparse
import asyncio
import ctypes
from ctypes import wintypes
import sys
import time

DEFAULT_SERVICE_UUID = "8e7b3f21-4c6a-4d8e-9a1b-2c3d4e5f6a7b"
DEFAULT_TX_UUID = "8e7b3f22-4c6a-4d8e-9a1b-2c3d4e5f6a7b"
DEFAULT_RX_UUID = "8e7b3f23-4c6a-4d8e-9a1b-2c3d4e5f6a7b"
DEFAULT_TEST_TEXT = "AKeyboard M0 測試 🚀"

INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_UNICODE = 0x0004
ULONG_PTR = ctypes.c_size_t


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG),
        ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wintypes.WORD),
        ("wScan", wintypes.WORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [
        ("uMsg", wintypes.DWORD),
        ("wParamL", wintypes.WORD),
        ("wParamH", wintypes.WORD),
    ]


class _INPUT_UNION(ctypes.Union):
    _fields_ = [
        ("mi", MOUSEINPUT),
        ("ki", KEYBDINPUT),
        ("hi", HARDWAREINPUT),
    ]


class INPUT(ctypes.Structure):
    _fields_ = [
        ("type", wintypes.DWORD),
        ("union", _INPUT_UNION),
    ]


if sys.platform == "win32":
    _user32 = ctypes.WinDLL("user32", use_last_error=True)
    _user32.SendInput.argtypes = [wintypes.UINT, ctypes.POINTER(INPUT), ctypes.c_int]
    _user32.SendInput.restype = wintypes.UINT
    _user32.GetForegroundWindow.argtypes = []
    _user32.GetForegroundWindow.restype = wintypes.HWND
else:
    _user32 = None


def _configure_console_encoding() -> None:
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if callable(reconfigure):
            try:
                reconfigure(encoding="utf-8", errors="replace")
            except (OSError, ValueError):
                pass


def _build_unicode_inputs(text: str) -> list[INPUT]:
    """Encode text as UTF-16LE code units so emoji / CJK Ext B use surrogate pairs."""
    encoded = text.encode("utf-16-le")
    inputs: list[INPUT] = []
    for i in range(0, len(encoded), 2):
        code_unit = int.from_bytes(encoded[i : i + 2], "little")
        for flags in (KEYEVENTF_UNICODE, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP):
            ki = KEYBDINPUT(wVk=0, wScan=code_unit, dwFlags=flags, time=0, dwExtraInfo=0)
            inputs.append(INPUT(type=INPUT_KEYBOARD, union=_INPUT_UNION(ki=ki)))
    return inputs


def run_sendinput_test(text: str = DEFAULT_TEST_TEXT) -> bool:
    print("\n=== [1/2] Win32 SendInput Unicode 測試 ===")
    if sys.platform != "win32" or _user32 is None:
        print("[ERR] SendInput 測試僅支援 Windows (win32)。")
        return False

    print("請立即切換並點擊「記事本」(輸入法請切至英文 ENG)。")
    for remaining in (3, 2, 1):
        print(f"  倒數 {remaining} 秒...")
        time.sleep(1)

    hwnd = _user32.GetForegroundWindow()
    if not hwnd:
        print("[ERR:no_focus] 偵測不到前景焦點視窗，請確認記事本已點擊取得焦點。")
        return False

    inputs = _build_unicode_inputs(text)
    arr = (INPUT * len(inputs))(*inputs)
    ctypes.set_last_error(0)
    sent = _user32.SendInput(len(inputs), arr, ctypes.sizeof(INPUT))
    last_err = ctypes.get_last_error()

    if sent == 0:
        print(f"[ERR:uipi] SendInput 回傳 0（GetLastError={last_err}）。")
        print("  排錯：若目標為系統管理員視窗，請改點一般記事本；若仍為 0，可能遭公司 EDR/防毒攔截。")
        return False
    if sent != len(inputs):
        print(f"[ERR:send_failed] SendInput 僅送出 {sent}/{len(inputs)} 事件（GetLastError={last_err}）。")
        return False

    print(f"[OK] SendInput 已送出 {sent}/{len(inputs)} 事件，請肉眼確認記事本是否正確顯示：{text}")
    return True


def _import_bleak():
    try:
        from bleak import BleakClient, BleakScanner
        return BleakScanner, BleakClient
    except ImportError:
        print("[ERR] 尚未安裝 bleak。請先執行：pip install -r bridge/requirements.txt")
        return None, None


async def run_scan_test(service_uuid: str, timeout: float) -> bool:
    print(f"\n=== [2/2] bleak BLE 掃描測試（{timeout:.1f} 秒）===")
    BleakScanner, _ = _import_bleak()
    if BleakScanner is None:
        return False

    target = service_uuid.lower()
    try:
        discovered = await BleakScanner.discover(timeout=timeout, return_adv=True)
    except Exception as exc:
        print(f"[ERR] BLE 掃描失敗：{type(exc).__name__}: {exc}")
        print("  排錯：確認 Windows 藍牙已開啟、未開飛航模式、且未被公司 IT 群組原則 (GPO) 限制藍牙存取。")
        return False

    items = sorted(discovered.values(), key=lambda pair: pair[1].rssi or -999, reverse=True)
    print(f"[OK] 掃描成功，共發現 {len(items)} 台 BLE 裝置（顯示前 15 台）：")
    matched = False
    for device, adv in items[:15]:
        uuids = [u.lower() for u in (adv.service_uuids or [])]
        is_target = target in uuids
        if is_target:
            matched = True
        marker = " <-- [MATCH]" if is_target else ""
        name = adv.local_name or device.name or "(未命名)"
        print(f"  RSSI={adv.rssi:>4}  name={name:<24}  uuids={uuids}{marker}")

    if matched:
        print(f"[FOUND] 已找到目標 Service UUID：{service_uuid}")
    else:
        print(f"[INFO] 尚未看到目標 Service UUID（{service_uuid}）。若要對測 iPhone 17，請於 LightBlue 開啟 Virtual Peripheral 後執行 --gatt。")
    return True


async def run_gatt_test(
    service_uuid: str,
    tx_uuid: str,
    rx_uuid: str,
    timeout: float,
    do_pair: bool,
    listen_seconds: float,
) -> bool:
    print("\n=== BLE GATT 雙向對測（搭配 iPhone 17 LightBlue Virtual Peripheral）===")
    BleakScanner, BleakClient = _import_bleak()
    if BleakScanner is None or BleakClient is None:
        return False

    target_svc = service_uuid.lower()
    target_tx = tx_uuid.lower()
    target_rx = rx_uuid.lower()

    print(f"[SCAN] 僅依 Service UUID 掃描：{service_uuid}（逾時 {timeout:.1f} 秒）...")
    try:
        device = await BleakScanner.find_device_by_filter(
            lambda d, adv: target_svc in [u.lower() for u in (adv.service_uuids or [])],
            timeout=timeout,
        )
    except Exception as exc:
        print(f"[ERR] 掃描失敗：{type(exc).__name__}: {exc}")
        return False

    if device is None:
        print("[ERR] 找不到廣播目標 Service UUID 的裝置。")
        print("  排錯：確認 iPhone 17 螢幕保持開啟、LightBlue 的 Virtual Peripheral 已勾選並開始廣播該 UUID。")
        return False

    print(f"[FOUND] 找到裝置：{device.name or '(未命名)'}（開始連線...）")

    def on_notify(_sender, data: bytearray) -> None:
        preview = data.decode("utf-8", errors="replace")
        print(f"  [RX Notify] {len(data)} bytes | {preview!r}")

    try:
        async with BleakClient(device, timeout=15.0) as client:
            print(f"[CONN] 已連線！is_connected={client.is_connected} mtu_size={getattr(client, 'mtu_size', 'N/A')}")

            if do_pair:
                print("[PAIR] 嘗試執行 client.pair()（若跳出系統配對視窗請雙方確認）...")
                try:
                    paired = await client.pair()
                    print(f"[PAIR] 結果：{paired}")
                except NotImplementedError:
                    print("[WARN] 此平台/後端不支援程式觸發 pair()，改由存取受保護特徵值時觸發系統配對。")
                except Exception as exc:
                    print(f"[ERR:PAIR] 配對失敗：{type(exc).__name__}: {exc}")
                    print("  排錯：若出現 AccessDenied / InsufficientAuthentication，請於 Windows 與 iPhone 雙方「忘記此裝置」後重試。")

            svc = client.services.get_service(target_svc)
            if svc is None:
                print(f"[ERR] 找不到 Service {service_uuid}。可用服務：{[s.uuid for s in client.services]}")
                return False

            tx_char = svc.get_characteristic(target_tx) or next(
                (c for c in svc.characteristics if "notify" in c.properties or "indicate" in c.properties),
                None,
            )
            rx_char = svc.get_characteristic(target_rx) or next(
                (c for c in svc.characteristics if "write" in c.properties),
                None,
            )

            print(f"[GATT] Service={svc.uuid}")
            for c in svc.characteristics:
                print(f"  - Char {c.uuid}  props={c.properties}")

            if tx_char is not None:
                try:
                    await client.start_notify(tx_char.uuid, on_notify)
                    print(f"[OK] 已訂閱 TX Notify：{tx_char.uuid}")
                except Exception as exc:
                    print(f"[ERR:TX] 訂閱 Notify 失敗：{type(exc).__name__}: {exc}")
                    print("  排錯：若為加密特徵值且報 AccessDenied / 0x05，請加上 --pair 或先在 Windows 藍牙設定完成配對。")
            else:
                print("[WARN] 找不到支援 notify 的 TX Characteristic，略過訂閱。")

            if rx_char is not None:
                payload = b'{"ok":true}\n'
                try:
                    await client.write_gatt_char(rx_char.uuid, payload, response=True)
                    print(f"[OK] 已寫入 RX（response=True）：{rx_char.uuid} -> {payload!r}")
                except Exception as exc:
                    print(f"[ERR:RX] 寫入 RX 失敗：{type(exc).__name__}: {exc}")
                    print("  排錯：確認 LightBlue 的 RX Characteristic 有開啟 Write 屬性；加密錯誤請先完成配對。")
            else:
                print("[WARN] 找不到支援 write 的 RX Characteristic，略過寫入。")

            print(f"[WAIT] 等待 Notify {listen_seconds:.0f} 秒（可在 LightBlue 手動更新 TX 值測試推播）...")
            await asyncio.sleep(listen_seconds)

            if tx_char is not None:
                try:
                    await client.stop_notify(tx_char.uuid)
                except Exception:
                    pass
    except Exception as exc:
        print(f"[ERR] BLE GATT 連線或操作失敗：{type(exc).__name__}: {exc}")
        return False

    print("[DONE] GATT 測試結束。")
    return True


def main() -> int:
    _configure_console_encoding()
    parser = argparse.ArgumentParser(description="AKeyboard iOS M0 verification tool (Windows bleak + SendInput)")
    parser.add_argument("--sendinput", action="store_true", help="只執行 Win32 SendInput Unicode 測試")
    parser.add_argument("--scan", action="store_true", help="只執行 bleak BLE 掃描測試")
    parser.add_argument("--gatt", action="store_true", help="對測 iPhone 17 LightBlue Virtual Peripheral（需搭配 Service UUID）")
    parser.add_argument("--pair", action="store_true", help="搭配 --gatt 使用，主動呼叫 client.pair()")
    parser.add_argument("--uuid", default=DEFAULT_SERVICE_UUID, help=f"目標 BLE Service UUID（預設：{DEFAULT_SERVICE_UUID}）")
    parser.add_argument("--tx-uuid", default=DEFAULT_TX_UUID, help=f"TX Notify Characteristic UUID（預設：{DEFAULT_TX_UUID}）")
    parser.add_argument("--rx-uuid", default=DEFAULT_RX_UUID, help=f"RX Write Characteristic UUID（預設：{DEFAULT_RX_UUID}）")
    parser.add_argument("--timeout", type=float, default=8.0, help="掃描逾時秒數（預設：8.0）")
    parser.add_argument("--listen", type=float, default=15.0, help="GATT Notify 監聽秒數（預設：15.0）")
    args = parser.parse_args()

    run_default = not (args.sendinput or args.scan or args.gatt)
    ok = True

    if run_default or args.sendinput:
        ok = run_sendinput_test() and ok
    if run_default or args.scan:
        ok = asyncio.run(run_scan_test(args.uuid, args.timeout)) and ok
    if args.gatt:
        ok = asyncio.run(
            run_gatt_test(args.uuid, args.tx_uuid, args.rx_uuid, args.timeout, args.pair, args.listen)
        ) and ok
    elif run_default:
        print("\n下一步：在 iPhone 17 裝 LightBlue 開啟 Virtual Peripheral 後，執行：")
        print("  python bridge/m0_verify.py --gatt --pair")

    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
