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
import Combine
import IsomerWire
import SwiftProtobuf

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

/// What `.clipShape` leaves of a red view in the middle of 160 by 120: points
/// from the middle, and whether it is there to see. (On the iPhone, iOS 27.2,
/// a circle is the largest its frame holds, in the middle of it, and what it
/// cuts keeps its own corners.) Those named "tap" have a tap gesture, which
/// each of the points reaches, seen or not.
private let clips: [(name: String, seen: [(x: Int, y: Int, red: Bool)])] = {
    let circle = [(0, 0, true), (-28, 0, true), (-42, 0, false), (42, 0, false), (0, -29, true), (-25, -25, false)]
    let capsule = [(0, 0, true), (-42, 0, true), (42, 0, true), (-25, -25, true), (-47, -29, false)]
    return [
        ("square", [(0, 0, true), (0, -41, true), (-41, 0, true), (-41, -41, false), (41, 41, false)]),
        ("wide", circle), ("tall", circle.map { ($0.1, $0.0, $0.2) }), ("capsule", capsule),
        ("padded", [(0, 0, true), (-19, -11, true), (19, 11, true), (-22, 0, false)]),
        // One view, its shape another each time.
        ("switch 1", circle), ("switch 2", capsule), ("switch 3", circle),
        ("tap first, wide", circle), ("tap first, capsule", capsule),
        ("tap first, square", [(0, 0, true), (-41, -41, false), (41, 41, false)]),
        ("tap first, rounded", [(0, 0, true), (-46, -28, false), (46, 28, false)]),
        ("tap first, two clips", circle), ("tap first, plain button", circle), ("tap first, own button", capsule),
        ("tap first, shadow", capsule), ("tap last, wide", circle), ("tap last, capsule", capsule),
    ]
}()

private struct Clipped: View {
    let name: String

