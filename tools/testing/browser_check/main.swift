// browser_check: a web site's pages loaded in headless Chrome, each waited for
// and pictured, for tests that run where the site was built (a Linux
// container in CI, a Mac by hand). It serves the site on a loopback port of
// its own, starts Chrome with a profile of its own and drives it over the
// DevTools protocol on a pipe (--remote-debugging-pipe: no port, nothing
// listening but the site), and stops both however it ends.
//
//   browser_check --site <dir> [--chrome <path>] [--width 1280] [--height 800]
//                 [--until "<js>"] [--timeout 60] [--settle 2]
//                 [--flag=<chrome flag>]… [--allow-errors] [--hold]
//                 [--strict] [--cross-origin-isolated[=<embedder policy>]]
//                 [--geolocation <latitude>,<longitude>[,<accuracy>]]
//                 [--input]
//                 --page "<path and query>=<out.png>" [--page …]
//
// Each page is loaded in turn and waited for until `--until` (a JavaScript
// expression) is true, then `--settle` seconds more, then pictured (PNG; not
// a page given no picture's path, `--page "<path>="`: a test that draws
// nothing, its result read from the page). A
// page that never gets there, or that throws, fails the run (exit 1), as
// does an error on the console unless `--allow-errors`. The console and the
// exceptions are printed either way. CHROME in the environment names Chrome
// when `--chrome` doesn't. `--hold` keeps the last page open after its
// picture, its console still printed, until the process is told to stop
// (SIGTERM or SIGINT, or a file named `stop` in `--requests`' folder): a
// headful app a test drives, launched this way. While it holds, `--requests
// <dir>` takes a picture for each `<n>.request` file that appears there (its
// first line the picture's path; the request is removed once the picture is
// written): a test's `picture`. A `scene:<phase>` request (a test's `scene`)
// is removed unanswered: the test's driver moves the page's scene. Each run's Chrome has a profile of its own,
// removed after: a page starts with nothing kept (its IndexedDB, its
// localStorage), as ISOMER_FRESH's default has the other launchers start.
//
// `--strict` fails a page for what a visitor would meet as well: a file it
// asked for and didn't get (a status of 400 or more, or no answer), a picture
// that didn't load, a page that is wider than its window, and a link to a page of the
// site that isn't there. A width under 500 is then a phone's, its viewport
// `<meta>` honoured.
//
// `--input` has the page ask for real key presses and clicks, which a script
// can't make: it puts them into `window.browserInput`, each `["key",
// "Shift+Tab"]`, `["hold", " "]` (pressed, repeated twice and let go) or
// `["click", x, y]`, and `window.browserInputDone()` is called after each.
//
// `--cross-origin-isolated` serves the site with COOP same-origin and COEP
// credentialless (or the embedder policy given: require-corp), as a page
// with threads (a shared memory, SharedArrayBuffer) needs.
//
// For comparing two renderings of a site (the web's DOM renderer against
// React's, story by story): `--dom` also writes each page's DOM beside its
// picture (<out>.dom.txt: elements with their attributes and inline style
// declarations sorted, and their text, one a line, indented by depth), and
// `--reference <dir>` compares each picture with the one of the same name
// there, in Chrome's own canvas, printing how many pixels differ
// ("browser_check: <name>: N pixels differ"; a different size counts every
// pixel) and writing <out>.diff.txt with the count. Neither fails the run.
import BrowserDriving
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

struct Options {
    var site = ""
    var chrome = ProcessInfo.processInfo.environment["CHROME"] ?? ""
    var width = 1280
    var height = 800
    var until = "document.readyState === 'complete'"
    var timeout = 60.0
    var settle = 2.0
    var flags: [String] = []
    var allowErrors = false
    var strict = false
    var hold = false
    var input = false
    var requests = ""
    var dom = false
    var reference = ""
    var pages: [(path: String, out: String)] = []
    /// `--geolocation <latitude>,<longitude>[,<accuracy>]`: the site's
    /// pages are allowed the user's location, and it is this one.
    var geolocation: [Double]? = nil
    /// `--cross-origin-isolated[=<embedder policy>]`: COOP and COEP on
    /// every answer.
    var embedderPolicy: String? = nil

