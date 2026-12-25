# Copyright 2026 Max97k
# SPDX-License-Identifier: Apache-2.0

"""Windows 10/11 BLE Central bridge for AKeyboard iOS (bleak + Win32 SendInput).

Connects to an iPhone running AKeyboard iOS (BLE Peripheral) strictly by Service UUID,
reassembles chunked UTF-8 JSON Lines (8 KiB max), injects Unicode text / Enter / Backspace
into the focused Windows window via Win32 SendInput, and writes ACKs back with response=True.
"""

from __future__ import annotations

import argparse
import asyncio
import ctypes
from ctypes import wintypes
import json
import re
import sys
from typing import Any

SERVICE_UUID = "8e7b3f21-4c6a-4d8e-9a1b-2c3d4e5f6a7b"
TX_UUID = "8e7b3f22-4c6a-4d8e-9a1b-2c3d4e5f6a7b"
RX_UUID = "8e7b3f23-4c6a-4d8e-9a1b-2c3d4e5f6a7b"

MAX_LINE_BYTES = 8192
BACKOFF_SECONDS = (1.0, 2.0, 5.0)
WINERROR_RO_E_CLOSED = -2147483629

ALLOWED_KEYS = frozenset({"ENTER", "BACKSPACE"})
_CONTROL_CHARS_RE = re.compile(r"[\r\n\t]+")

ERROR_HINTS: dict[str, str] = {
    "line_too_long": "單行訊息超過 8 KiB（8,192 bytes）仍無換行符，已清空緩衝並中斷重連。",
    "utf8": "位元組無法以 UTF-8 解碼，請檢查發送端分片邏輯。",
    "bad_json": "無法解析 JSON，請檢查訊息是否截斷或損壞。",
    "bad_payload": "JSON 根物件必須為 dict（{\"type\": ...}）。",
    "unknown_type": "不支援的指令 type，僅支援 text 與 key。",
    "bad_value": "type=text 時 value 必須為字串。",
    "bad_key": "type=key 僅支援 ENTER 與 BACKSPACE。",
    "no_focus": "偵測不到前景焦點視窗，請點擊目標視窗後重送。",
    "uipi": "SendInput 回傳 0：目標視窗可能為系統管理員權限（UIPI 阻擋）或遭安全軟體攔截。請改點一般視窗或以管理員身分啟動 bridge。",
    "send_failed": "SendInput 注入事件數與預期不符，請檢查 GetLastError() 並重試。",
}

INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_UNICODE = 0x0004
VK_BACK = 0x08
VK_RETURN = 0x0D
MAPVK_VK_TO_VSC = 0
ULONG_PTR = ctypes.c_size_t


class LineTooLongError(Exception):
    """Raised when incoming bytes exceed max_bytes without a newline terminator."""


class LineAssembler:
    """Byte-level newline-delimited frame accumulator."""

    def __init__(self, max_bytes: int = MAX_LINE_BYTES) -> None:
        self.max_bytes = max_bytes
        self._buffer = bytearray()

    def feed(self, chunk: bytes | bytearray) -> list[bytes]:
        if not chunk:
            return []
        self._buffer.extend(chunk)
        lines: list[bytes] = []
        while True:
            nl_index = self._buffer.find(b"\n")
            if nl_index == -1:
                if len(self._buffer) > self.max_bytes:
                    self._buffer.clear()
                    raise LineTooLongError(f"Line exceeded {self.max_bytes} bytes without newline")
                break
            line = bytes(self._buffer[:nl_index])
            del self._buffer[: nl_index + 1]
            if len(line) > self.max_bytes:
                self._buffer.clear()
                raise LineTooLongError(f"Line exceeded {self.max_bytes} bytes")
            lines.append(line)
        return lines

    def clear(self) -> None:
        self._buffer.clear()


def sanitize_text_value(text: str) -> str:
    """Replace raw CR/LF/TAB runs with a single space to avoid accidental Enter in terminals."""
    return _CONTROL_CHARS_RE.sub(" ", text)


