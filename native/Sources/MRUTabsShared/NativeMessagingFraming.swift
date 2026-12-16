import Foundation

public enum NativeMessagingError: Error, Equatable {
    case messageTooLarge(length: Int, maxBytes: Int)
}

/// Chrome Native Messaging framing: 4-byte native-endian uint32 length prefix + UTF-8 JSON bytes.
public enum NativeMessagingFraming {
    public static func encode(
        _ payload: Data,
        maxBytes: Int = MRUTabsConstants.maxHostToBrowserMessageBytes
    ) throws -> Data {
        if payload.count > maxBytes {
            throw NativeMessagingError.messageTooLarge(length: payload.count, maxBytes: maxBytes)
        }
        var length = UInt32(payload.count)
        var frame = Data(capacity: 4 + payload.count)
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }
}

/// Incremental decoder for Native Messaging frames supporting partial reads and coalesced frames.
public struct NativeMessagingDecoder {
    public let maxMessageBytes: Int
    private var buffer = Data()

    public init(maxMessageBytes: Int = MRUTabsConstants.maxBrowserToHostMessageBytes) {
        self.maxMessageBytes = maxMessageBytes
    }

    public mutating func append(_ chunk: Data) throws -> [Data] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        var messages: [Data] = []

        while buffer.count >= 4 {
            let length: UInt32 = buffer.withUnsafeBytes { raw in
                raw.loadUnaligned(as: UInt32.self)
            }
            let payloadLength = Int(length)
            if payloadLength > maxMessageBytes {
                buffer.removeAll(keepingCapacity: false)
                throw NativeMessagingError.messageTooLarge(length: payloadLength, maxBytes: maxMessageBytes)
            }

            let totalFrameLength = 4 + payloadLength
            guard buffer.count >= totalFrameLength else {
                break
            }

            let start = buffer.index(buffer.startIndex, offsetBy: 4)
            let end = buffer.index(start, offsetBy: payloadLength)
            let payload = Data(buffer[start..<end])
            buffer.removeSubrange(buffer.startIndex..<end)
            messages.append(payload)
        }

        return messages
    }
}