    static func parse(_ arguments: [String]) -> Options {
        var options = Options()
        var rest = arguments[...]
        func value(_ name: String) -> String {
            guard let next = rest.popFirst() else { fail("\(name) needs a value") }
            return next
        }
        while let argument = rest.popFirst() {
            if argument.hasPrefix("--flag=") {
                options.flags.append(String(argument.dropFirst("--flag=".count)))
                continue
            }
            if argument == "--cross-origin-isolated" || argument.hasPrefix("--cross-origin-isolated=") {
                let policy = argument.dropFirst("--cross-origin-isolated".count).drop(while: { $0 == "=" })
                options.embedderPolicy = policy.isEmpty ? "credentialless" : String(policy)
                continue
            }
            switch argument {
            case "--site": options.site = value(argument)
            case "--chrome": options.chrome = value(argument)
            case "--width": options.width = Int(value(argument)) ?? options.width
            case "--height": options.height = Int(value(argument)) ?? options.height
            case "--until": options.until = value(argument)
            case "--timeout": options.timeout = Double(value(argument)) ?? options.timeout
            case "--settle": options.settle = Double(value(argument)) ?? options.settle
            case "--allow-errors": options.allowErrors = true
            case "--strict": options.strict = true
            case "--hold": options.hold = true
            case "--input": options.input = true
            case "--requests": options.requests = value(argument)
            case "--dom": options.dom = true
            case "--reference": options.reference = value(argument)
            case "--geolocation":
                let parts = value(argument).split(separator: ",").compactMap { Double($0) }
                guard parts.count == 2 || parts.count == 3 else {
                    FileHandle.standardError.write(Data("browser_check: --geolocation <latitude>,<longitude>[,<accuracy>]\n".utf8))
                    exit(2)
                }
                options.geolocation = parts
            case "--page":
                let page = value(argument)
                guard let equals = page.lastIndex(of: "=") else { fail("--page wants <path>=<out.png>: \(page)") }
                options.pages.append((String(page[..<equals]), String(page[page.index(after: equals)...])))
            default: fail("unknown argument \(argument)")
            }
        }
        if options.site.isEmpty || options.pages.isEmpty { fail("usage: browser_check --site <dir> --page <path>=<out.png>…") }
        if options.chrome.isEmpty { fail("no Chrome: --chrome <path> or CHROME") }
        return options
    }
}

// MARK: The run

BrowserDriving.tool = "browser_check"

// A write to a Chrome that went away fails rather than ends the run.
signal(SIGPIPE, SIG_IGN)

/// --hold's end: set by SIGTERM or SIGINT.
enum Held {
    nonisolated(unsafe) static var stopping: sig_atomic_t = 0
}
signal(SIGTERM) { _ in Held.stopping = 1 }
signal(SIGINT) { _ in Held.stopping = 1 }
let options = Options.parse(Array(CommandLine.arguments.dropFirst()))
let server = SiteServer(
    root: URL(fileURLWithPath: options.site),
    headers: options.embedderPolicy.map { SiteServer.crossOriginIsolation(embedder: $0) } ?? [])
server.start()
let profile = FileManager.default.temporaryDirectory.appendingPathComponent("browser-check-\(getpid())").path
try? FileManager.default.createDirectory(atPath: profile, withIntermediateDirectories: true)
let chrome = Chrome(path: options.chrome, profile: profile, width: options.width, height: options.height, flags: options.flags)
var failures: [String] = []

func finish() -> Never {
    chrome.stop()
    try? FileManager.default.removeItem(atPath: profile)
    if failures.isEmpty {
        try? FileManager.default.removeItem(atPath: chrome.logPath)
        print("browser_check: \(options.pages.count) page(s) loaded and pictured")
        exit(0)
    }
    for failure in failures { log("FAILED: \(failure)") }
    if let output = try? String(contentsOfFile: chrome.logPath, encoding: .utf8) {
        log("Chrome's last output:\n" + output.split(separator: "\n").suffix(30).joined(separator: "\n"))
    }
    try? FileManager.default.removeItem(atPath: chrome.logPath)
    exit(1)
}

