import Foundation

/// Pulls the string values out of JSON while it is still being written, so a reply can be shown
/// as it streams in. Accepts any prefix of a JSON document; numbers, booleans and nulls are skipped.
struct JSONFieldStream: Sendable {
    struct Field: Equatable, Sendable {
        /// Position in `fields`
        let index: Int
        /// The property the value belongs to; for an item of an array, the array's property
        let key: String
        /// Serial number of the enclosing object (fields of one object share it)
        let object: Int
        var value = ""
        var isComplete = false
    }

    private enum Container: Sendable {
        case object(key: String?, expectingKey: Bool, serial: Int)
        case array(key: String?)
    }

    private(set) var fields: [Field] = []
    private var stack: [Container] = []
    private var objectCount = 0
    private var inString = false
    private var stringIsKey = false
    private var escaping = false
    private var unicodeHex: String?
    private var keyBuffer = ""

    mutating func feed(_ text: String) {
        for scalar in text.unicodeScalars { consume(scalar) }
    }

    // MARK: - Parsing

    /// The property a value at the current position belongs to
    private var currentKey: String? {
        switch stack.last {
        case .object(let key, _, _): return key
        case .array(let key): return key
        case nil: return nil
        }
    }

    private var currentObject: Int {
        for container in stack.reversed() {
            if case .object(_, _, let serial) = container { return serial }
        }
        return 0
    }

    private mutating func consume(_ c: Unicode.Scalar) {
        if inString { return consumeInString(c) }
        switch c {
        case "{":
            objectCount += 1
            stack.append(.object(key: nil, expectingKey: true, serial: objectCount))
        case "[":
            stack.append(.array(key: currentKey))
        case "}", "]":
            if !stack.isEmpty { stack.removeLast() }
        case ":":
            if case .object(let key, _, let serial) = stack.last {
                stack[stack.count - 1] = .object(key: key, expectingKey: false, serial: serial)
            }
        case ",":
            if case .object(let key, _, let serial) = stack.last {
                stack[stack.count - 1] = .object(key: key, expectingKey: true, serial: serial)
            }
        case "\"":
            inString = true
            if case .object(_, true, _) = stack.last {
                stringIsKey = true
                keyBuffer = ""
            } else {
                stringIsKey = false
                fields.append(Field(index: fields.count, key: currentKey ?? "", object: currentObject))
            }
        default:
            break
        }
    }

    private mutating func consumeInString(_ c: Unicode.Scalar) {
        if var hex = unicodeHex {
            hex.unicodeScalars.append(c)
            if hex.unicodeScalars.count == 4 {
                unicodeHex = nil
                // Lone surrogates (halves of an emoji) are dropped
                if let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) { append(scalar) }
            } else {
                unicodeHex = hex
            }
            return
        }
        if escaping {
            escaping = false
            switch c {
            case "n": append("\n")
            case "t": append("\t")
            case "u": unicodeHex = ""
            case "b", "f", "r": break
            default: append(c)
            }
            return
        }
        switch c {
        case "\\":
            escaping = true
        case "\"":
            inString = false
            if stringIsKey {
                if case .object(_, let expecting, let serial) = stack.last {
                    stack[stack.count - 1] = .object(key: keyBuffer, expectingKey: expecting, serial: serial)
                }
            } else if !fields.isEmpty {
                fields[fields.count - 1].isComplete = true
            }
        default:
            append(c)
        }
    }

    private mutating func append(_ c: Unicode.Scalar) {
        if stringIsKey {
            keyBuffer.unicodeScalars.append(c)
        } else if !fields.isEmpty {
            fields[fields.count - 1].value.unicodeScalars.append(c)
        }
    }
}
