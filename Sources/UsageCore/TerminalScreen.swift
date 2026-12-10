import Foundation

struct TerminalScreen {
    let width: Int
    let height: Int
    private var rows: [[Character]]
    private var row = 0
    private var column = 0
    private var saved = (0, 0)
    private var pending = [UInt8]()

    init(width: Int = 110, height: Int = 44) {
        self.width = width
        self.height = height
        rows = Array(repeating: Array(repeating: " ", count: width), count: height)
    }

    var text: String {
        rows.map { String($0).trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
    }

    mutating func feed(_ data: Data) {
        pending.append(contentsOf: data)
        var cursor = 0
        while cursor < pending.count {
            let byte = pending[cursor]
            switch byte {
            case 27:
                guard let end = escapeEnd(at: cursor) else {
                    pending.removeFirst(cursor)
                    if pending.count > 16_384 { pending.removeAll() }
                    return
                }
                handleEscape(Array(pending[(cursor + 1)...end]))
                cursor = end + 1
            case 13: column = 0; cursor += 1
            case 10: nextRow(); cursor += 1
            case 8: column = max(0, column - 1); cursor += 1
            case 9: column = min(width, (column / 8 + 1) * 8); cursor += 1
            case 0..<32, 127: cursor += 1
            default:
                let length: Int
                switch byte {
                case 0xC2...0xDF: length = 2
                case 0xE0...0xEF: length = 3
                case 0xF0...0xF4: length = 4
                default: length = 1
                }
                guard cursor + length <= pending.count else {
                    pending.removeFirst(cursor)
                    return
                }
                if length > 1, !pending[(cursor + 1)..<(cursor + length)].allSatisfy({ (0x80...0xBF).contains($0) }) {
                    cursor += 1
                    continue
                }
                for character in String(decoding: pending[cursor..<(cursor + length)], as: UTF8.self) {
                    if character.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .nonspacingMark || $0.value == 0x200D }) { continue }
                    if column >= width { column = 0; nextRow() }
                    rows[row][column] = character
                    column += 1
                }
                cursor += length
            }
        }
        pending.removeAll(keepingCapacity: true)
    }

    private func escapeEnd(at start: Int) -> Int? {
        guard start + 1 < pending.count else { return nil }
        switch pending[start + 1] {
        case 91:
            return pending.indices.dropFirst(start + 2).first { (0x40...0x7E).contains(pending[$0]) }
        case 93, 80, 95, 94:
            for index in pending.indices.dropFirst(start + 2) {
                if pending[index] == 7 { return index }
                if pending[index] == 27, index + 1 < pending.count, pending[index + 1] == 92 { return index + 1 }
            }
            return nil
        case 0x20...0x2F:
            return pending.indices.dropFirst(start + 2).first { (0x30...0x7E).contains(pending[$0]) }
        default: return start + 1
        }
    }

    private mutating func handleEscape(_ sequence: [UInt8]) {
        guard let command = sequence.last else { return }
        if sequence == [55] { saved = (row, column); return }
        if sequence == [56] { (row, column) = saved; return }
        guard sequence.first == 91, sequence.count >= 2 else { return }
        let arguments = String(decoding: sequence.dropFirst().dropLast(), as: UTF8.self)
        if arguments == "?1049", command == 104 || command == 108 { clear(); return }
        guard arguments.allSatisfy({ $0.isNumber || $0 == ";" }) else { return }
        let values = arguments.split(separator: ";", omittingEmptySubsequences: false).map { min(10_000, Int($0) ?? 0) }
        let encoded = values.first ?? 0
        let distance = max(1, encoded)
        switch Character(UnicodeScalar(command)) {
        case "A": row = max(0, row - distance)
        case "B", "e": row = min(height - 1, row + distance)
        case "C", "a": column = min(width - 1, column + distance)
        case "D": column = max(0, column - distance)
        case "E": row = min(height - 1, row + distance); column = 0
        case "F": row = max(0, row - distance); column = 0
        case "G", "`": column = min(width - 1, distance - 1)
        case "d": row = min(height - 1, distance - 1)
        case "H", "f":
            row = min(height - 1, distance - 1)
            column = min(width - 1, values.count > 1 ? max(0, values[1] - 1) : 0)
        case "J":
            switch encoded {
            case 0:
                erase(row, from: column, to: width)
                for index in (row + 1)..<height { erase(index, from: 0, to: width) }
            case 1:
                for index in 0..<row { erase(index, from: 0, to: width) }
                erase(row, from: 0, to: column + 1)
            case 2, 3:
                for index in 0..<height { erase(index, from: 0, to: width) }
            default: break
            }
        case "K":
            if encoded == 0 { erase(row, from: column, to: width) }
            if encoded == 1 { erase(row, from: 0, to: column + 1) }
            if encoded == 2 { erase(row, from: 0, to: width) }
        case "X": erase(row, from: column, to: column + distance)
        case "P":
            let start = min(column, width)
            let count = min(distance, width - start)
            rows[row].removeSubrange(start..<(start + count))
            rows[row].append(contentsOf: repeatElement(" ", count: count))
        case "s": saved = (row, column)
        case "u": (row, column) = saved
        default: break
        }
    }

    private mutating func nextRow() {
        if row + 1 < height {
            row += 1
        } else {
            rows.removeFirst()
            rows.append(Array(repeating: " ", count: width))
        }
    }

    private mutating func clear() {
        rows = Array(repeating: Array(repeating: " ", count: width), count: height)
        (row, column) = (0, 0)
    }

    private mutating func erase(_ row: Int, from start: Int, to end: Int) {
        for index in min(start, width)..<min(end, width) { rows[row][index] = " " }
    }
}
