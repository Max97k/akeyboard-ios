# Copyright 2026 Max97k
# SPDX-License-Identifier: Apache-2.0

import unittest

from akeyboard_ble_bridge import (
    MAX_LINE_BYTES,
    LineAssembler,
    LineTooLongError,
    encode_ack,
    is_transient_ble_error,
    parse_command_line,
    sanitize_text_value,
)


class LineAssemblerTests(unittest.TestCase):
    def test_splits_multibyte_utf8_across_chunks(self) -> None:
        raw = '{"type":"text","value":"你好世界 🚀"}\n'.encode("utf-8")
        assembler = LineAssembler()
        lines: list[bytes] = []
        # Split into 3-byte chunks so CJK (3B) and emoji (4B) break mid-codepoint.
        for i in range(0, len(raw), 3):
            lines.extend(assembler.feed(raw[i : i + 3]))
        self.assertEqual(len(lines), 1)
        cmd, err = parse_command_line(lines[0])
        self.assertIsNone(err)
        self.assertEqual(cmd, {"type": "text", "value": "你好世界 🚀"})

    def test_multiple_lines_in_single_chunk(self) -> None:
        assembler = LineAssembler()
        chunk = b'{"type":"key","key":"ENTER"}\n{"type":"key","key":"BACKSPACE"}\n'
        lines = assembler.feed(chunk)
        self.assertEqual(len(lines), 2)
        self.assertEqual(parse_command_line(lines[0])[0], {"type": "key", "key": "ENTER"})
        self.assertEqual(parse_command_line(lines[1])[0], {"type": "key", "key": "BACKSPACE"})

    def test_exact_limit_passes_and_over_limit_raises(self) -> None:
        assembler = LineAssembler(max_bytes=MAX_LINE_BYTES)
        exact = b"a" * MAX_LINE_BYTES + b"\n"
        self.assertEqual(assembler.feed(exact), [b"a" * MAX_LINE_BYTES])

        with self.assertRaises(LineTooLongError):
            assembler.feed(b"a" * (MAX_LINE_BYTES + 1))

    def test_clear_discards_partial_buffer(self) -> None:
        assembler = LineAssembler()
        self.assertEqual(assembler.feed(b'{"type":"text"'), [])
        assembler.clear()
        lines = assembler.feed(b'{"type":"key","key":"ENTER"}\n')
        self.assertEqual(parse_command_line(lines[0]), ({"type": "key", "key": "ENTER"}, None))


class ParseCommandLineTests(unittest.TestCase):
    def test_validation_order_utf8_first(self) -> None:
        self.assertEqual(parse_command_line(b"\xff\xfe"), (None, "utf8"))

    def test_bad_json(self) -> None:
        self.assertEqual(parse_command_line(b"{not-json"), (None, "bad_json"))

    def test_bad_payload(self) -> None:
        self.assertEqual(parse_command_line(b"[1,2,3]"), (None, "bad_payload"))
        self.assertEqual(parse_command_line(b'"hello"'), (None, "bad_payload"))

    def test_unknown_type(self) -> None:
        self.assertEqual(parse_command_line(b'{"type":"mouse"}'), (None, "unknown_type"))

    def test_bad_value(self) -> None:
        self.assertEqual(parse_command_line(b'{"type":"text","value":123}'), (None, "bad_value"))
        self.assertEqual(parse_command_line(b'{"type":"text"}'), (None, "bad_value"))

    def test_bad_key(self) -> None:
        self.assertEqual(parse_command_line(b'{"type":"key","key":"enter"}'), (None, "bad_key"))
        self.assertEqual(parse_command_line(b'{"type":"key","key":"TAB"}'), (None, "bad_key"))

    def test_sanitizes_control_chars_in_text(self) -> None:
        self.assertEqual(sanitize_text_value("line1\r\nline2\tend"), "line1 line2 end")
        cmd, err = parse_command_line(b'{"type":"text","value":"hi\\nthere\\t!"}')
        self.assertIsNone(err)
        self.assertEqual(cmd, {"type": "text", "value": "hi there !"})


class HelpersTests(unittest.TestCase):
    def test_encode_ack(self) -> None:
        self.assertEqual(encode_ack(True), b'{"ok":true}\n')
        self.assertEqual(encode_ack(False, "uipi"), b'{"ok":false,"err":"uipi"}\n')

    def test_detects_winrt_ro_e_closed(self) -> None:
        err = OSError("[WinError -2147483629] The object has been closed.")
        self.assertTrue(is_transient_ble_error(err))
        self.assertFalse(is_transient_ble_error(ValueError("bad argument")))


if __name__ == "__main__":
    unittest.main()
