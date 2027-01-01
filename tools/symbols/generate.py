#!/usr/bin/env python3
"""Builds the portable symbol table: SF Symbol names → Lucide icons (ISC
licensed, https://lucide.dev) as single SVG path strings, for hosts without
SF Symbols (the web renderer draws them inline; Android parses them into
ImageVectors). Run with a lucide-static checkout:

    tools/symbols/generate.py <lucide-static/icons dir>

(The tables are lucide-static 1.61.0's, npm's tarball.)

Writes wasm/libraries/swift_ui/runtime/symbols.js,
android/libraries/swift_ui/kotlin/dev/isomer/runtime/Symbols.kt and
shared/symbol_outlines/Table.swift (Linux and Windows).
"""
import json, math, os, re, sys

# SF Symbol name → (lucide icon, filled?). A `.fill` variant of a mapped
# name falls back to its base icon drawn filled.
MAP = {
    "plus": "plus", "minus": "minus", "xmark": "x", "checkmark": "check", "gearshape": "settings", "gear": "settings",
    "magnifyingglass": "search", "trash": "trash-2", "pencil": "pencil", "square": "square", "circle": "circle",
    "chevron": "chevron-right", "arrow": "arrow-right", "ellipsis": "ellipsis", "ellipsis.circle": "circle-ellipsis",
    "paperplane": "send", "person": "user", "bell": "bell", "star": "star", "heart": "heart", "envelope": "mail",
    "calendar": "calendar", "camera": "camera", "photo": "image", "mic": "mic", "phone": "phone", "house": "house",
    "info": "info", "questionmark": "circle-help", "exclamationmark": "circle-alert",
    "chevron.left": "chevron-left", "chevron.right": "chevron-right", "chevron.up": "chevron-up", "chevron.down": "chevron-down",
    "chevron.compact.forward": "chevron-right", "chevron.up.chevron.down": "chevrons-up-down", "chevron.right.circle": "circle-chevron-right",
    "arrow.left": "arrow-left", "arrow.right": "arrow-right", "arrow.up": "arrow-up", "arrow.down": "arrow-down",
    "line.3.horizontal": "menu", "line.3.horizontal.decrease": "list-filter", "square.and.arrow.up": "share",
    "square.and.arrow.down": "download", "arrow.down.app": "download", "square.and.pencil": "square-pen", "cloud": "cloud", "chart.bar.xaxis": "chart-bar",
    "sidebar.left": "panel-left", "sidebar.leading": "panel-left", "sidebar.right": "panel-right", "sidebar.trailing": "panel-right",
    "chart": "chart-line", "chart.pie": "chart-pie", "chart.bar": "chart-bar", "chart.line.uptrend.xyaxis": "trending-up",
    "shippingbox": "package", "arrow.clockwise": "rotate-cw", "arrow.counterclockwise": "rotate-ccw",
    "arrow.triangle.2.circlepath": "refresh-cw", "creditcard": "credit-card", "doc": "file", "doc.text": "file-text", "doc.text.magnifyingglass": "file-search",
    "doc.on.doc": "copy", "folder": "folder", "folder.badge.plus": "folder-plus", "lock": "lock", "lock.open": "lock-open",
    "key": "key", "globe": "globe", "globe.americas": "globe", "globe.europe.africa": "globe", "globe.asia.australia": "globe",
    "bolt": "zap", "flame": "flame", "drop": "droplet", "wifi": "wifi", "network": "network", "cpu": "cpu",
    "memorychip": "memory-stick", "externaldrive": "hard-drive", "server.rack": "server", "terminal": "terminal",
    "tray": "inbox", "tray.and.arrow.up": "upload", "clock": "clock", "eye": "eye", "eye.slash": "eye-off", "link": "link",
    "tag": "tag", "map": "map", "gauge": "gauge", "speedometer": "gauge", "play": "play", "pause": "pause", "stop": "square",
    "backward": "skip-back", "forward": "skip-forward", "speaker": "volume", "speaker.wave.2": "volume-2", "speaker.slash": "volume-x",
    "music.note": "music", "sun.max": "sun", "moon": "moon", "moon.stars": "moon-star", "cloud.rain": "cloud-rain",
    "cloud.sun": "cloud-sun", "snowflake": "snowflake", "wind": "wind", "thermometer": "thermometer", "umbrella": "umbrella",
    "leaf": "leaf", "sparkles": "sparkles", "sparkle": "sparkle", "wand.and.stars": "wand-sparkles", "lightbulb": "lightbulb",
    "cart": "shopping-cart", "bag": "shopping-bag", "gift": "gift", "bookmark": "bookmark", "book": "book",
    "newspaper": "newspaper", "paperclip": "paperclip", "scissors": "scissors", "hammer": "hammer", "wrench": "wrench",
    "screwdriver": "wrench", "gamecontroller": "gamepad-2", "dice": "dice-5", "trophy": "trophy", "medal": "medal",
    "flag": "flag", "crown": "crown", "location": "navigation", "mappin": "map-pin", "compass": "compass", "car": "car",
    "airplane": "plane", "bicycle": "bike", "bus": "bus", "tram": "train-front", "figure.walk": "footprints",
    "figure.run": "footprints", "fork.knife": "utensils", "cup.and.saucer": "coffee", "pills": "pill", "cross": "plus",
    "bandage": "bandage", "stethoscope": "stethoscope", "brain": "brain", "pawprint": "paw-print",
    "hand.thumbsup": "thumbs-up", "hand.thumbsdown": "thumbs-down", "hand.wave": "hand", "hand.raised": "hand",
    "face.smiling": "smile", "message": "message-circle", "bubble": "message-circle", "bubble.left": "message-square",
    "text.bubble": "message-square-text", "quote.bubble": "message-square-quote", "at": "at-sign", "number": "hash",
    "dollarsign": "dollar-sign", "percent": "percent", "plus.circle": "circle-plus", "minus.circle": "circle-minus",
    "xmark.circle": "circle-x", "checkmark.circle": "circle-check", "checkmark.seal": "badge-check",
    "exclamationmark.triangle": "triangle-alert", "exclamationmark.circle": "circle-alert",
    "questionmark.circle": "circle-help", "info.circle": "info", "lightning": "zap", "battery.100": "battery-full",
    "battery.25": "battery-low", "antenna.radiowaves.left.and.right": "radio-tower", "iphone": "smartphone",
    "ipad": "tablet", "laptopcomputer": "laptop", "desktopcomputer": "monitor", "display": "monitor",
    "keyboard": "keyboard", "keyboard.chevron.compact.down": "keyboard", "printer": "printer", "headphones": "headphones",
    "tv": "tv", "video": "video", "video.fill": "video", "film": "film", "photo.on.rectangle": "images", "square.grid.2x2": "layout-grid",
    "list.bullet": "list", "list.dash": "list", "text.alignleft": "align-left", "slider.horizontal.3": "sliders-horizontal",
    "arrow.up.arrow.down": "arrow-up-down", "arrow.left.arrow.right": "arrow-left-right", "arrow.uturn.left": "undo-2",
    "arrow.uturn.right": "redo-2", "arrow.up.right": "arrow-up-right", "arrow.down.left": "arrow-down-left",
    "arrow.down.to.line": "arrow-down-to-line", "arrow.up.to.line": "arrow-up-to-line", "icloud": "cloud", "checkmark.icloud": "cloud-check", "icloud.and.arrow.up": "cloud-upload",
    "icloud.and.arrow.down": "cloud-download", "icloud.slash": "cloud-off", "checklist": "list-checks",
    "arrow.down.circle": "circle-arrow-down", "arrow.up.circle": "circle-arrow-up", "shuffle": "shuffle", "repeat": "repeat",
    "timer": "timer", "stopwatch": "timer", "alarm": "alarm-clock", "hourglass": "hourglass",
    "calendar.badge.plus": "calendar-plus", "person.2": "users", "person.2.wave.2": "users", "person.3": "users", "person.crop.circle": "circle-user",
    "person.circle": "circle-user", "building": "building", "building.2": "building-2", "storefront": "store",
    "graduationcap": "graduation-cap", "briefcase": "briefcase", "banknote": "banknote", "list.clipboard": "clipboard-list",
    "note.text": "notebook-pen", "text.justify": "align-justify", "textformat": "type", "bold": "bold", "italic": "italic",
    "underline": "underline", "paintbrush": "paintbrush", "paintpalette": "palette", "eyedropper": "pipette",
    "hare": "rabbit", "tortoise": "turtle", "ant": "bug", "bird": "bird", "fish": "fish", "cat": "cat", "dog": "dog",
    "power": "power", "shield": "shield", "waveform": "audio-waveform", "recordingtape": "disc", "radio": "radio",
    "target": "target", "scope": "crosshair", "arrow.triangle.branch": "git-branch", "square.on.square": "copy",
    "rectangle": "rectangle-horizontal", "capsule": "rectangle-horizontal", "triangle": "triangle", "diamond": "diamond",
    "hexagon": "hexagon", "octagon": "octagon", "seal": "badge", "sunrise": "sunrise", "sunset": "sunset",
    "sparkles.rectangle.stack": "sparkles", "archivebox": "archive", "swift": "bird", "phone.down": "phone",
    "app.dashed": "square-dashed", "play.circle": "circle-play", "checkmark.seal.fill": "badge-check",
    "shippingbox.fill": "package", "stop.fill": "square", "hand.raised.fill": "hand", "exclamationmark.triangle.fill": "triangle-alert",
    "xmark.circle.fill": "circle-x", "plus.circle.fill": "circle-plus", "minus.circle.fill": "circle-minus", "ellipsis.circle.fill": "circle-ellipsis", "cloud.fill": "cloud", "play.fill": "play",
    "phone.fill": "phone", "phone.down.fill": "phone", "square.and.arrow.up.fill": "share",
    "arrow.up.forward.square": "square-arrow-up-right", "arrow.down.backward.square": "square-arrow-down-left",
    "arrow.up.right.square": "square-arrow-up-right", "arrow.down.left.square": "square-arrow-down-left",
    "arrow.down.to.line.compact": "arrow-down-to-line", "arrow.up.to.line.compact": "arrow-up-to-line",
    "arrow.triangle.merge": "git-merge", "arrow.triangle.pull": "git-pull-request", "arrow.uturn.backward": "undo-2",
    "arrow.uturn.backward.circle": "circle-arrow-left", "bubble.left.and.bubble.right": "messages-square",
    "circle.dashed": "circle-dashed", "clock.arrow.circlepath": "history", "document": "file",
    "exclamationmark.bubble": "message-circle-warning", "line.3.horizontal.decrease": "list-filter",
    "line.3.horizontal.decrease.circle": "list-filter", "person.crop.circle.badge.checkmark": "user-round-check",
    "photo.on.rectangle.angled": "images", "point.topleft.down.to.point.bottomright.curvepath": "route",
    "safari": "compass", "xmark.bin": "archive-x", "smallcircle.filled.circle": "circle-dot", "equal.circle": "circle-equal",
    # Shireworks' (its tabs and lists); a badge Lucide has no icon with is left off.
    "square.stack": "layers-2", "square.stack.3d.down.right": "layers", "square.stack.3d.up": "layers",
    "checkmark.bubble": "message-square-check", "externaldrive.badge.exclamationmark": "hard-drive",
    "flask": "flask-conical", "gauge.with.dots.needle.33percent": "gauge", "person.crop.square": "square-user",
    "person.crop.circle.badge.questionmark": "circle-user", "photo.badge.plus": "image-plus", "tag.circle": "tag",
    "tuningfork": "audio-waveform", "wifi.exclamationmark": "wifi-off",
    "pin": "pin", "pin.slash": "pin-off", "wifi.slash": "wifi-off", "stop.circle": "circle-stop",
    "arrow.left.circle": "circle-arrow-left", "arrow.right.circle": "circle-arrow-right",
    "questionmark.bubble": "message-circle-question-mark", "rectangle.portrait.and.arrow.right": "log-out",
    "forward.end": "skip-forward", "backward.end": "skip-back", "chevron.backward": "chevron-left", "chevron.forward": "chevron-right",
    "arrow.down.right.and.arrow.up.left": "minimize-2", "arrow.up.left.and.arrow.down.right": "maximize-2",
    "gauge.with.dots.needle.50percent": "gauge", "macwindow": "app-window",
    # The weather, and what a settings list and a tab bar have.
    "cloud.bolt": "cloud-lightning", "cloud.bolt.rain": "cloud-lightning", "cloud.snow": "cloud-snow",
    "cloud.sun.rain": "cloud-sun-rain", "cloud.drizzle": "cloud-drizzle", "cloud.heavyrain": "cloud-rain-wind",
    "cloud.fog": "cloud-fog", "cloud.moon": "cloud-moon", "cloud.moon.rain": "cloud-moon-rain",
    "thermometer.sun": "thermometer-sun", "bell.badge": "bell-dot", "personalhotspot": "link",
    "cube": "box", "books.vertical": "library", "arrow.uturn.forward": "redo-2",
    "dot.radiowaves.left.and.right": "radio", "rectangle.topthird.inset.filled": "panel-top",
    # An editor's: its canvas, its files and its panes.
    "viewfinder": "scan", "barcode.viewfinder": "scan-barcode", "qrcode.viewfinder": "scan-qr-code", "text.viewfinder": "scan-text",
    "faceid": "scan-face", "plus.magnifyingglass": "zoom-in", "minus.magnifyingglass": "zoom-out", "move.3d": "move-3d", "rotate.3d": "rotate-3d",
    "scale.3d": "scale-3d", "cylinder": "cylinder", "cone": "cone", "pyramid": "pyramid", "ruler": "ruler",
    "cable.connector": "cable", "chevron.left.forwardslash.chevron.right": "code-xml", "doc.badge.plus": "file-plus", "doc.zipper": "file-archive",
    "list.bullet.indent": "list-tree", "macwindow.on.rectangle": "app-window", "pencil.slash": "pencil-off", "play.rectangle": "square-play",
    "puzzlepiece": "puzzle", "puzzlepiece.extension": "puzzle", "rectangle.on.rectangle": "copy", "rectangle.stack": "gallery-vertical-end",
    "rectangle.righthalf.inset.filled": "panel-right", "rectangle.lefthalf.inset.filled": "panel-left",
    "square.and.arrow.down.on.square": "download", "figure.snowboarding": "snowflake", "scroll": "scroll", "hand.tap": "pointer",
    "hand.draw": "pointer", "character.cursor.ibeam": "text-cursor-input", "arrow.right.square": "square-arrow-right",
}
FILLED_OK = {"circle", "square", "star", "heart", "bell", "flame", "drop", "bolt", "trash", "play", "stop", "pause",
             "cloud", "hand.raised", "shippingbox", "checkmark.seal", "xmark.circle", "plus.circle", "checkmark.circle",
             "exclamationmark.triangle", "phone", "phone.down", "person", "moon", "sun.max", "bookmark", "flag", "tag",
             "lock", "house", "envelope", "camera", "mic", "square.fill", "circle.fill", "star.fill", "heart.fill",
             "bell.fill", "flame.fill", "drop.fill", "bolt.fill", "trash.fill",
             "folder", "arrow.down.circle", "play.circle", "clock", "hand.thumbsup", "exclamationmark.bubble", "document",
             "safari", "gearshape", "square.grid.2x2", "map", "location", "bell.badge", "chevron.right.circle",
             "cloud.rain", "cloud.sun", "cloud.bolt", "cloud.bolt.rain", "cloud.snow", "cloud.sun.rain", "cloud.drizzle",
             "cloud.heavyrain", "cloud.fog", "cloud.moon", "cloud.moon.rain", "thermometer.sun",
             "pin", "lock.open", "stop.circle", "arrow.left.circle", "arrow.right.circle", "questionmark.bubble", "paperplane",
             "cube", "diamond", "backward.end", "forward.end", "backward", "forward"}

