// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Combine
import Foundation

public enum DiagnosticCategory: String, Sendable {
    case ble = "BLE"
    case live = "LIVE"
    case audio = "AUDIO"
    case err = "ERR"
}

public struct DiagnosticEntry: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let category: DiagnosticCategory
    public let message: String

    public var formatted: String {
        "[\(DiagnosticEntry.formatter.string(from: timestamp))] [\(category.rawValue)] \(message)"
    }

    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()
}

@MainActor
public final class DiagnosticsStore: ObservableObject {
    public static let maxEntries = 200

    @Published public private(set) var entries: [DiagnosticEntry] = []

    public init() {}

    public func log(_ category: DiagnosticCategory, _ message: String, secret: String? = nil) {
        let scrubbed = Self.redact(message, secret: secret)
        entries.append(DiagnosticEntry(timestamp: Date(), category: category, message: scrubbed))
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }

    public func clear() {
        entries.removeAll()
    }

    public func exportText() -> String {
        entries.map(\.formatted).joined(separator: "\n")
    }

    public nonisolated static func redact(_ text: String, secret: String? = nil) -> String {
        var result = text
        if let secret, !secret.isEmpty {
            result = result.replacingOccurrences(of: secret, with: "REDACTED")
        }
        if let regex = try? NSRegularExpression(pattern: "([?&]key=)[^&\\s]+", options: [.caseInsensitive]) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "$1REDACTED")
        }
        return result
    }
}
