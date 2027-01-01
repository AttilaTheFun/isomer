package import IsomerSwiftUI

#if canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#elseif canImport(WASILibc)
import WASILibc
#elseif canImport(Darwin)
import Darwin
#endif

/// An SVG path's data as lines, its curves in steps small enough for a
/// symbol: every command SVG has.
package enum SVGPath {
    package static func lines(_ data: some StringProtocol) -> [SymbolOutline.Line] {
        var reader = Reader(Array(data.utf8))
        var lines: [SymbolOutline.Line] = []
        var points: [SymbolOutline.Point] = []
        var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0
        // The last curve's control point, which S and T mirror.
        var controlX = 0.0, controlY = 0.0
        var last: UInt8 = 0

        func finish(closed: Bool) {
            if !points.isEmpty { lines.append(.init(points: points, closed: closed)) }
            points = []
        }
        func line(to nextX: Double, _ nextY: Double) {
            if points.isEmpty { points = [.init(x: x, y: y)] }
            x = nextX; y = nextY
            points.append(.init(x: x, y: y))
        }
        func curve(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ ex: Double, _ ey: Double) {
            let (sx, sy) = (x, y)
            let length = hypot(ax - sx, ay - sy) + hypot(bx - ax, by - ay) + hypot(ex - bx, ey - by)
            let steps = max(4, min(32, Int((length * 2).rounded(.up))))
            for i in 1...steps {
                let t = Double(i) / Double(steps), u = 1 - t
                let (p, q, r, s) = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
                line(to: p * sx + q * ax + r * bx + s * ex, p * sy + q * ay + r * by + s * ey)
            }
        }
        /// The arc's centre from its ends, as SVG's implementation notes do (B.2.4).
        func arc(_ givenX: Double, _ givenY: Double, turned degrees: Double, large: Bool, sweep: Bool, to ex: Double, _ ey: Double) {
            let (sx, sy) = (x, y)
            var rx = abs(givenX), ry = abs(givenY)
            guard sx != ex || sy != ey else { return }
            guard rx > 0, ry > 0 else { return line(to: ex, ey) }
            let angle = degrees * .pi / 180, cosine = cos(angle), sine = sin(angle)
            let dx = (sx - ex) / 2, dy = (sy - ey) / 2
            let px = cosine * dx + sine * dy, py = cosine * dy - sine * dx
            let over = px * px / (rx * rx) + py * py / (ry * ry)
            if over > 1 { rx *= over.squareRoot(); ry *= over.squareRoot() }
            let below = rx * rx * py * py + ry * ry * px * px
            var factor = max(0, (rx * rx * ry * ry - below) / below).squareRoot()
            if large == sweep { factor = -factor }
            let qx = factor * rx * py / ry, qy = -factor * ry * px / rx
            let cx = cosine * qx - sine * qy + (sx + ex) / 2, cy = sine * qx + cosine * qy + (sy + ey) / 2
            let from = atan2((py - qy) / ry, (px - qx) / rx)
            var turn = atan2((-py - qy) / ry, (-px - qx) / rx) - from
            if sweep, turn < 0 { turn += 2 * .pi }
            if !sweep, turn > 0 { turn -= 2 * .pi }
            let steps = max(2, Int((abs(turn) * max(max(rx, ry), 2) * 2).rounded(.up)))
            for i in 1..<steps {
                let t = from + turn * Double(i) / Double(steps)
                line(to: cx + cosine * rx * cos(t) - sine * ry * sin(t), cy + sine * rx * cos(t) + cosine * ry * sin(t))
            }
            line(to: ex, ey)
        }

        while let command = reader.command(after: last) {
            let relative = command >= UInt8(ascii: "a")
            let kind = relative ? command - 32 : command
            let (ox, oy) = relative ? (x, y) : (0, 0)
            let before = last == 0 ? 0 : (last >= UInt8(ascii: "a") ? last - 32 : last)
            last = command
            switch kind {
            case UInt8(ascii: "Z"):
                finish(closed: true)
                x = startX; y = startY
                continue
            case UInt8(ascii: "M"):
                guard let nx = reader.number(), let ny = reader.number() else { break }
                finish(closed: false)
                x = ox + nx; y = oy + ny; startX = x; startY = y
                // More pairs after a move are lines.
                last = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
                continue
            case UInt8(ascii: "L"):
                guard let nx = reader.number(), let ny = reader.number() else { break }
                line(to: ox + nx, oy + ny)
                continue
            case UInt8(ascii: "H"):
                guard let nx = reader.number() else { break }
                line(to: ox + nx, y)
                continue
            case UInt8(ascii: "V"):
                guard let ny = reader.number() else { break }
                line(to: x, oy + ny)
                continue
            case UInt8(ascii: "C"), UInt8(ascii: "S"):
                var ax = x, ay = y
                if kind == UInt8(ascii: "C") {
                    guard let nx = reader.number(), let ny = reader.number() else { break }
                    ax = ox + nx; ay = oy + ny
                } else if before == UInt8(ascii: "C") || before == UInt8(ascii: "S") {
                    ax = 2 * x - controlX; ay = 2 * y - controlY
                }
                guard let bx = reader.number(), let by = reader.number(),
                      let ex = reader.number(), let ey = reader.number() else { break }
                controlX = ox + bx; controlY = oy + by
                curve(ax, ay, controlX, controlY, ox + ex, oy + ey)
                continue
            case UInt8(ascii: "Q"), UInt8(ascii: "T"):
                if kind == UInt8(ascii: "Q") {
                    guard let nx = reader.number(), let ny = reader.number() else { break }
                    controlX = ox + nx; controlY = oy + ny
                } else if before == UInt8(ascii: "Q") || before == UInt8(ascii: "T") {
                    controlX = 2 * x - controlX; controlY = 2 * y - controlY
                } else {
                    controlX = x; controlY = y
                }
                guard let nx = reader.number(), let ny = reader.number() else { break }
                let ex = ox + nx, ey = oy + ny
                curve(x + 2 * (controlX - x) / 3, y + 2 * (controlY - y) / 3,
                      ex + 2 * (controlX - ex) / 3, ey + 2 * (controlY - ey) / 3, ex, ey)
                continue
            case UInt8(ascii: "A"):
                guard let rx = reader.number(), let ry = reader.number(), let turned = reader.number(),
                      let large = reader.flag(), let sweep = reader.flag(),
                      let nx = reader.number(), let ny = reader.number() else { break }
                arc(rx, ry, turned: turned, large: large, sweep: sweep, to: ox + nx, oy + ny)
                continue
            default: break
            }
            // Not a path: what was read of it, as a browser shows it.
            break
        }
        finish(closed: false)
        return lines
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        private mutating func skipSpace() {
            while at < bytes.count, bytes[at] <= 32 || bytes[at] == UInt8(ascii: ",") { at += 1 }
        }

        /// The next command, or the last one again when numbers follow it.
        mutating func command(after last: UInt8) -> UInt8? {
            skipSpace()
            guard at < bytes.count else { return nil }
            let byte = bytes[at]
            if (byte | 32) >= UInt8(ascii: "a"), (byte | 32) <= UInt8(ascii: "z") { at += 1; return byte }
            return last == 0 || last | 32 == UInt8(ascii: "z") ? nil : last
        }

        /// An arc's flag: one digit, with or without a space after it.
        mutating func flag() -> Bool? {
            skipSpace()
            guard at < bytes.count, bytes[at] == UInt8(ascii: "0") || bytes[at] == UInt8(ascii: "1") else { return nil }
            at += 1
            return bytes[at - 1] == UInt8(ascii: "1")
        }

        mutating func number() -> Double? {
            skipSpace()
            let start = at
            var dot = false, digits = false
            if at < bytes.count, bytes[at] == UInt8(ascii: "-") || bytes[at] == UInt8(ascii: "+") { at += 1 }
            while at < bytes.count {
                let byte = bytes[at]
                if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") { digits = true }
                else if byte == UInt8(ascii: "."), !dot { dot = true }
                else if byte | 32 == UInt8(ascii: "e"), digits {
                    at += 1
                    if at < bytes.count, bytes[at] == UInt8(ascii: "-") || bytes[at] == UInt8(ascii: "+") { at += 1 }
                    dot = true
                    continue
                } else { break }
                at += 1
            }
            guard digits else { return nil }
            return Double(String(decoding: bytes[start..<at], as: UTF8.self))
        }
    }
}