# How the parts of an icon make its filled symbol, where one filled outline
# with the rest cut out of it isn't what SF Symbols draws: the elements that
# are filled, those that stay lines in the symbol's own colour (a lock's
# shackle, a sun's rays), and those cut out (a camera's lens). By their order
# in Lucide's file.
FILLED_PARTS = {
    "bell": ([0, 1], [], []), "camera": ([0], [], [1]), "hand": ([0, 1, 2, 3], [], []), "lock": ([0], [1], []),
    "lock-open": ([0], [1], []), "mic": ([2], [0, 1], []), "pause": ([0, 1], [], []), "pin": ([1], [0], []),
    "send": ([0], [], [1]), "share": ([2], [0, 1], []), "sun": ([0], [1, 2, 3, 4, 5, 6, 7, 8], []),
    "compass": ([0], [], [1]), "settings": ([0], [], [1]), "layout-grid": ([0, 1, 2, 3], [], []), "map": ([0], [], [1, 2]),
    "bell-dot": ([0, 1, 2], [], []), "cloud-rain": ([0], [1, 2, 3], []), "cloud-sun": ([5], [0, 1, 2, 3, 4], []),
    "cloud-lightning": ([0], [1], []), "cloud-snow": ([0], [1, 2, 3, 4, 5, 6], []),
    "cloud-sun-rain": ([5], [0, 1, 2, 3, 4, 6, 7], []), "cloud-drizzle": ([0], [1, 2, 3, 4, 5, 6], []),
    "cloud-rain-wind": ([0], [1, 2, 3], []), "cloud-fog": ([0], [1, 2], []), "cloud-moon": ([0, 1], [], []),
    "cloud-moon-rain": ([1, 2], [0, 3], []), "thermometer-sun": ([3], [0, 1, 2, 4, 5], []),
    "tag": ([0], [], [1]), "trash-2": ([2], [3, 4], [0, 1]), "user": ([0, 1], [], []), "video": ([0, 1], [], []),
    "skip-back": ([0], [1], []), "skip-forward": ([1], [0], []),
}
# What Lucide's outline leaves open and a filled symbol needs: the hand
# between its fingers and its palm. Twice, as the fingers run the other way
# round, and once would cancel them.
FILLED_EXTRA = {"hand": "M6 6h12v9h-11l-1-1z M6 6h12v9h-11l-1-1z"}
# Symbols that are another one's icon turned, clockwise in degrees, and made
# to fit: SF's phone.down is the handset lying down.
TURNED = {"phone.down": 135, "phone.down.fill": 135}

