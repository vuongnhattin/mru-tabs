import Foundation

public enum NDJSONError: Error, Equatable {
    case lineTooLarge(length: Int, maxBytes: Int)
}

/// Newline-delimited JSON framing for Unix socket IPC.
public enum NDJSONFraming {
    public static func encode(_ payload: Data) -> Data {
        var out = Data(capacity: payload.count + 1)
        out.append(payload)
        out.append(0x0A) // '\n'
        return out
    }
}

/// Incremental line-based NDJSON decoder supporting partial reads and multiple lines per chunk.
public struct NDJSONDecoder {
    public let maxLineBytes: Int
    private var buffer = Data()

    public init(maxLineBytes: Int = MRUTabsConstants.maxBrowserToHostMessageBytes) {
        self.maxLineBytes = maxLineBytes
    }

    public mutating func append(_ chunk: Data) throws -> [Data] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        var lines: [Data] = []
        let newline: UInt8 = 0x0A

        while let nlIndex = buffer.firstIndex(of: newline) {
            let lineLen = buffer.distance(from: buffer.startIndex, to: nlIndex)
            if lineLen > maxLineBytes {
                buffer.removeAll(keepingCapacity: false)
                throw NDJSONError.lineTooLarge(length: lineLen, maxBytes: maxLineBytes)
            }

            var line = Data(buffer[buffer.startIndex..<nlIndex])
            buffer.removeSubrange(buffer.startIndex...nlIndex)

            // Strip trailing '\r' if present
            if line.last == 0x0D {
                line.removeLast()
            }
            if !line.isEmpty {
                lines.append(line)
            }
        }

        if buffer.count > maxLineBytes {
            let len = buffer.count
            buffer.removeAll(keepingCapacity: false)
            throw NDJSONError.lineTooLarge(length: len, maxBytes: maxLineBytes)
        }

        return lines
    }
}
