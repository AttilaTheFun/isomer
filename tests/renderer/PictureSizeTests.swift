// How large a picture is and where it is drawn, in each kind of place, against
// what SwiftUI answered on iOS 27.2 for the same views (a picture twice as wide
// as high, beside a word 16 by 20.33 points).
//
// The web's renderer and Android's lay the same views out themselves: given
// `--picture-pages <file>`, this writes each as they get it, a line each
// (place|mode|size|width|height|the picture's x y width height|its bytes in
// base64), for their tests (examples/isomer/tests/picture_sizes and
// android_gestures). More for theirs: "beyond", a colour instead of a picture;
// and for Android's "thin", a picture so narrow that filling a wide place makes
// it longer than a host may lay out.
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import IsomerSwiftUI

private enum Mode: String, CaseIterable { case plain, fit, fill, own }

private struct Place {
    var name: String
    var width: Double, height: Double
    /// The picture's x, y, width and height by mode (plain, fit, fill, own),
    /// for one 40 by 20; and, where it differs, for one 400 by 200.
    var small: [[Double]]
    var big: [Int: [Double]] = [:]
    /// The word's x and y by mode.
    var word: [[Double]]?
}

/// Frames that need more room than their place has, aligned in it at the
/// start, in the middle and at the end, and where SwiftUI has the one marked
/// "beyond" (iOS 27.2 and macOS 27.0.1). Whatever holds a frame of a size is
/// at least as large; where it lies is for the first frame of a size around it
/// (and a flexible frame, `maxWidth: .infinity`, is as large as what it holds).
private struct OverfullPlace {
    var name: String
    /// Along the height, in 40 by 60; else the width, in 160 by 30.
    var down = false
    var width: Double { name == "shapes" ? 370 : down ? 40 : 160 }
    var height: Double { name == "shapes" ? 82 : down ? 60 : 30 }
    var wanted: [[Double]]

    static func sides(_ down: Bool) -> [Alignment] { down ? [.top, .center, .bottom] : [.leading, .center, .trailing] }

    static func across(_ name: String, _ xs: [Double], y: Double = 10, width: Double = 80, height: Double = 10) -> OverfullPlace {
        OverfullPlace(name: name, wanted: xs.map { [$0, y, width, height] })
    }
    static func down(_ name: String, _ ys: [Double], x: Double = 15, width: Double = 10, height: Double = 40) -> OverfullPlace {
        OverfullPlace(name: name, down: true, wanted: ys.map { [x, $0, width, height] })
    }
    static let all = [
        across("row", [112, 96, 80]), across("wide", [0, -120, -240], width: 400),
        across("maxrow", [96, 96, 96]), across("maxwide", [-120, -120, -120], width: 400),
        across("zrow", [96, 96, 96]), across("overrow", [112, 96, 80]),
        across("stack", [-20, 70, 160], y: 3, width: 20, height: 5), across("stackrow", [92, 96, 100]),
        across("leadrow", [112, 112, 112], y: 13.5), across("padrow", [122, 96, 70]),
        across("inrow", [112, 95, 78]), across("backrow", [112, 96, 80]),
        across("shapes", [289, 289, 289], y: 19, width: 70, height: 44),
        // (A least width of its own, round what is sized by what is around it.)
        across("minreader", [0, -120, -240], width: 400), across("minfits", [0, -120, -240], width: 400),
        across("minposition", [0, -120, -240], width: 400), across("mingrid", [0, -120, -240], width: 400),
        down("column", [62, 41, 20]), down("tall", [0, -70, -140], height: 200),
        down("maxcolumn", [41, 41, 41]), down("maxtall", [-70, -70, -70], height: 200),
        down("zcolumn", [41, 41, 41]),
        down("besides", [-21, 20, 61], x: 11.5, width: 5, height: 20), down("besidescolumn", [41, 41, 41], x: 18.5),
    ]
}

private struct Overfull: View {
    let place: String, side: Alignment

    func row(_ marked: String = "beyond") -> some View {
        HStack(spacing: 12) {
            Color.blue.frame(width: 100, height: 10)
            one(80, 10, marked)
        }
    }
    func column(_ marked: String = "beyond") -> some View {
        VStack(spacing: 12) {
            Color.blue.frame(width: 10, height: 50)
            one(10, 40, marked)
        }
    }
    func one(_ width: Double, _ height: Double, _ marked: String = "beyond") -> some View {
        (marked == "beyond" ? Color.red : Color.green).frame(width: width, height: height).accessibilityIdentifier(marked)
    }