NUM = r"[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?"

def fmt(v):
    s = ("%.3f" % v).rstrip("0").rstrip(".")
    return s if s not in ("", "-0") else "0"

def element_to_path(tag, attrs):
    a = lambda k, d="0": float(attrs.get(k, d))
    if tag == "path":
        return attrs.get("d", "")
    if tag == "circle":
        cx, cy, r = a("cx"), a("cy"), a("r")
        return f"M{fmt(cx - r)} {fmt(cy)}a{fmt(r)} {fmt(r)} 0 1 0 {fmt(2*r)} 0a{fmt(r)} {fmt(r)} 0 1 0 {fmt(-2*r)} 0"
    if tag == "ellipse":
        cx, cy, rx, ry = a("cx"), a("cy"), a("rx"), a("ry")
        return f"M{fmt(cx - rx)} {fmt(cy)}a{fmt(rx)} {fmt(ry)} 0 1 0 {fmt(2*rx)} 0a{fmt(rx)} {fmt(ry)} 0 1 0 {fmt(-2*rx)} 0"
    if tag == "line":
        return f"M{fmt(a('x1'))} {fmt(a('y1'))}L{fmt(a('x2'))} {fmt(a('y2'))}"
    if tag in ("polyline", "polygon"):
        pts = re.findall(NUM, attrs.get("points", ""))
        pairs = list(zip(pts[0::2], pts[1::2]))
        d = "M" + "L".join(f"{x} {y}" for x, y in pairs)
        return d + ("Z" if tag == "polygon" else "")
    if tag == "rect":
        x, y, w, hgt = a("x"), a("y"), a("width"), a("height")
        rx = a("rx", attrs.get("ry", "0")); ry = a("ry", str(rx))
        if rx <= 0:
            return f"M{fmt(x)} {fmt(y)}h{fmt(w)}v{fmt(hgt)}h{fmt(-w)}Z"
        return (f"M{fmt(x + rx)} {fmt(y)}h{fmt(w - 2*rx)}a{fmt(rx)} {fmt(ry)} 0 0 1 {fmt(rx)} {fmt(ry)}v{fmt(hgt - 2*ry)}"
                f"a{fmt(rx)} {fmt(ry)} 0 0 1 {fmt(-rx)} {fmt(ry)}h{fmt(-(w - 2*rx))}a{fmt(rx)} {fmt(ry)} 0 0 1 {fmt(-rx)} {fmt(-ry)}"
                f"v{fmt(-(hgt - 2*ry))}a{fmt(rx)} {fmt(ry)} 0 0 1 {fmt(rx)} {fmt(-ry)}Z")
    return ""

