/// The small subset of ASN.1 DER needed to build an RFC 3161 timestamp
/// request and to read the parts of a timestamp token this module checks.
///
/// This is encoding, not cryptography: it only lays out and reads bytes.
/// Hashes and signatures stay with swift-crypto, and checking the timestamp
/// authority's own signature on a token is left to OpenSSL (see
/// `TimestampToken`).
enum DER {
    static let integerTag: UInt8 = 0x02
    static let octetStringTag: UInt8 = 0x04
    static let nullTag: UInt8 = 0x05
    static let objectIdentifierTag: UInt8 = 0x06
    static let utf8StringTag: UInt8 = 0x0C
    static let generalizedTimeTag: UInt8 = 0x18
    static let sequenceTag: UInt8 = 0x30
    static let setTag: UInt8 = 0x31
    static let booleanTag: UInt8 = 0x01

    /// A context-specific, constructed tag: `[n]`.
    static func contextTag(_ number: UInt8) -> UInt8 {
        0xA0 | number
    }

    // MARK: - Writing

    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var remaining = count
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func element(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    static func sequence(_ elements: [[UInt8]]) -> [UInt8] {
        element(sequenceTag, elements.flatMap { $0 })
    }

    /// A non-negative INTEGER from big-endian magnitude bytes (a leading
    /// zero is added when the top bit is set, and extra ones dropped).
    static func unsignedInteger(_ magnitude: [UInt8]) -> [UInt8] {
        var bytes = Array(magnitude.drop { $0 == 0 })
        if bytes.isEmpty { bytes = [0] }
        if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0, at: 0) }
        return element(integerTag, bytes)
    }

    static func integer(_ value: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var remaining = value
        repeat {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        } while remaining > 0
        return unsignedInteger(bytes)
    }

    static func octetString(_ bytes: [UInt8]) -> [UInt8] {
        element(octetStringTag, bytes)
    }

    static func boolean(_ value: Bool) -> [UInt8] {
        element(booleanTag, [value ? 0xFF : 0x00])
    }

    static let null: [UInt8] = [nullTag, 0x00]

    /// An OBJECT IDENTIFIER from its dotted components.
    static func objectIdentifier(_ components: [UInt64]) -> [UInt8] {
        guard components.count >= 2 else { return element(objectIdentifierTag, []) }
        var bytes: [UInt8] = [UInt8(components[0] * 40 + components[1])]
        for component in components.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(component & 0x7F)]
            var remaining = component >> 7
            while remaining > 0 {
                chunk.insert(UInt8(remaining & 0x7F) | 0x80, at: 0)
                remaining >>= 7
            }
            bytes += chunk
        }
        return element(objectIdentifierTag, bytes)
    }

    // MARK: - Reading

    /// One decoded element: its tag, its content bytes, and its full
    /// encoding (tag, length, and content).
    struct Node: Equatable {
        let tag: UInt8
        let content: [UInt8]
        let encoded: [UInt8]

        /// The elements inside a constructed element (a SEQUENCE, SET, or `[n]`).
        func children() throws -> [Node] {
            var nodes: [Node] = []
            var rest = content[...]
            while !rest.isEmpty {
                let (node, remainder) = try DER.read(rest)
                nodes.append(node)
                rest = remainder
            }
            return nodes
        }

        /// The element's content as a non-negative integer, if it fits.
        var integerValue: Int? {
            guard tag == DER.integerTag, !content.isEmpty, content.count <= 8 else { return nil }
            if let first = content.first, first & 0x80 != 0 { return nil }
            return content.reduce(0) { ($0 << 8) | Int($1) }
        }
    }

    struct ParseError: Error, Equatable, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }

    /// The first element of `bytes`, and what follows it.
    static func read(_ bytes: ArraySlice<UInt8>) throws -> (Node, ArraySlice<UInt8>) {
        guard let tag = bytes.first else { throw ParseError(reason: "unexpected end of data") }
        var index = bytes.index(after: bytes.startIndex)
        guard index < bytes.endIndex else { throw ParseError(reason: "missing length") }
        let first = bytes[index]
        index = bytes.index(after: index)
        var length = 0
        if first & 0x80 == 0 {
            length = Int(first)
        } else {
            let count = Int(first & 0x7F)
            guard count > 0, count <= 4 else { throw ParseError(reason: "unsupported length encoding") }
            guard bytes.distance(from: index, to: bytes.endIndex) >= count else { throw ParseError(reason: "truncated length") }
            for _ in 0..<count {
                length = (length << 8) | Int(bytes[index])
                index = bytes.index(after: index)
            }
        }
        guard bytes.distance(from: index, to: bytes.endIndex) >= length else { throw ParseError(reason: "truncated element") }
        let end = bytes.index(index, offsetBy: length)
        let node = Node(tag: tag, content: Array(bytes[index..<end]), encoded: Array(bytes[bytes.startIndex..<end]))
        return (node, bytes[end...])
    }

    /// The single element that makes up `bytes`.
    static func parse(_ bytes: [UInt8]) throws -> Node {
        let (node, rest) = try read(bytes[...])
        guard rest.isEmpty else { throw ParseError(reason: "trailing bytes after the element") }
        return node
    }
}
