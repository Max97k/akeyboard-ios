// Copyright 2026 Max97k
// SPDX-License-Identifier: Apache-2.0

import Foundation

public enum BridgeUUIDs {
    public static let service = "8e7b3f21-4c6a-4d8e-9a1b-2c3d4e5f6a7b"
    public static let tx = "8e7b3f22-4c6a-4d8e-9a1b-2c3d4e5f6a7b"
    public static let rx = "8e7b3f23-4c6a-4d8e-9a1b-2c3d4e5f6a7b"
}

public enum BridgeKey: String, Codable, Sendable, Equatable {
    case enter = "ENTER"
    case backspace = "BACKSPACE"
}

public struct BridgeCommand: Codable, Sendable, Equatable {
    public let type: String
    public let value: String?
    public let key: String?

    public static func text(_ value: String) -> BridgeCommand {
        BridgeCommand(type: "text", value: value, key: nil)
    }

    public static func key(_ key: BridgeKey) -> BridgeCommand {
        BridgeCommand(type: "key", value: nil, key: key.rawValue)
    }

    public var summary: String {
        switch type {
        case "text":
            return "text(len=\(value?.count ?? 0))"
        case "key":
            return "key(\(key ?? "?"))"
        default:
            return type
        }
    }

    public func encodeLine(maxBytes: Int = BridgeProtocolConstants.maxLineBytes) throws -> Data {
        let encoder = JSONEncoder()
        var data = try encoder.encode(self)
        data.append(0x0A) // '\n'
        guard data.count <= maxBytes else {
            throw BridgeProtocolError.lineTooLong(byteCount: data.count, limit: maxBytes)
        }
        return data
    }
}

public struct BridgeResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let err: String?

    public static func decodeLine(_ data: Data) -> Result<BridgeResponse, BridgeProtocolError> {
        do {
            let decoded = try JSONDecoder().decode(BridgeResponse.self, from: data)
            return .success(decoded)
        } catch {
            return .failure(.invalidJSON(error.localizedDescription))
        }
    }
}

public enum BridgeProtocolConstants {
    public static let maxLineBytes = 8192
    public static let minChunkBytes = 20
}

public enum BridgeProtocolError: Error, Equatable, Sendable {
    case lineTooLong(byteCount: Int, limit: Int)
    case invalidJSON(String)
}

public enum ByteChunker {
    public static func chunk(_ data: Data, maxChunkLength: Int) -> [Data] {
        guard !data.isEmpty else { return [] }
        let step = max(BridgeProtocolConstants.minChunkBytes, maxChunkLength)
        var chunks: [Data] = []
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = data.index(offset, offsetBy: step, limitedBy: data.endIndex) ?? data.endIndex
            chunks.append(Data(data[offset..<end]))
            offset = end
        }
        return chunks
    }
}

public struct LineBuffer: Sendable {
    public let maxBytes: Int
    private var storage = Data()

    public init(maxBytes: Int = BridgeProtocolConstants.maxLineBytes) {
        self.maxBytes = maxBytes
    }

    public mutating func feed(_ chunk: Data) throws -> [Data] {
        guard !chunk.isEmpty else { return [] }
        storage.append(chunk)
        var lines: [Data] = []
        while let newlineIndex = storage.firstIndex(of: 0x0A) {
            let line = Data(storage[storage.startIndex..<newlineIndex])
            storage.removeSubrange(storage.startIndex...newlineIndex)
            if line.count > maxBytes {
                storage.removeAll(keepingCapacity: false)
                throw BridgeProtocolError.lineTooLong(byteCount: line.count, limit: maxBytes)
            }
            lines.append(line)
        }
        if storage.count > maxBytes {
            let count = storage.count
            storage.removeAll(keepingCapacity: false)
            throw BridgeProtocolError.lineTooLong(byteCount: count, limit: maxBytes)
        }
        return lines
    }

    public mutating func clear() {
        storage.removeAll(keepingCapacity: false)
    }
}