def icon_paths(svg_text):
    """One path string per SVG element, in order (the outer shape first in
    Lucide's badge icons)."""
    body = re.sub(r"<!--.*?-->", "", svg_text, flags=re.S)
    parts = []
    for m in re.finditer(r"<(path|circle|ellipse|line|polyline|polygon|rect)\b([^>]*)/?>", body):
        attrs = dict(re.findall(r'([a-zA-Z0-9:-]+)="([^"]*)"', m.group(2)))
        d = element_to_path(m.group(1), attrs)
        # An element's first `m` is absolute in SVG; joined after another
        # element it would be relative, so spell it `M` — and keep the pairs
        # that follow it relative (`m` implies `l`, `M` implies `L`).
        m2 = re.match(r"m\s*(-?[\d.]+)[\s,]+(-?[\d.]+)(.*)$", d, flags=re.S) if d and d[0] == "m" else None
        if m2: d = "M" + m2.group(1) + " " + m2.group(2) + " l" + m2.group(3)
        if d: parts.append((m.group(1), flags_apart(d)))
    return parts

def flags_apart(d):
    """The path with a space after each arc flag that a digit follows. SVG
    allows `a5 5 0 012.9-4.5`; Android's PathParser reads the 012.9 as one
    number, and draws something else."""
    def arc(m):
        out, rest, count = "", m.group(2), 0
        while rest:
            gap = re.match(r"[\s,]*", rest).group(); rest = rest[len(gap):]; out += gap
            if not rest: break
            flag = count % 7 in (3, 4)
            n = re.match(r"[01]" if flag else NUM, rest).group(); rest = rest[len(n):]
            out += n + (" " if flag and re.match(r"[\d.]", rest) else "")
            count += 1
        return m.group(1) + out
    return re.sub(r"([aA])([^a-zA-Z]*)", arc, d)