guard let target = chrome.send("Target.createTarget", ["url": "about:blank"], timeout: 60)?["targetId"] as? String,
      let session = chrome.send("Target.attachToTarget", ["targetId": target, "flatten": true])?["sessionId"] as? String
else {
    failures.append("Chrome never answered (\(options.chrome))")
    finish()
}
chrome.send("Page.enable", session: session)
chrome.send("Runtime.enable", session: session)
if options.strict { chrome.send("Network.enable", session: session) }
chrome.send("Emulation.setDeviceMetricsOverride",
            ["width": options.width, "height": options.height, "deviceScaleFactor": 1, "mobile": options.strict && options.width < 500],
            session: session)
chrome.send("Emulation.setEmulatedMedia", ["features": [["name": "prefers-color-scheme", "value": "light"]]], session: session)
// The user's location, allowed for the site's origin (without it, Chrome's
// headless prompt is dismissed: the page is denied).
if let geolocation = options.geolocation {
    chrome.send("Browser.grantPermissions", ["permissions": ["geolocation"], "origin": "http://127.0.0.1:\(server.port)"])
    chrome.send("Emulation.setGeolocationOverride",
                ["latitude": geolocation[0], "longitude": geolocation[1], "accuracy": geolocation.count > 2 ? geolocation[2] : 5],
                session: session)
}

/// What each request under way asks for, by Chrome's id: a failed one's event
/// has the id alone.
var requested: [String: String] = [:]

/// The page's console and exceptions since the last call, printed; the
/// errors among them returned, and with --strict the files that didn't come.
func drainConsole(_ name: String) -> [String] {
    var errors: [String] = []
    for event in chrome.takeEvents() {
        guard let method = event["method"] as? String, let params = event["params"] as? [String: Any] else { continue }
        if method == "Runtime.consoleAPICalled" {
            let type = params["type"] as? String ?? "log"
            let text = (params["args"] as? [[String: Any]] ?? []).map { "\($0["value"] ?? $0["description"] ?? "")" }.joined(separator: " ")
            print("[\(name)] [\(type)] \(text)")
            if type == "error" { errors.append("console error: \(text)") }
        } else if method == "Runtime.exceptionThrown" {
            let details = params["exceptionDetails"] as? [String: Any] ?? [:]
            let exception = (details["exception"] as? [String: Any])?["description"] ?? details["text"] ?? "?"
            print("[\(name)] [exception] \(exception)")
            errors.append("exception: \(exception)")
        } else if method == "Network.requestWillBeSent", let id = params["requestId"] as? String {
            requested[id] = (params["request"] as? [String: Any])?["url"] as? String
        } else if method == "Network.responseReceived", let response = params["response"] as? [String: Any],
                  let status = (response["status"] as? NSNumber)?.intValue, status >= 400 {
            errors.append("missing: \(status) for \(response["url"] ?? "?")")
        } else if method == "Network.loadingFailed", (params["canceled"] as? Bool) != true {
            let url = (params["requestId"] as? String).flatMap { requested[$0] } ?? "?"
            errors.append("missing: \(params["errorText"] ?? "no answer") for \(url)")
        }
    }
    return errors
}