    func red(_ width: Double, _ height: Double) -> some View {
        Color.red.frame(width: width, height: height).accessibilityIdentifier("beyond")
    }
    @ViewBuilder var body: some View {
        switch name {
        case "square": red(88, 88).clipShape(Circle())
        case "wide": red(100, 64).clipShape(Circle())
        case "tall": red(64, 100).clipShape(Circle())
        case "capsule": red(100, 64).clipShape(Capsule())
        case "padded": red(40, 24).padding(20).clipShape(Circle())
        case "switch 2": red(100, 64).clipShape(Capsule())
        case "tap first, wide": red(100, 64).onTapGesture {}.clipShape(Circle())
        case "tap first, capsule": red(100, 64).onTapGesture {}.onLongPressGesture {}.clipShape(Capsule())
        case "tap first, square": red(88, 88).onTapGesture {}.clipShape(Circle())
        case "tap first, rounded": red(100, 64).onTapGesture {}.cornerRadius(24)
        case "tap first, two clips": red(100, 64).onTapGesture {}.cornerRadius(8).clipShape(Circle())
        case "tap first, plain button": Button {} label: { red(100, 64) }.buttonStyle(.plain).clipShape(Circle())
        case "tap first, own button": Button {} label: { red(100, 64) }.buttonStyle(Bare()).clipShape(Capsule())
        case "tap first, shadow":
            red(100, 64).onTapGesture {}.clipShape(Capsule()).shadow(color: .black.opacity(0.6), radius: 3, x: 2, y: 2)
        case "tap last, wide": red(100, 64).clipShape(Circle()).onTapGesture {}
        case "tap last, capsule": red(100, 64).clipShape(Capsule()).onTapGesture {}
        default: red(100, 64).clipShape(Circle())
        }
    }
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

private struct Bare: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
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
        for clip in clips {
            let seen = clip.seen.map { "\($0.x) \($0.y) \($0.red ? 1 : 0)" }.joined(separator: " ")
            let tree = show(Clipped(name: clip.name), width: 160, height: 120)
            pages += "clip|\(clip.name)|seen|160|120|\(seen)|\(Data(FlatTreeEncoder().encode(root: tree)).base64EncodedString())\n"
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

    checkCircleClips(mock)
    checkClippedTaps(mock)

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
    checkShadowRadii(mock)
    checkClipsAroundGestures(mock)
}

/// A shadow has its content's shape, and says that it clips nothing itself.
@MainActor
private func checkShadowRadii(_ mock: MockRenderer) {
    let red = Color.red.frame(width: 100, height: 64)
    for (view, radius) in [
        (AnyView(red.cornerRadius(12).shadow(radius: 3)), 12.0), (AnyView(red.clipShape(Circle()).shadow(radius: 3)), 9999),
        (AnyView(red.background(Color.blue, in: Capsule()).shadow(radius: 3)), 9999), (AnyView(red.shadow(radius: 3)), 0),
    ] {
        Runtime.shared.installRootView { view }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let shadow = flatNodes(HostFrame(mock.lastTree!).root) { $0.shadow != nil }.first
        let said = shadow.flatMap { param($0, "radiusOf") }
        expect(shadow != nil && (shadow?.radius ?? 0) == radius && said == (radius > 0 ? "shadow" : nil),
               "a shadow's radius is \(shadow?.radius ?? 0), not \(radius), of \(said ?? "itself")")
    }
}

@MainActor
private final class Corners: ObservableObject {
    @Published var radius = 16.0
    @Published var inner = 8.0
    @Published var label = "One"
}

/// A view with a gesture of its own, used again while the clips around it are
/// other ones: what is sent is what a tree built afresh is.
@MainActor
private func checkClipsAroundGestures(_ mock: MockRenderer) {
    struct Bar: View {
        var body: some View { Color.red.frame(width: 100, height: 64).onTapGesture {} }
    }
    struct Bars: View {
        @ObservedObject var corners: Corners
        var body: some View {
            VStack {
                Text(corners.label)
                Bar().cornerRadius(corners.radius)
                Bar().cornerRadius(corners.inner).cornerRadius(corners.radius)
                Bar().cornerRadius(8).clipShape(Circle())
            }
        }
    }
    let corners = Corners(), encoder = FlatTreeEncoder()
    Runtime.shared.installRootView { Bars(corners: corners) }
    Runtime.shared.start(host: StubHost(), width: 390, height: 844)
    var sent: PatchNode?
    _ = applySpanPatch(encoder.encodePatch(root: mock.lastTree!), into: &sent)
    let first = spanDescribeTree(sent!)
    func changed(_ what: String, _ change: () -> Void) {
        change()
        Runtime.shared.renderFrame()
        _ = applySpanPatch(encoder.encodePatch(root: mock.lastTree!), into: &sent)
        // The radii from the tap inwards, and sent as the tree has them.
        let radii = flatNodes(HostFrame(mock.lastTree!).root) { !($0.tap ?? "").isEmpty }.map { tap in flatNodes(tap) { param($0, "clip") == "1" }.map { $0.radius ?? 0 } }
        let wanted: [[Double]] = [[corners.radius], [corners.radius, corners.inner], [9999, 8]]
        expect(spanDescribeTree(sent!) == spanFullDescribe(mock.lastTree!), "\(what): what is sent of gestures in clips is the tree")
        expect(radii == wanted, "\(what): clips of \(radii) in the gestures' boxes, not \(wanted)")
    }
    changed("at first") {}
    changed("another word beside them") { corners.label = "Two" }
    changed("another outer radius") { corners.radius = 24 }
    changed("another inner radius") { corners.inner = 4 }
    changed("as they were") { corners.radius = 16; corners.inner = 8; corners.label = "One" }
    expect(spanDescribeTree(sent!) == first, "the tree is the first one again")

    // A shadow around it has the shape of the clip in the gesture's box.
    for (view, radius) in [
        (AnyView(Bar().cornerRadius(12).shadow(radius: 3)), 12.0), (AnyView(Bar().clipShape(Circle()).shadow(radius: 3)), 9999),
        (AnyView(Color.red.clipShape(Capsule()).onTapGesture {}.shadow(radius: 3)), 9999),
        (AnyView(Color.red.clipped().onTapGesture {}.shadow(radius: 3)), 0), (AnyView(Bar().shadow(radius: 3)), 0),
    ] {
        Runtime.shared.installRootView { view }
        Runtime.shared.start(host: StubHost(), width: 390, height: 844)
        let shadow = flatNodes(HostFrame(mock.lastTree!).root) { $0.shadow != nil }.first
        let said = shadow.flatMap { param($0, "radiusOf") }
        expect(shadow != nil && (shadow?.radius ?? 0) == radius && said == (radius > 0 ? "shadow" : nil),
               "a shadow's radius is \(shadow?.radius ?? 0), not \(radius), of \(said ?? "itself")")
    }
}

/// The eight cases used by the web and Android checks, drawn directly
/// and after updating one retained tree. Use the clip the host received.
@MainActor
private func checkCircleClips(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    let host = StubHost()
    var rounds: [(CGRect, CGFloat)] = []
    var fills: [CGRect] = []
    host.onRound = { rect, radius in
        if radius > 0 { rounds.append((rect, CGFloat(radius))) }
    }
    host.onRect = { rect, color in
        if color.red > color.green && color.red > color.blue && color.opacity > 0 { fills.append(rect) }
    }

    func draw(_ tree: RenderNode, _ name: String) -> (CGRect, CGFloat)? {
        rounds = []
        fills = []
        runtime.drawTree(root: tree)
        expect(rounds.count == 1, "\(name) received one rounded clip, got \(rounds)")
        return rounds.first
    }

    let decoder = FlatTreeDecoder { _, _ in }
    for test in clips where !test.name.hasPrefix("tap") {
        runtime.installRootView { Clipped(name: test.name) }
        runtime.start(host: host, width: 160, height: 120)
        let tree = mock.lastTree!
        let circle = test.name != "capsule" && test.name != "switch 2"
        let wire = HostFrame(tree).root
        let clips = flatNodes(wire) { param($0, "clip") == "1" }
        expect(clips.count == 1 && clips[0].radius == 9999, "\(test.name) keeps the old host's radius")
        expect(flatNodes(wire) { param($0, "clipShape") == "circle" }.count == (circle ? 1 : 0),
               "\(test.name) identifies a circle only on the outer clip")
        let inner = flatNodes(wire) { param($0, "radiusOf") == "outer" }
        expect(inner.isEmpty != circle && inner.allSatisfy { $0.radius == 9999 && param($0, "clip") == nil },
               "\(test.name) marks only the radius propagated to its contents")
        let bytes = FlatTreeEncoder().encode(root: tree)
        for (kind, view) in [("direct", tree), ("decoded", decoder.decode(bytes: bytes))] {
            let name = test.name + " " + kind
            guard let (rect, corner) = draw(view, name) else { continue }
            let radius = min(min(rect.width, rect.height) / 2, corner)
            expect(fills.count == 1, "\(name) has one red fill, got \(fills)")
            for point in test.seen {
                let p = CGPoint(x: CGFloat(80 + point.x), y: CGFloat(60 + point.y))
                let dx = max(0, abs(p.x - rect.midX) - (rect.width / 2 - radius))
                let dy = max(0, abs(p.y - rect.midY) - (rect.height / 2 - radius))
                let red = hypot(dx, dy) <= radius && fills.contains { $0.contains(p) }
                expect(red == point.red, "\(name) at \(point.x),\(point.y) with \(rect) over \(fills)")
            }
        }
    }

    // An old guest sends just the radius. An unknown string must have
    // that same result, even on a host that understands today's hint.
    runtime.installRootView { Clipped(name: "wide") }
    runtime.start(host: host, width: 160, height: 120)
    let full = FlatTreeEncoder().encode(root: mock.lastTree!)
    func changeHints(_ node: inout Wire_Node, to value: String?) {
        for i in node.ch.indices { changeHints(&node.ch[i], to: value) }
        for i in node.params.indices.reversed() {
            if ["clipShape", "radiusOf"].contains(node.params[i].key) {
                if let value { node.params[i].value = value } else { node.params.remove(at: i) }
            }
        }
    }
    for hint in ["future", nil] {
        do {
            var node = try Wire_Node(serializedBytes: full)
            changeHints(&node, to: hint)
            let fallback = decoder.decode(bytes: try node.serializedBytes())
            let edge = draw(fallback, "fallback")
            expect(edge?.0 == CGRect(x: 30, y: 28, width: 100, height: 64) && edge?.1 == 9999,
                   "a host falls back to the capsule")
        } catch { expect(false, "round trip failed: \(error)") }
    }

    runtime.installRootView { Color.red.frame(width: 100, height: 64).cornerRadius(16) }
    runtime.start(host: host, width: 160, height: 120)
    let fixed = HostFrame(mock.lastTree!).root
    expect(flatNodes(fixed) { param($0, "clipShape") != nil || param($0, "radiusOf") == "outer" }.isEmpty,
           "a plain radius sends no circle hints")
    let fixedClip = draw(mock.lastTree!, "ordinary radius")
    expect(fixedClip?.0.width == 100 && fixedClip?.1 == 16, "ordinary corners keep their radius")

    var shadows: [(CGRect, Double)] = []
    host.onCast = { shadows.append(($0, $1)) }
    for name in ["wide", "capsule", "tap first, wide", "tap last, wide", "tap first, capsule", "tap last, capsule"] {
        runtime.installRootView { Clipped(name: name).shadow(radius: 3) }
        runtime.start(host: host, width: 160, height: 120)
        let source = mock.lastTree!
        let bytes = FlatTreeEncoder().encode(root: source)
        for view in [source, decoder.decode(bytes: bytes)] {
            shadows = []
            _ = draw(view, "shadow of " + name)
            let x = name.hasSuffix("wide") ? 48 : 30
            let silhouette = CGRect(x: x, y: 28, width: 160 - 2 * x, height: 64)
            expect(shadows.count == 1 && shadows[0].0 == silhouette && shadows[0].1 == 32,
                   "the \(name) shadow follows the clip, got \(shadows)")
        }
    }

    // A disabled tap has no handler on the wire. A capsule painted
    // behind a circle, on the other hand, should still cast a full shadow.
    let disk = Clipped(name: "tap last, wide")
    for (label, sample, width) in [
        ("disabled", AnyView(disk.disabled(true)), 64),
        ("multiple", AnyView(disk.onLongPressGesture {}), 64),
        ("background", AnyView(disk.background(Capsule().fill(Color.red))), 100),
    ] {
        runtime.installRootView { sample.shadow(radius: 3) }
        runtime.start(host: host, width: 160, height: 120)
        let source = mock.lastTree!
        let bytes = FlatTreeEncoder().encode(root: source)
        for view in [source, decoder.decode(bytes: bytes)] {
            shadows = []
            runtime.drawTree(root: view)
            let wanted = CGRect(x: (160 - width) / 2, y: 28, width: width, height: 64)
            expect(shadows.count == 1 && shadows[0].0 == wanted && shadows[0].1 == 32,
                   "\(label) should cast a shadow at \(wanted), got \(shadows)")
        }
    }
    host.onCast = nil

    struct Swap: View {
        @State var round = true
        var body: some View {
            VStack {
                Button("Switch shape") { round.toggle() }
                Clipped(name: round ? "wide" : "capsule")
            }
        }
    }
    runtime.installRootView { Swap() }
    runtime.start(host: host, width: 160, height: 200)
    let encoder = FlatTreeEncoder()
    encoder.incrementalEnabled = true
    encoder.verifyIncremental = true
    var retained: RenderNode?
    for (step, circle) in [true, false, true].enumerated() {
        if step > 0 { expect(HostFrame(mock.lastTree!).tap("Switch shape"), "switch the clip") }
        let bytes = encoder.encodePatch(root: mock.lastTree!)
        let view = decoder.applyPatch(bytes: bytes, to: retained)
        retained = view
        let updated = HostFrame(view).root
        expect(flatNodes(updated) { param($0, "clipShape") == "circle" }.count == (circle ? 1 : 0),
               "circle tag at step \(step)")
        expect(flatNodes(updated) { param($0, "radiusOf") == "outer" }.isEmpty != circle,
               "propagated radii at step \(step)")
        expect(draw(view, "retained \(step)")?.0.width == (circle ? 64 : 100),
               "the clip changes even when the numeric radius does not")
    }
    expect(encoder.incrementalMismatches == 0, "all circle updates equal complete encodings")
}

/// Clipping changes what shows. SwiftUI on iOS 27.2 accepted the taps
/// below on clear parts of the view, including a tap made inside the clip.
/// An explicit content shape is a separate request.
@MainActor
private func checkClippedTaps(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    var hits = 0
    let hit = { hits += 1 }
    let host = StubHost()
    let encoder = FlatTreeEncoder()
    let decoder = FlatTreeDecoder { id, value in encoder.handlers[id]?(value) }
    var kept: RenderNode?
    encoder.incrementalEnabled = true
    encoder.verifyIncremental = true

    func check(_ name: String, _ points: [(Int, Int)], _ swatch: some View) {
        runtime.installRootView { swatch }
        runtime.start(host: host, width: 200, height: 120)
        let tree = mock.lastTree!
        let updates = encoder.encodePatch(root: tree)
        let copy = decoder.applyPatch(bytes: updates, to: kept)
        kept = copy
        for (arm, view) in [("direct", tree), ("host", copy)] {
            runtime.drawTree(root: view)
            for (x, y) in points {
                let before = hits
                runtime.pointerEvent(kind: 0, x: Double(100 + x), y: Double(60 + y))
                runtime.pointerEvent(kind: 1, x: Double(100 + x), y: Double(60 + y))
                expect(hits == before + 1, "\(arm) \(name) still takes a tap at \(x), \(y)")
            }
        }
    }

    let small = Color.red.frame(width: 100, height: 64)
    let wide = Color.red.frame(width: 164, height: 64)
    let square = Color.red.frame(width: 88, height: 88)
    check("small", [(44, 0), (-42, 24)], small.clipShape(Circle()).onTapGesture(perform: hit))
    check("outside", [(70, 0), (-70, 0)], wide.clipShape(Circle()).onTapGesture(perform: hit))
    check("inside", [(70, 0), (-70, 0)], wide.onTapGesture(perform: hit).clipShape(Circle()))
    check("square", [(39, 39)], square.clipShape(Circle()).shadow(radius: 3).onTapGesture(perform: hit))
    check("corners", [(70, 0), (-70, 0)], wide.cornerRadius(16).onTapGesture(perform: hit))
    check("circle", [(0, 0)], wide.clipShape(Circle()).onTapGesture(perform: hit))
    check("capsule", [(70, 0)], wide.clipShape(Capsule()).onTapGesture(perform: hit))
    check("circle again", [(70, 0)], wide.clipShape(Circle()).onTapGesture(perform: hit))
    expect(encoder.incrementalMismatches == 0, "tap updates equal the complete encodings")
}