def steps(d):
    """A path's commands, each with its numbers; a repeated command written out."""
    counts = {"m": 2, "l": 2, "h": 1, "v": 1, "a": 7, "z": 0}
    out = []
    for command, rest in re.findall(r"([a-zA-Z])([^a-zA-Z]*)", d):
        count = counts.get(command.lower())
        if count is None: raise ValueError("a path command not handled: " + command)
        numbers = []
        while rest := rest.strip(" ,\n"):
            # An arc's two flags may be written with nothing between them.
            m = re.match(r"[01]" if count == 7 and len(numbers) % 7 in (3, 4) else NUM, rest)
            numbers.append(float(m.group())); rest = rest[m.end():]
        if count == 0: out.append((command, []))
        for i in range(0, len(numbers), count or 1):
            again = {"m": "l", "M": "L"}.get(command, command) if i else command
            out.append((again, numbers[i:i + count]))
    return out

def absolute(d):
    """A path of moves, lines, circles' arcs and closes as absolute steps:
    ("M" | "L", x, y), ("A", r, large, sweep, x, y), ("Z",)."""
    out, x, y, start = [], 0.0, 0.0, (0.0, 0.0)
    for command, n in steps(d):
        dx, dy = (x, y) if command.islower() else (0.0, 0.0)
        c = command.upper()
        if c == "Z": x, y = start; out.append(("Z",)); continue
        if c == "H": x = n[0] + dx
        elif c == "V": y = n[0] + dy
        else: x, y = n[-2] + dx, n[-1] + dy
        if c == "M": start = (x, y)
        if c == "A":
            if n[0] != n[1]: raise ValueError("an arc that isn't a circle's")
            out.append(("A", n[0], int(n[3]), int(n[4]), x, y))
        else: out.append(("M" if c == "M" else "L", x, y))
    return out