    func least(_ view: some View) -> some View {
        view.frame(height: 10).background(Color.red).accessibilityIdentifier("beyond").frame(width: 160, height: 30, alignment: side)
    }

    @ViewBuilder var body: some View { if OverfullPlace.all.first(where: { $0.name == place })!.down { down } else { across } }
    @ViewBuilder var across: some View {
        switch place {
        case "row": row().frame(width: 160, height: 30, alignment: side)
        case "wide": one(400, 10).frame(width: 160, height: 30, alignment: side)
        case "maxrow": row().frame(maxWidth: .infinity, alignment: side).frame(width: 160, height: 30)
        case "maxwide": one(400, 10).frame(maxWidth: .infinity, alignment: side).frame(width: 160, height: 30)
        case "zrow": ZStack(alignment: side) { Color.gray; row() }.frame(width: 160, height: 30)
        case "overrow": Color.gray.overlay(alignment: side) { row() }.frame(width: 160, height: 30)
        case "stack", "stackrow":
            VStack(alignment: side.horizontal, spacing: 2) {
                one(20, 5, place == "stack" ? "beyond" : "")
                row(place == "stack" ? "" : "beyond")
                one(200, 5, "")
            }.frame(width: 160, height: 30)
        case "leadrow":
            VStack(alignment: side.horizontal, spacing: 2) { one(20, 5, ""); row() }.frame(width: 160, height: 30, alignment: .leading)
        case "padrow": row().padding(10).frame(width: 160, height: 30, alignment: side)
        case "inrow": HStack(spacing: 2) { row(); Spacer(minLength: 0) }.frame(width: 160, height: 30, alignment: side)
        case "minreader": least(GeometryReader { _ in Color.clear }.frame(minWidth: 400))
        case "minfits": least(ViewThatFits { one(20, 10, "") }.frame(minWidth: 400))
        case "minposition": least(one(20, 10, "").position(x: 10, y: 5).frame(minWidth: 400))
        case "mingrid": least(Grid { GridRow { one(20, 10, "") } }.frame(minWidth: 400))
        case "shapes":
            HStack(spacing: 12) {
                ForEach(0..<3, id: \.self) { _ in one(50, 50, "") }
                one(80, 40, "")
                one(70, 44)
            }.padding(16).frame(width: 370, height: 82)
        default: row().background(Color.yellow).frame(width: 160, height: 30, alignment: side)
        }
    }
    @ViewBuilder var down: some View {
        switch place {
        case "column": column().frame(width: 40, height: 60, alignment: side)
        case "tall": one(10, 200).frame(width: 40, height: 60, alignment: side)
        case "maxcolumn": column().frame(maxHeight: .infinity, alignment: side).frame(width: 40, height: 60)
        case "maxtall": one(10, 200).frame(maxHeight: .infinity, alignment: side).frame(width: 40, height: 60)
        case "zcolumn": ZStack(alignment: side) { Color.gray; column() }.frame(width: 40, height: 60)
        default:
            HStack(alignment: side.vertical, spacing: 2) {
                one(5, 20, place == "besides" ? "beyond" : "")
                column(place == "besides" ? "" : "beyond")
            }.frame(width: 40, height: 60)
        }
    }
}

