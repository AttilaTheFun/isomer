// The outline of SwiftUI's continuous rounded corners
// (`RoundedCornerStyle.continuous`).
//
// This file alone is adapted from OpenPeach (github.com/Indosaram/openpeach,
// packages/core/src/skia-renderer.ts at 3706567), which measured the shape,
// and is under its license; the rest of Isomer is under Isomer's (LICENSE).
//
// MIT License
//
// Copyright (c) 2026 OpenPeach Contributors
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import CoreGraphics

/// A rounded rect whose corners ease into its sides, as Apple's
/// `RoundedRectangle(cornerRadius:)` and `Capsule()` draw it.
///
/// A corner is three cubic curves, alike on either side of its diagonal. It
/// reaches 1.53 radii along a side, or half the side if that is shorter, so
/// two corners never overlap; the shorter it reaches, the nearer to a
/// circle's its ends are.
enum ContinuousCorners {
    // In radii, from the corner's point. Core Animation keeps them as
    // `Float`s, and so the path's numbers are Apple's to the last digits.
    /// How far along a side a corner reaches, where there is room.
    private static let reach = CGFloat(Float(1.528665))
    /// The two control points on the side, for a corner that reaches so far…
    private static let long = (CGFloat(Float(1.08849)), CGFloat(Float(0.868407)))
    /// …and for one that reaches a radius, as a capsule's do.
    private static let short = (CGFloat(Float(0.96)), CGFloat(Float(0.82)))
    /// Where the middle curve starts, and its first control point: along the
    /// one side, and along the other.
    private static let middle = (CGFloat(Float(0.631494)), CGFloat(Float(0.0749114)))
    private static let control = (CGFloat(Float(0.372824)), CGFloat(Float(0.16906)))

    /// The outline, from the middle of the right side, clockwise.
    static func path(in rect: CGRect, radius: CGFloat) -> [Path.Element] {
        let radius = min(radius, min(rect.width, rect.height) / 2)
        guard radius > 0 else {
            return [.move(to: CGPoint(x: rect.minX, y: rect.minY)), .line(to: CGPoint(x: rect.maxX, y: rect.minY)),
                    .line(to: CGPoint(x: rect.maxX, y: rect.maxY)), .line(to: CGPoint(x: rect.minX, y: rect.maxY)),
                    .closeSubpath]
        }
        /// Where a corner starts on a side of `length`, and its two control
        /// points there.
        func side(_ length: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
            let end = min(reach * radius, length / 2) / radius
            let t = (end - 1) / (reach - 1)
            return (end, short.0 + t * (long.0 - short.0), short.1 + t * (long.1 - short.1))
        }
        let across = side(rect.width), down = side(rect.height)
        var path: [Path.Element] = [.move(to: CGPoint(x: rect.maxX, y: rect.midY))]
        // Each corner: its point, the way the outline comes to it, the way
        // it leaves, and the sides it comes and leaves along.
        func corner(_ x: CGFloat, _ y: CGFloat, from: (CGFloat, CGFloat), to: (CGFloat, CGFloat),
                    _ a: (CGFloat, CGFloat, CGFloat), _ b: (CGFloat, CGFloat, CGFloat)) {
            /// `back` radii before the corner's point and `on` after it.
            func at(_ back: CGFloat, _ on: CGFloat) -> CGPoint {
                CGPoint(x: x + (on * to.0 - back * from.0) * radius, y: y + (on * to.1 - back * from.1) * radius)
            }
            path.append(.line(to: at(a.0, 0)))
            path.append(.curve(to: at(middle.0, middle.1), control1: at(a.1, 0), control2: at(a.2, 0)))
            path.append(.curve(to: at(middle.1, middle.0), control1: at(control.0, control.1), control2: at(control.1, control.0)))
            path.append(.curve(to: at(0, b.0), control1: at(0, b.2), control2: at(0, b.1)))
        }
        corner(rect.maxX, rect.maxY, from: (0, 1), to: (-1, 0), down, across)
        corner(rect.minX, rect.maxY, from: (-1, 0), to: (0, -1), across, down)
        corner(rect.minX, rect.minY, from: (0, -1), to: (1, 0), down, across)
        corner(rect.maxX, rect.minY, from: (1, 0), to: (0, 1), across, down)
        path.append(.closeSubpath)
        return path
    }
}