def written(path):
    return "".join("Z" if s[0] == "Z" else s[0] + " ".join(fmt(v) for v in ((s[1], s[1], 0) + s[2:] if s[0] == "A" else s[1:])) for s in path)

def there_and_back(d):
    """A line run to its end and back again: filled with the rest of its
    symbol, it encloses nothing, so it stays a line."""
    path = absolute(d)
    back = []
    for before, step in list(zip(path, path[1:]))[::-1]:
        back.append(("A", step[1], step[2], 1 - step[3], *before[-2:]) if step[0] == "A" else ("L", *before[-2:]))
    return written(path + back)

def turned(d, degrees):
    """The path turned about its middle, and made to fit the icon's 24 by 24."""
    angle = math.radians(degrees)
    path = [s if s[0] == "Z" else (*s[:-2], s[-2] * math.cos(angle) - s[-1] * math.sin(angle), s[-2] * math.sin(angle) + s[-1] * math.cos(angle))
            for s in absolute(d)]
    xs = [s[-2] for s in path if s[0] != "Z"]; ys = [s[-1] for s in path if s[0] != "Z"]
    scale = min(1, 20 / max(max(xs) - min(xs), max(ys) - min(ys)))
    mx, my = (max(xs) + min(xs)) / 2, (max(ys) + min(ys)) / 2
    at = lambda x, y: (12 + (x - mx) * scale, 12 + (y - my) * scale)
    return written([s if s[0] == "Z" else ((s[0], s[1] * scale, *s[2:-2], *at(*s[-2:])) if s[0] == "A" else (s[0], *at(*s[1:]))) for s in path])