private let places = [
    Place(name: "zstack", width: 160, height: 160,
          small: [[0, 0, 160, 160], [0, 40, 160, 80], [-80, 0, 320, 160], [60, 70, 40, 20]], big: [3: [-120, -20, 400, 200]]),
    Place(name: "vstack", width: 160, height: 160,
          small: [[0, 28.3, 160, 131.7], [0, 54.2, 160, 80], [-51.7, 28.3, 263.3, 131.7], [60, 84.2, 40, 20]],
          big: [3: [-120, -5.8, 400, 200]], word: [[72, 0], [72, 25.8], [72, 0], [72, 55.8]]),
    Place(name: "hstack", width: 160, height: 100,
          small: [[24, 0, 136, 100], [24, 16, 136, 68], [-8, 0, 200, 100], [72, 40, 40, 20]],
          word: [[0, 39.8], [0, 39.8], [-32, 39.8], [48, 39.8]]),
    Place(name: "vscroll", width: 160, height: 160,
          small: [[0, 28.3, 160, 20], [0, 28.3, 160, 80], [0, 28.3, 160, 80], [60, 28.3, 40, 20]],
          big: [0: [0, 28.3, 160, 200], 3: [-120, 28.3, 400, 200]]),
    Place(name: "hscroll", width: 160, height: 100,
          small: [[24, 0, 40, 100], [24, 0, 200, 100], [24, 0, 200, 100], [24, 40, 40, 20]],
          big: [0: [24, 0, 400, 100], 3: [24, -50, 400, 200]]),
    Place(name: "width", width: 402, height: 700,
          small: [[151, 0, 100, 700], [151, 325, 100, 50], [-499, 0, 1400, 700], [181, 340, 40, 20]],
          big: [3: [1, 250, 400, 200]]),
    Place(name: "height", width: 402, height: 700,
          small: [[0, 320, 402, 60], [141, 320, 120, 60], [0, 249.5, 402, 201], [181, 340, 40, 20]],
          big: [3: [1, 250, 400, 200]]),
    Place(name: "maximum", width: 160, height: 160,
          small: [[20, 20, 120, 120], [20, 50, 120, 60], [-40, 20, 240, 120], [60, 70, 40, 20]], big: [3: [-120, -20, 400, 200]]),
    // (The other picture is plain: what the first leaves is its.)
    Place(name: "two", width: 160, height: 160,
          small: [[0, 28.3, 160, 61.8], [18.2, 28.3, 123.7, 61.8], [0, 28.3, 160, 80], [60, 28.3, 40, 20]],
          big: [3: [-120, -9.8, 400, 200]]),
    Place(name: "ideal", width: 160, height: 160,
          small: [[60, 70, 40, 20], [60, 70, 40, 20], [60, 70, 40, 20], [60, 70, 40, 20]],
          big: [0: [-120, -20, 400, 200], 1: [-120, -20, 400, 200], 2: [-120, -20, 400, 200], 3: [-120, -20, 400, 200]]),
    Place(name: "padding", width: 160, height: 160,
          small: [[10, 38.3, 140, 111.7], [10, 59.2, 140, 70], [-31.7, 38.3, 223.3, 111.7], [60, 84.2, 40, 20]],
          big: [3: [-120, -5.8, 400, 200]]),
]