/// The page's DOM as text, one line an element or text: the tag, its
/// attributes sorted (the inline style apart, its declarations sorted), then
/// its children indented. Scripts and the injected stylesheets' text are
/// left out; what differs between two renderers of one tree shows as a line.
let domDump = #"""
(() => {
  const out = [];
  const walk = (node, depth) => {
    const pad = "  ".repeat(depth);
    if (node.nodeType === 3) {
      const text = node.textContent.replace(/\s+/g, " ").trim();
      if (text) out.push(pad + JSON.stringify(text));
      return;
    }
    if (node.nodeType !== 1) return;
    const tag = node.tagName.toLowerCase();
    if (tag === "script" || tag === "style") { out.push(pad + "<" + tag + ">"); return; }
    const attributes = [...node.attributes].filter(a => a.name !== "style")
      .map(a => a.name + "=" + JSON.stringify(a.value)).sort();
    const style = node.getAttribute("style");
    if (style) {
      const declarations = [];
      for (let i = 0; i < node.style.length; i++) {
        const name = node.style[i];
        declarations.push(name + ": " + node.style.getPropertyValue(name));
      }
      attributes.push("style={" + declarations.sort().join("; ") + "}");
    }
    out.push(pad + "<" + tag + (attributes.length ? " " + attributes.join(" ") : "") + ">");
    for (const child of node.childNodes) walk(child, depth + 1);
  };
  walk(document.body, 0);
  return out.join("\n") + "\n";
})()
"""#

/// What --strict looks for in the page itself, a line each: sideways
/// scrolling, pictures that didn't load, links to pages the site hasn't got.
let visitorsLook = #"""
(async () => {
  const found = [];
  // The page itself, and what scrolls in its place: an app's scroll view as
  // wide as the window. (Hidden overflow of the page counts: it is cut off.)
  const pageWide = [...document.querySelectorAll("*")].filter((element) => {
    if (element === document.documentElement || element === document.body) return true;
    return element.clientWidth >= document.documentElement.clientWidth - 40 &&
      /auto|scroll/.test(getComputedStyle(element).overflowY);
  });
  const over = Math.max(...pageWide.map((element) => element.scrollWidth - element.clientWidth));
  if (over > 0) found.push("sideways: the page is " + over + " points wider than its window");
  for (const image of document.images) {
    if (image.complete && !image.naturalWidth && image.getAttribute("src")) found.push("picture: " + image.src.slice(0, 200) + " didn't load");
  }
  const links = new Set([...document.querySelectorAll("a[href]")].map((a) => a.href.split("#")[0])
    .filter((href) => href.startsWith(location.origin + "/")));
  await Promise.all([...links].map(async (href) => {
    const status = await fetch(href, { method: "HEAD" }).then((answer) => answer.status, () => 0);
    if (status !== 200) found.push("link: " + status + " for " + href);
  }));
  return found.join("\n");
})()
"""#

/// Chrome's names for the keys that aren't their own character: its code, and
/// what it types.
let keyNames: [String: (code: Int, text: String?)] = [
    "Enter": (13, "\r"), "Escape": (27, nil), "Tab": (9, nil), " ": (32, " "), "Backspace": (8, nil),
    "ArrowLeft": (37, nil), "ArrowUp": (38, nil), "ArrowRight": (39, nil), "ArrowDown": (40, nil),
]

/// The next key or click the page asked for (`--input`); false where it asked
/// for none.
func pressNext(session: String) -> Bool {
    let taken = chrome.send("Runtime.evaluate", ["expression": "(window.browserInput || []).shift()", "returnByValue": true], session: session)
    guard let asked = (taken?["result"] as? [String: Any])?["value"] as? [Any], let kind = asked.first as? String else { return false }
    if kind == "click", asked.count == 3, let x = (asked[1] as? NSNumber)?.doubleValue, let y = (asked[2] as? NSNumber)?.doubleValue {
        for type in ["mousePressed", "mouseReleased"] {
            chrome.send("Input.dispatchMouseEvent", ["type": type, "x": x, "y": y, "button": "left", "clickCount": 1], session: session)
        }
    } else if kind == "key" || kind == "hold", asked.count == 2, let name = asked[1] as? String {
        let parts = name.split(separator: "+").map(String.init), key = parts.last ?? name
        var modifiers = 0
        for (bit, modifier) in ["Alt", "Control", "Meta", "Shift"].enumerated() where parts.dropLast().contains(modifier) { modifiers |= 1 << bit }
        let known = keyNames[key]
        let code = known?.code ?? key.uppercased().unicodeScalars.first.map { Int($0.value) } ?? 0
        var event: [String: Any] = ["key": key, "windowsVirtualKeyCode": code, "modifiers": modifiers]
        let text = known.map(\.text) ?? key
        for type in kind == "hold" ? ["keyDown", "repeat", "repeat", "keyUp"] : ["keyDown", "keyUp"] {
            event["type"] = type == "repeat" ? "keyDown" : type
            event["autoRepeat"] = type == "repeat"
            event["text"] = type == "keyUp" || modifiers & 7 != 0 ? nil : text
            chrome.send("Input.dispatchKeyEvent", event, session: session)
        }
    } else {
        failures.append("--input: \(asked) is no key and no click")
    }
    chrome.send("Runtime.evaluate", ["expression": "window.browserInputDone()"], session: session)
    return true
}

/// How many pixels of two PNGs differ, counted in the page's canvas (no PNG
/// decoder here off Apple's platforms); every pixel of the larger when their
/// sizes differ.
func differingPixels(_ a: Data, _ b: Data, session: String) -> Int? {
    let expression = """
    (async () => {
      const load = (b64) => new Promise((resolve, reject) => {
        const image = new Image();
        image.onload = () => resolve(image);
        image.onerror = reject;
        image.src = "data:image/png;base64," + b64;
      });
      const [a, b] = await Promise.all([load("\(a.base64EncodedString())"), load("\(b.base64EncodedString())")]);
      if (a.width !== b.width || a.height !== b.height) return Math.max(a.width * a.height, b.width * b.height);
      const pixels = (image) => {
        const canvas = document.createElement("canvas");
        canvas.width = image.width;
        canvas.height = image.height;
        const context = canvas.getContext("2d");
        context.drawImage(image, 0, 0);
        return context.getImageData(0, 0, image.width, image.height).data;
      };
      const pa = pixels(a), pb = pixels(b);
      let changed = 0;
      for (let i = 0; i < pa.length; i += 4) {
        if (pa[i] !== pb[i] || pa[i + 1] !== pb[i + 1] || pa[i + 2] !== pb[i + 2] || pa[i + 3] !== pb[i + 3]) changed++;
      }
      return changed;
    })()
    """
    let result = chrome.send("Runtime.evaluate", ["expression": expression, "awaitPromise": true, "returnByValue": true],
                             session: session, timeout: 60)
    return ((result?["result"] as? [String: Any])?["value"] as? NSNumber)?.intValue
}

/// A picture's page held still: its animations off (a style), then two
/// frames so the page draws without them.
let freezePage = """
    (() => {
      const style = document.createElement("style");
      style.id = "__isomer_freeze";
      style.textContent = "*, *::before, *::after { animation: none !important; transition: none !important; caret-color: transparent !important; }";
      document.head.appendChild(style);
      for (const animation of document.getAnimations()) { try { animation.cancel(); } catch (_) {} }
      return new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(true))));
    })()
    """
/// And free again.
let thawPage = "document.getElementById('__isomer_freeze')?.remove()"

for page in options.pages {
    let url = "http://127.0.0.1:\(server.port)/" + page.path.drop(while: { $0 == "/" })
    let name = page.out.isEmpty ? page.path : URL(fileURLWithPath: page.out).deletingPathExtension().lastPathComponent
    log("\(name): \(url)")
    _ = chrome.send("Page.navigate", ["url": url], session: session)
    let deadline = Date().addingTimeInterval(options.timeout)
    var ready = false
    while Date() < deadline {
        if options.input, pressNext(session: session) { continue }
        let result = chrome.send("Runtime.evaluate", ["expression": "Boolean(\(options.until))", "returnByValue": true], session: session)
        if ((result?["result"] as? [String: Any])?["value"] as? Bool) == true {
            ready = true
            break
        }
        usleep(250_000)
    }
    if !ready { failures.append("\(name): not ready in \(Int(options.timeout)) s (\(options.until))") }
    usleep(useconds_t(options.settle * 1_000_000))
    if page.out.isEmpty {
        // No picture asked for.
    } else if let data = (chrome.send("Page.captureScreenshot", ["format": "png"], session: session)?["data"] as? String)
        .flatMap({ Data(base64Encoded: $0) }) {
        let out = URL(fileURLWithPath: page.out)
        try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try data.write(to: out) } catch { failures.append("\(name): \(error)") }
        if !options.reference.isEmpty {
            let reference = URL(fileURLWithPath: options.reference).appendingPathComponent(out.lastPathComponent)
            if let other = try? Data(contentsOf: reference) {
                let changed = differingPixels(data, other, session: session)
                print("browser_check: \(name): \(changed.map(String.init) ?? "?") pixels differ")
                try? Data("\(changed.map(String.init) ?? "?")\n".utf8).write(to: out.appendingPathExtension("diff.txt"))
            } else {
                print("browser_check: \(name): no reference \(reference.path)")
            }
        }
    } else {
        failures.append("\(name): no picture")
    }
    if options.dom, !page.out.isEmpty {
        let result = chrome.send("Runtime.evaluate", ["expression": domDump, "returnByValue": true], session: session)
        if let text = (result?["result"] as? [String: Any])?["value"] as? String {
            try? Data(text.utf8).write(to: URL(fileURLWithPath: page.out).appendingPathExtension("dom.txt"))
        } else {
            print("browser_check: \(name): no DOM")
        }
    }
    var errors = drainConsole(name)
    if options.strict {
        let result = chrome.send("Runtime.evaluate", ["expression": visitorsLook, "awaitPromise": true, "returnByValue": true],
                                 session: session, timeout: 60)
        if let found = (result?["result"] as? [String: Any])?["value"] as? String {
            errors += found.split(separator: "\n").map(String.init)
        } else {
            errors.append("strict: the page couldn't be looked at")
        }
        // The look's own requests: a missing link is said once.
        _ = chrome.takeEvents()
    }
    let counted = errors.filter { options.allowErrors ? !$0.hasPrefix("console") : true }
    failures += counted.map { "\(name): \($0)" }
}
if options.hold, let last = options.pages.last {
    let name = URL(fileURLWithPath: last.out).deletingPathExtension().lastPathComponent
    log("\(name): held open until stopped")
    while Held.stopping == 0 {
        usleep(50_000)
        // The test done with the app (HeadlessApp's quit: a `stop` file).
        if !options.requests.isEmpty, FileManager.default.fileExists(atPath: options.requests + "/stop") { break }
        // A test's pictures, as asked.
        if !options.requests.isEmpty,
           let names = try? FileManager.default.contentsOfDirectory(atPath: options.requests) {
            for request in names.sorted() where request.hasSuffix(".request") {
                let path = options.requests + "/" + request
                // Its first line (the rest says what the app is, for
                // launchers that turn a picture: a page has nothing to turn).
                guard let target = (try? String(contentsOfFile: path, encoding: .utf8))?
                    .split(whereSeparator: \.isNewline).first.map(String.init) else { continue }
                // A scene's phase (HeadlessApp's `scene`): not the page's to
                // move; removed unanswered, the test's driver moves it.
                if target.hasPrefix("scene:") {
                    try? FileManager.default.removeItem(atPath: path)
                    continue
                }
                // The page's own animations (CSS ones, the Web Animations
                // a renderer runs: a spinner, a transition) held still
                // while it is pictured, as the app's driver holds the
                // runtime's (docs/drive.md, "Pictures"): each shown as
                // without its animation, the same in every run.
                _ = chrome.send("Runtime.evaluate", ["expression": freezePage, "awaitPromise": true], session: session)
                if let data = (chrome.send("Page.captureScreenshot", ["format": "png"], session: session)?["data"] as? String)
                    .flatMap({ Data(base64Encoded: $0) }) {
                    try? data.write(to: URL(fileURLWithPath: target.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                _ = chrome.send("Runtime.evaluate", ["expression": thawPage], session: session)
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        let errors = drainConsole(name)
        failures += errors.filter { options.allowErrors ? $0.hasPrefix("exception") : true }.map { "\(name): \($0)" }
    }
}
finish()