def main():
    icons_dir = sys.argv[1]
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    table = {}
    def entry(lucide, filled):
        path = os.path.join(icons_dir, lucide + ".svg")
        if not os.path.exists(path):
            print("missing lucide icon:", lucide, file=sys.stderr); return None
        elements = icon_paths(open(path).read())
        parts = [d for _, d in elements]
        if filled and lucide in FILLED_PARTS:
            whole, lines, cut = FILLED_PARTS[lucide]
            extra = [FILLED_EXTRA[lucide]] if lucide in FILLED_EXTRA else []
            d = " ".join([parts[i] for i in whole] + extra + [there_and_back(parts[i]) for i in lines])
            return {"d": d, "inner": " ".join(parts[i] for i in cut), "fill": True} if cut else {"d": d, "fill": True}
        if filled and len(parts) > 1:
            # A filled badge keeps its glyph: the outer shape (a closed
            # primitive when there is one, else the longest path) is filled,
            # the rest is drawn in the contrasting colour (SF's plus.circle.fill).
            closed = [i for i, (tag, _) in enumerate(elements) if tag in ("rect", "circle", "ellipse", "polygon")]
            outer = closed[0] if closed else max(range(len(parts)), key=lambda i: (len(parts[i]), -i))
            return {"d": parts[outer], "inner": " ".join(p for i, p in enumerate(parts) if i != outer), "fill": True}
        return {"d": " ".join(parts), "fill": filled}
    for sf, lucide in MAP.items():
        e = entry(lucide, sf.endswith(".fill") or sf in ("stop.fill",))
        if e and sf in TURNED: e["d"] = turned(e["d"], TURNED[sf])
        if e: table[sf] = e
    # `.fill` variants of mapped names share the base icon, filled.
    for sf in list(MAP):
        if not sf.endswith(".fill") and sf + ".fill" not in table and sf in FILLED_OK:
            e = entry(MAP[sf], True)
            if e: table[sf + ".fill"] = e
    js = os.path.join(root, "wasm/libraries/swift_ui/runtime/symbols.js")
    with open(js, "w") as f:
        f.write("// Generated by tools/symbols/generate.py from Lucide (ISC, https://lucide.dev):\n"
                "// SF Symbol names as 24×24 outline path data for hosts without SF Symbols.\n"
                "export const SYMBOLS = " + json.dumps(table, separators=(",", ":"), sort_keys=True) + ";\n")
    kt = os.path.join(root, "android/libraries/swift_ui/kotlin/dev/isomer/runtime/Symbols.kt")
    with open(kt, "w") as f:
        f.write("// Generated by tools/symbols/generate.py from Lucide (ISC, https://lucide.dev):\n"
                "// SF Symbol names as 24x24 outline path data for hosts without SF Symbols.\n"
                "package dev.isomer.runtime\n\n"
                "/** Path data for the outer shape, the inner glyph (drawn in the contrasting\n"
                " *  colour when filled), and whether the shape is filled. */\n"
                "data class Symbol(val d: String, val inner: String, val filled: Boolean)\n\n"
                "object Symbols {\n"
                "    val table: Map<String, Symbol> = mapOf(\n")
        for name in sorted(table):
            d = table[name]["d"].replace("\\", "\\\\").replace('"', '\\"')
            inner = table[name].get("inner", "").replace("\\", "\\\\").replace('"', '\\"')
            f.write('        "%s" to Symbol("%s", "%s", %s),\n' % (name, d, inner, "true" if table[name]["fill"] else "false"))
        f.write("    )\n\n"
                "    /** The symbol of that name; for a `.fill` the table lacks, its outline. */\n"
                "    fun named(name: String): Symbol? = table[name] ?: table[name.removeSuffix(\".fill\")]\n"
                "}\n")
    swift = os.path.join(root, "shared/symbol_outlines/Table.swift")
    with open(swift, "w") as f:
        f.write("// Generated by tools/symbols/generate.py from Lucide (ISC, https://lucide.dev):\n"
                "// a line for each SF Symbol name, then 1 for a filled one, its 24x24 outline\n"
                "// and what is cut out of a filled one.\n"
                'let symbolTable = """\n')
        for name in sorted(table):
            e = table[name]
            f.write("|".join([name, "1" if e["fill"] else "0", e["d"]] + ([e["inner"]] if e.get("inner") else [])) + "\n")
        f.write('"""\n')
    print("wrote", len(table), "symbols")

if __name__ == "__main__":
    main()