@MainActor
func checkPictureSizes(_ mock: MockRenderer, writing file: String? = nil) {
    let runtime = Runtime.shared
    struct Shown: View {
        let mode: Mode, picture: String
        @ViewBuilder var body: some View {
            switch mode {
            case .plain: Image(picture).resizable()
            case .fit: Image(picture).resizable().scaledToFit()
            case .fill: Image(picture).resizable().scaledToFill()
            case .own: Image(picture)
            }
        }
    }
    struct Word: View {
        var body: some View { Color.clear.frame(width: 16, height: 20.33).accessibilityIdentifier("word") }
    }
    struct Placed: View {
        let place: String, mode: Mode, picture: String
        var shown: Shown { Shown(mode: mode, picture: picture) }
        @ViewBuilder var body: some View {
            switch place {
            case "zstack": ZStack { Color.gray; shown }.frame(width: 160, height: 160)
            case "vstack": VStack(spacing: 8) { Word(); shown }.frame(width: 160, height: 160)
            case "hstack": HStack(spacing: 8) { Word(); shown }.frame(width: 160, height: 100)
            case "vscroll": ScrollView { VStack(spacing: 8) { Word(); shown } }.frame(width: 160, height: 160)
            case "hscroll": ScrollView(.horizontal) { HStack(spacing: 8) { Word(); shown } }.frame(width: 160, height: 100)
            case "width": shown.frame(width: 100)
            case "height": shown.frame(height: 60)
            case "maximum": shown.frame(maxWidth: 120, maxHeight: 120).frame(width: 160, height: 160)
            case "two": VStack(spacing: 8) { Word(); shown; Image("other").resizable() }.frame(width: 160, height: 160)
            case "wide": ZStack { shown }.frame(width: 6000, height: 160)
            case "widescroll": ScrollView { shown }.frame(width: 6000, height: 160)
            case "ideal": shown.fixedSize().frame(width: 160, height: 160)
            default: VStack(spacing: 8) { Word(); shown.padding(10) }.frame(width: 160, height: 160)
            }
        }
    }
    let host = StubHost()
    var drawn: [String: (dest: CGRect, clip: CGRect)] = [:]
    host.onImagePlace = { drawn[$0] = ($1, $2) }
    func show(_ view: some View, width: Double, height: Double) -> RenderNode {
        drawn = [:]
        runtime.installRootView { view }
        runtime.start(host: host, width: width, height: height)
        // As the window's host lays it out, and as one that gets it over the
        // wire does (Linux, Windows).
        return mock.lastTree!
    }
    func near(_ rect: CGRect?, _ wanted: [Double]) -> Bool {
        guard let rect else { return false }
        return zip([rect.minX, rect.minY, rect.width, rect.height], wanted).allSatisfy { abs(Double($0) - $1) < 0.2 }
    }
    // Anything wider than a scroll that goes up and down (or higher than one
    // that goes across) lies over both its edges alike, as SwiftUI's.
    struct Beyond: View {
        let axis: Axis.Set
        var body: some View {
            ScrollView(axis) {
                if axis == .vertical {
                    VStack(spacing: 8) { Word(); Color.red.frame(width: 400, height: 10).accessibilityIdentifier("beyond") }
                } else {
                    HStack(spacing: 8) { Word(); Color.red.frame(width: 10, height: 200).accessibilityIdentifier("beyond") }
                }
            }.frame(width: 160, height: 40)
        }
    }
    let beyond: [(axis: Axis.Set, colour: [Double], word: [Double])] = [
        (.vertical, [-120, 28.33, 400, 10], [72, 0, 16, 20.33]), (.horizontal, [24, -80, 10, 200], [0, 9.83, 16, 20.33]),
    ]
    var pages = ""
    for big in [false, true] {
        host.imageSize = big ? CGSize(width: 400, height: 200) : CGSize(width: 40, height: 20)
        for place in places {
            for (at, mode) in Mode.allCases.enumerated() {
                // (A word squeezed to nothing beside one 400 wide is the
                // text's rule, not the picture's.)
                if big, place.name == "hstack", mode == .own { continue }
                let tree = show(Placed(place: place.name, mode: mode, picture: big ? "big" : "small"), width: place.width, height: place.height)
                let wanted = big ? place.big[at] ?? place.small[at] : place.small[at]
                let bytes = FlatTreeEncoder().encode(root: tree)
                let asked: [String] = [place.name, mode.rawValue, big ? "big" : "small", String(place.width), String(place.height)]
                let placed = wanted.map { String($0) }.joined(separator: " ")
                pages += (asked + [placed, Data(bytes).base64EncodedString()]).joined(separator: "|") + "\n"
                let wire = FlatTreeDecoder { _, _ in }.decode(bytes: bytes)
                for (how, root) in [("here", tree), ("over the wire", wire)] {
                    drawn = [:]
                    runtime.drawTree(root: root)
                    let picture = drawn[big ? "big" : "small"]
                    let called = "\(place.name), \(mode.rawValue), \(big ? "big" : "small"), \(how)"
                    expect(near(picture?.dest, wanted),
                           "a picture is as large as SwiftUI's: \(called) (\(String(describing: picture?.dest)), not \(wanted))")
                    expect(picture?.clip == picture?.dest, "what spills over its frame shows: \(called)")
                    if let word = place.word?[at], how == "here", !big || mode != .own {
                        let frame = laidOutViews(runtime.layoutTree(root: root).0).first { $0.identifier == "word" }?.frame
                        expect(near(frame, [word[0], word[1], 16, 20.33]), "what is beside it moves as SwiftUI's: \(called) (\(String(describing: frame)))")
                    }
                }
            }
        }
    }

    if let file {
        for place in ["wide", "widescroll"] {
            let tree = show(Placed(place: place, mode: .fill, picture: "thin"), width: 6000, height: 160)
            pages += "\(place)|fill|thin|6000|160|0 0 6000 160|\(Data(FlatTreeEncoder().encode(root: tree)).base64EncodedString())\n"
        }
        for (axis, wanted, _) in beyond {
            let tree = show(Beyond(axis: axis), width: 160, height: 40)
            let placed = wanted.map { String($0) }.joined(separator: " ")
            pages += "\(axis == .vertical ? "vscroll" : "hscroll")|colour|beyond|160|40|\(placed)|\(Data(FlatTreeEncoder().encode(root: tree)).base64EncodedString())\n"
        }
        for place in OverfullPlace.all {
            for (at, side) in OverfullPlace.sides(place.down).enumerated() {
                let tree = show(Overfull(place: place.name, side: side), width: place.width, height: place.height)
                let placed = place.wanted[at].map { String($0) }.joined(separator: " ")
                pages += "\(place.name)|\(["start", "middle", "end"][at])|beyond|\(place.width)|\(place.height)|\(placed)|"
                pages += Data(FlatTreeEncoder().encode(root: tree)).base64EncodedString() + "\n"
            }
        }
        do { try pages.write(toFile: file, atomically: true, encoding: .utf8) } catch { expect(false, "\(error)") }
        return
    }

    for (axis, wanted, word) in beyond {
        let views = laidOutViews(runtime.layoutTree(root: show(Beyond(axis: axis), width: 160, height: 40)).0)
        for (name, place) in [("beyond", wanted), ("word", word)] {
            let frame = views.first { $0.identifier == name }?.frame
            expect(near(frame, place), "a colour beyond its scroll's edges: \(name) (\(String(describing: frame)), not \(place))")
        }
    }

    // The one marked is the red one: an identifier doesn't go over the wire.
    // (200 points of window around each place: what is out of it isn't drawn.)
    var red: CGRect?
    host.onRect = { rect, color in
        if color.red > 0.9, color.green < 0.4, color.blue < 0.4 { red = rect.offsetBy(dx: -200, dy: -200) }
    }
    defer { host.onRect = nil }
    for place in OverfullPlace.all {
        for (at, side) in OverfullPlace.sides(place.down).enumerated() {
            let tree = show(Overfull(place: place.name, side: side), width: place.width + 400, height: place.height + 400)
            for (how, root) in [("here", tree), ("over the wire", FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: tree)))] {
                red = nil
                runtime.drawTree(root: root)
                expect(near(red, place.wanted[at]),
                       "more than fits: \(place.name), \(["start", "middle", "end"][at]), \(how) (\(String(describing: red)), not \(place.wanted[at]))")
            }
        }
    }

    // A picture of two pixels to a point is half as large of its own.
    host.imageSize = CGSize(width: 40, height: 20)
    let address = URL(string: "https://example.invalid/a.png")
    for image in [AnyView(AsyncImage(url: address, scale: 2)),
                  AnyView(AsyncImage(url: address, scale: 2) { $0.resizable().scaledToFill().fixedSize() } placeholder: { Color.clear })] {
        let tree = show(image, width: 100, height: 100)
        for root in [tree, FlatTreeDecoder { _, _ in }.decode(bytes: FlatTreeEncoder().encode(root: tree))] {
            drawn = [:]
            runtime.drawTree(root: root)
            expect(near(drawn[address!.absoluteString]?.dest, [40, 45, 20, 10]), "a picture's scale is its pixels to a point (\(drawn))")
        }
    }
    // Which views ask a component host for room: one that stretches, both ways;
    // with proportions or an ideal size around it, not the way those decide.
    for (view, across, down) in [
        (AnyView(Image("picture").resizable()), true, true),
        (AnyView(Image("picture").resizable().scaledToFit()), false, false),
        (AnyView(Image("picture")), false, false),
        (AnyView(Image("picture").resizable().aspectRatio(2, contentMode: .fit)), true, false),
        (AnyView(Image("picture").resizable().fixedSize(horizontal: false, vertical: true)), true, false),
        (AnyView(HStack { Color.red; Spacer() }.fixedSize()), false, false),
    ] {
        let node = HostFrame(show(view, width: 100, height: 100)).root
        expect(node.growW == across && node.growH == down, "what asks for room: \(node.growW) and \(node.growH), not \(across) and \(down)")
    }
    // A frame around it has its own alignment.
    _ = show(Image("picture").resizable().scaledToFit().frame(width: 100, height: 100, alignment: .top), width: 100, height: 100)
    runtime.drawTree(root: mock.lastTree!)
    expect(near(drawn["picture"]?.dest, [0, 0, 100, 50]), "a picture lies in its frame where the frame says (\(drawn))")
    // Framed first, it stays stretched over the frame.
    _ = show(Image("picture").resizable().frame(width: 50, height: 100).scaledToFit(), width: 200, height: 200)
    runtime.drawTree(root: mock.lastTree!)
    expect(near(drawn["picture"]?.dest, [75, 50, 50, 100]), "a framed picture keeps its frame (\(drawn))")
    // Rounded corners cut it at the view they are on.
    _ = show(Image("picture").resizable().scaledToFill().frame(width: 60, height: 60).cornerRadius(12), width: 200, height: 200)
    runtime.drawTree(root: mock.lastTree!)
    expect(near(drawn["picture"]?.dest, [40, 70, 120, 60]) && near(drawn["picture"]?.clip, [70, 70, 60, 60]),
           "rounded corners are the frame's (\(drawn))")
}