def parse_command_line(raw_line: bytes) -> tuple[dict[str, str] | None, str | None]:
    """Validate a single line in fixed SPEC §4.2 order:
    utf8 -> bad_json -> bad_payload -> unknown_type -> bad_value / bad_key.
    """
    try:
        decoded = raw_line.decode("utf-8")
    except UnicodeDecodeError:
        return None, "utf8"

    try:
        payload: Any = json.loads(decoded)
    except json.JSONDecodeError:
        return None, "bad_json"

    if not isinstance(payload, dict):
        return None, "bad_payload"

    msg_type = payload.get("type")
    if msg_type == "text":
        value = payload.get("value")
        if not isinstance(value, str):
            return None, "bad_value"
        return {"type": "text", "value": sanitize_text_value(value)}, None

    if msg_type == "key":
        key = payload.get("key")
        if not isinstance(key, str) or key not in ALLOWED_KEYS:
            return None, "bad_key"
        return {"type": "key", "key": key}, None

    return None, "unknown_type"


def encode_ack(ok: bool, err: str | None = None) -> bytes:
    """Encode a compact UTF-8 JSON Line ACK payload."""
    body: dict[str, Any] = {"ok": bool(ok)}
    if not ok and err is not None:
        body["err"] = err
    return (json.dumps(body, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")


def is_transient_ble_error(exc: BaseException) -> bool:
    """Identify transient Windows WinRT / BLE disconnect errors suitable for retry."""
    winerror = getattr(exc, "winerror", None)
    if winerror == WINERROR_RO_E_CLOSED:
        return True
    text = f"{type(exc).__name__}: {exc}".lower()
    if str(WINERROR_RO_E_CLOSED) in text or "object has been closed" in text:
        return True
    return isinstance(exc, (TimeoutError, asyncio.TimeoutError, ConnectionError))


def is_auth_or_bond_error(exc: BaseException) -> bool:
    text = f"{type(exc).__name__}: {exc}".lower()
    return any(
        token in text
        for token in (
            "accessdenied",
            "access is denied",
            "insufficientauthentication",
            "insufficient encryption",
            "0x05",
            "authentication",
        )
    )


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
    _user32.MapVirtualKeyW.argtypes = [wintypes.UINT, wintypes.UINT]
    _user32.MapVirtualKeyW.restype = wintypes.UINT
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


def _send_inputs(inputs: list[INPUT]) -> tuple[str | None, int]:
    if sys.platform != "win32" or _user32 is None:
        return "send_failed", 0
    if not inputs:
        return None, 0
    hwnd = _user32.GetForegroundWindow()
    if not hwnd:
        return "no_focus", 0
    arr = (INPUT * len(inputs))(*inputs)
    ctypes.set_last_error(0)
    sent = _user32.SendInput(len(inputs), arr, ctypes.sizeof(INPUT))
    last_err = ctypes.get_last_error()
    if sent == 0:
        return "uipi", last_err
    if sent != len(inputs):
        return "send_failed", last_err
    return None, 0


def inject_text(text: str) -> tuple[str | None, int]:
    """Inject Unicode text via UTF-16LE code units (supports emoji & CJK Ext B surrogate pairs)."""
    if not text:
        return None, 0
    encoded = text.encode("utf-16-le")
    inputs: list[INPUT] = []
    for i in range(0, len(encoded), 2):
        code_unit = int.from_bytes(encoded[i : i + 2], "little")
        for flags in (KEYEVENTF_UNICODE, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP):
            ki = KEYBDINPUT(wVk=0, wScan=code_unit, dwFlags=flags, time=0, dwExtraInfo=0)
            inputs.append(INPUT(type=INPUT_KEYBOARD, union=_INPUT_UNION(ki=ki)))
    return _send_inputs(inputs)


def inject_key(key: str) -> tuple[str | None, int]:
    """Inject ENTER or BACKSPACE virtual key event."""
    if sys.platform != "win32" or _user32 is None:
        return "send_failed", 0
    vk = VK_RETURN if key == "ENTER" else VK_BACK if key == "BACKSPACE" else 0
    if vk == 0:
        return "bad_key", 0
    scan = _user32.MapVirtualKeyW(vk, MAPVK_VK_TO_VSC)
    inputs = [
        INPUT(type=INPUT_KEYBOARD, union=_INPUT_UNION(ki=KEYBDINPUT(vk, scan, 0, 0, 0))),
        INPUT(type=INPUT_KEYBOARD, union=_INPUT_UNION(ki=KEYBDINPUT(vk, scan, KEYEVENTF_KEYUP, 0, 0))),
    ]
    return _send_inputs(inputs)


def _log_err(code: str, detail: str = "") -> None:
    hint = ERROR_HINTS.get(code, "")
    suffix = f" ({detail})" if detail else ""
    print(f"[ERR:{code}]{suffix} {hint}")


async def _run_session(
    device: Any,
    timeout: float,
    do_pair: bool,
    verbose: bool,
) -> None:
    from bleak import BleakClient

    assembler = LineAssembler(MAX_LINE_BYTES)
    rx_queue: asyncio.Queue[bytes | None] = asyncio.Queue()
    disconnected_event = asyncio.Event()
    write_lock = asyncio.Lock()

    def on_disconnect(_client: Any) -> None:
        print("[DISC] iPhone 已斷線。")
        assembler.clear()
        disconnected_event.set()
        rx_queue.put_nowait(None)

    def on_notify(_sender: Any, data: bytearray) -> None:
        # Keep callback lightweight: never call blocking Win32 SendInput here.
        rx_queue.put_nowait(bytes(data))

    async with BleakClient(device, disconnected_callback=on_disconnect, timeout=timeout) as client:
        mtu = getattr(client, "mtu_size", "N/A")
        print(f"[CONN] 已連線：{device.name or '(未命名)'} | mtu_size={mtu}")
        assembler.clear()

        if do_pair:
            print("[PAIR] 嘗試執行 client.pair()...")
            try:
                await client.pair()
                print("[PAIR] 配對完成（或系統已信任此裝置）。")
            except NotImplementedError:
                print("[WARN] 目前後端不支援程式觸發 pair()，將於存取加密特徵值時由系統處理。")
            except Exception as exc:
                print(f"[ERR:PAIR] {type(exc).__name__}: {exc}")
                if is_auth_or_bond_error(exc):
                    print("  排錯：若配對快取不一致，請於 Windows 與 iPhone 雙方「忘記此裝置」後重新連線。")

        async def send_ack(ok: bool, err: str | None = None) -> None:
            ack_bytes = encode_ack(ok, err)
            async with write_lock:
                try:
                    await client.write_gatt_char(RX_UUID, ack_bytes, response=True)
                    status = "ok" if ok else f"err={err}"
                    print(f"[ACK] {status}")
                except Exception as exc:
                    print(f"[ERR:ACK] {type(exc).__name__}: {exc}")
                    if is_auth_or_bond_error(exc):
                        print("  排錯：加密特徵值寫入被拒，請嘗試加上 --pair 或雙端移除裝置後重新配對。")

        try:
            await client.start_notify(TX_UUID, on_notify)
            print(f"[READY] 已訂閱 TX Notify，等待指令中...（提醒：目標視窗請切換為英文輸入法 ENG）")
        except Exception as exc:
            print(f"[ERR:TX] 訂閱 Notify 失敗：{type(exc).__name__}: {exc}")
            if is_auth_or_bond_error(exc):
                print("  排錯：請加上 --pair 重新執行，或於 Windows 與 iPhone 雙方移除舊配對後重配。")
            raise

        try:
            while not disconnected_event.is_set():
                chunk = await rx_queue.get()
                if chunk is None:
                    break
                try:
                    lines = assembler.feed(chunk)
                except LineTooLongError:
                    _log_err("line_too_long")
                    await send_ack(False, "line_too_long")
                    assembler.clear()
                    await client.disconnect()
                    break

                for raw_line in lines:
                    cmd, err = parse_command_line(raw_line)
                    if err is not None or cmd is None:
                        _log_err(err or "bad_payload")
                        await send_ack(False, err or "bad_payload")
                        continue

                    if cmd["type"] == "text":
                        text = cmd["value"]
                        if verbose:
                            print(f"[RX] text len={len(text)} value={text!r}")
                        else:
                            print(f"[RX] text len={len(text)}")
                        inject_err, last_err = await asyncio.to_thread(inject_text, text)
                    else:
                        key = cmd["key"]
                        print(f"[RX] key={key}")
                        inject_err, last_err = await asyncio.to_thread(inject_key, key)

                    if inject_err is not None:
                        detail = f"GetLastError={last_err}" if last_err else ""
                        _log_err(inject_err, detail)
                        await send_ack(False, inject_err)
                    else:
                        print("[TYPE_OK] 已注入前景視窗")
                        await send_ack(True)
        finally:
            assembler.clear()
            if client.is_connected:
                try:
                    await client.stop_notify(TX_UUID)
                except Exception:
                    pass


async def run_bridge_loop(timeout: float, do_pair: bool, verbose: bool) -> None:
    try:
        from bleak import BleakScanner
    except ImportError:
        print("[ERR] 尚未安裝 bleak。請先執行：pip install -r bridge/requirements.txt")
        raise SystemExit(1)

    target_svc = SERVICE_UUID.lower()
    backoff_index = 0
    print(f"[START] AKeyboard BLE Bridge（Service={SERVICE_UUID}, max_line={MAX_LINE_BYTES}B, verbose={verbose}）")
    print("[INFO] 按 Ctrl+C 結束。")

    while True:
        print(f"[SCAN] 僅依 Service UUID 掃描 iPhone 17（逾時 {timeout:.1f} 秒）...")
        try:
            device = await BleakScanner.find_device_by_filter(
                lambda _d, adv: target_svc in [u.lower() for u in (adv.service_uuids or [])],
                timeout=timeout,
            )
        except Exception as exc:
            delay = BACKOFF_SECONDS[min(backoff_index, len(BACKOFF_SECONDS) - 1)]
            backoff_index += 1
            print(f"[ERR:SCAN] {type(exc).__name__}: {exc}")
            print("  排錯：確認 Windows 藍牙已開啟且未被公司 GPO 封鎖。")
            print(f"[RETRY] {delay:.0f} 秒後重試...")
            await asyncio.sleep(delay)
            continue

        if device is None:
            print("[RETRY] 尚未發現 iPhone，請確認 App 在前景並顯示「廣播中」。1 秒後繼續掃描...")
            await asyncio.sleep(1.0)
            continue

        print(f"[FOUND] 找到裝置：{device.name or '(未命名)'}")
        try:
            await _run_session(device, timeout=15.0, do_pair=do_pair, verbose=verbose)
            backoff_index = 0
        except Exception as exc:
            delay = BACKOFF_SECONDS[min(backoff_index, len(BACKOFF_SECONDS) - 1)]
            backoff_index += 1
            if is_transient_ble_error(exc):
                print(f"[RETRY] 偵測到暫態 WinRT/BLE 錯誤（{type(exc).__name__}: {exc}），{delay:.0f} 秒後自動重連...")
            else:
                print(f"[ERR:CONN] {type(exc).__name__}: {exc}")
                if is_auth_or_bond_error(exc):
                    print("  排錯：加密配對失敗或快取不一致，請於 Windows 與 iPhone 雙方移除配對後重試。")
                print(f"[RETRY] {delay:.0f} 秒後重新掃描...")
            await asyncio.sleep(delay)
            continue

        delay = BACKOFF_SECONDS[0]
        print(f"[RETRY] {delay:.0f} 秒後重新掃描...")
        await asyncio.sleep(delay)


def main() -> int:
    _configure_console_encoding()
    parser = argparse.ArgumentParser(description="AKeyboard iOS Windows BLE Central Bridge")
    parser.add_argument("--pair", action="store_true", help="連線後主動呼叫 client.pair()")
    parser.add_argument("--verbose", action="store_true", help="印出接收的文字明文（預設僅印字元數）")
    parser.add_argument("--timeout", type=float, default=8.0, help="單次掃描逾時秒數（預設：8.0）")
    args = parser.parse_args()

    try:
        asyncio.run(run_bridge_loop(timeout=args.timeout, do_pair=args.pair, verbose=args.verbose))
    except KeyboardInterrupt:
        print("\n[EXIT] 已手動停止 bridge。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
