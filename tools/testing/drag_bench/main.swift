// drag_bench: a drag's frames in headless Chrome, for comparing what a web
// page costs while a finger drags it (benchmarks/README.md, "Drag"). Each
// site is served on a loopback port of its own and opened in a Chrome of its
// own, driven over the DevTools protocol on a pipe (BrowserDriving), and
// dragged back and forth through Chrome's own input pipeline
// (Input.dispatchMouseEvent: the page sees trusted pointer events, coalesced
// to its frames as a real pointer's are), with the CPU slowed to a phone's
// (Emulation.setCPUThrottlingRate) so the work shows in the frames.
//
//   drag_bench --site <name>=<dir>[?<query>] [--site …] [--chrome <path>]
//              [--width 800] [--height 600] [--throttle 4] [--swipes 20]
//              [--swipe-ms 600] [--distance 300] [--until "<js>"] [--json <out>]
//
// For each site, over the whole run (the drags and the settling animations
// after each):
// - frames: the page's animation frames (requestAnimationFrame), their
//   intervals' 50th, 90th and 99th percentiles, and the share longer than
//   1.5 refresh intervals (25 ms: a frame missed);
// - the frames that moved something (those the page changed its DOM
//   before, by a MutationObserver) and the main thread's work per such
//   frame, from Chrome's own counters (Performance.getMetrics): all of it,
//   the script's, style recalculation's and layout's, and how many layouts
//   ran;
// - long tasks (over 50 ms) and their total;
// - an Isomer page's patches: how their ops applied and how many nodes the
//   DOM renderer rendered (`window.__isoPatchStats`), per patch.
// CHROME in the environment names Chrome when `--chrome` doesn't.
import BrowserDriving
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

struct Site {
    var name: String
    var dir: String
    var query: String
}

struct Options {
    var sites: [Site] = []
    var chrome = ProcessInfo.processInfo.environment["CHROME"] ?? ""
    var width = 800
    var height = 600
    var throttle = 4.0
    var swipes = 20
    var swipeMs = 600
    var distance = 300.0
    var until = "window.__benchReady === true || (!window.__dragCards && window.__isoLastTree !== undefined)"
    var json = ""
    var captures = ""
    var chromeFlags: [String] = []
    var revision = ""

    static func parse(_ arguments: [String]) -> Options {
        var options = Options()
        var rest = arguments[...]
        func value(_ name: String) -> String {
            guard let next = rest.popFirst() else { fail("\(name) needs a value") }
            return next
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--site":
                let text = value(argument)
                guard let equals = text.firstIndex(of: "=") else { fail("--site wants <name>=<dir>[?<query>]: \(text)") }
                let name = String(text[..<equals])
                var dir = String(text[text.index(after: equals)...])
                var query = ""
                if let mark = dir.firstIndex(of: "?") {
                    query = String(dir[dir.index(after: mark)...])
                    dir = String(dir[..<mark])
                }
                options.sites.append(Site(name: name, dir: dir, query: query))
            case "--chrome": options.chrome = value(argument)
            case "--width": options.width = Int(value(argument)) ?? options.width
            case "--height": options.height = Int(value(argument)) ?? options.height
            case "--throttle": options.throttle = Double(value(argument)) ?? options.throttle
            case "--swipes": options.swipes = Int(value(argument)) ?? options.swipes
            case "--swipe-ms": options.swipeMs = Int(value(argument)) ?? options.swipeMs
            case "--distance": options.distance = Double(value(argument)) ?? options.distance
            case "--until": options.until = value(argument)
            case "--captures": options.captures = value(argument)
            case "--chrome-flag": options.chromeFlags.append(value(argument))
            case "--revision": options.revision = value(argument)
            case "--json": options.json = value(argument)
            default: fail("unknown argument \(argument)")
            }
        }
        if options.sites.isEmpty { fail("usage: drag_bench --site <name>=<dir>[?<query>] [--site …]") }
        if options.chrome.isEmpty { fail("no Chrome: --chrome <path> or CHROME") }
        return options
    }
}

BrowserDriving.tool = "drag_bench"
signal(SIGPIPE, SIG_IGN)
let options = Options.parse(Array(CommandLine.arguments.dropFirst()))

/// Installed in the page before the drag: its frames, its long tasks.
let recorder = """
    (() => {
      if (window.__bench && window.__bench.start) return true;
      const b = window.__bench = { frames: [], long: [], on: false, moved: 0, dirty: false };
      new MutationObserver(() => { b.dirty = true; })
        .observe(document.documentElement, { attributes: true, childList: true, characterData: true, subtree: true });
      const gpu = window.__dragCards?.rendererName === "webGPU";
      let submitted = window.__dragCards?.submissions;
      const tick = (t) => {
        if (gpu) {
          b.dirty = window.__dragCards.submissions !== submitted;
          submitted = window.__dragCards.submissions;
        }
        if (b.on) { b.frames.push(t); if (b.dirty) b.moved += 1; }
        b.dirty = false;
        requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
      try {
        new PerformanceObserver((list) => { if (b.on) for (const e of list.getEntries()) b.long.push(e.duration); })
          .observe({ type: "longtask" });
      } catch (_) {}
      b.start = () => { b.frames = []; b.long = []; b.moved = 0; b.on = true; };
      b.stop = () => { b.on = false; return JSON.stringify({ frames: b.frames, long: b.long, moved: b.moved }); };
      return true;
    })()
    """

func percentile(_ sorted: [Double], _ p: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let index = min(sorted.count - 1, max(0, Int((p / 100 * Double(sorted.count)).rounded(.up)) - 1))
    return sorted[index]
}

func format(_ value: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", value) }

struct Result {
    var name = ""
    var frames = 0
    var p50 = 0.0, p90 = 0.0, p99 = 0.0
    var janky = 0.0
    var taskPerFrame = 0.0, scriptPerFrame = 0.0, stylePerFrame = 0.0, layoutPerFrame = 0.0
    var layoutsPerFrame = 0.0, stylesPerFrame = 0.0
    var longTasks = 0
    var longTotal = 0.0
    var patches = 0
    var opsPerPatch: [String: Double] = [:]
    var nodesPerPatch = 0.0
    var moved = 0
    var frameMsPerPatch = 0.0
    var hostMsPerPatch = 0.0
    var treeNodes = 0
    var environment: [String: Any] = [:]

    var json: [String: Any] {
        [
            "environment": environment, "name": name, "frames": frames, "frames_moved": moved, "interval_p50_ms": p50, "interval_p90_ms": p90, "interval_p99_ms": p99,
            "janky_share": janky, "main_thread_ms_per_frame": taskPerFrame, "script_ms_per_frame": scriptPerFrame,
            "style_ms_per_frame": stylePerFrame, "layout_ms_per_frame": layoutPerFrame,
            "layouts_per_frame": layoutsPerFrame, "style_recalcs_per_frame": stylesPerFrame,
            "long_tasks": longTasks, "long_tasks_ms": longTotal, "patches": patches,
            "ops_per_patch": opsPerPatch, "nodes_rendered_per_patch": nodesPerPatch,
            "runtime_frame_ms_per_patch": frameMsPerPatch, "host_ms_per_patch": hostMsPerPatch, "tree_nodes": treeNodes,
        ]
    }
}

func run(_ site: Site, index: Int) -> Result {
    let server = SiteServer(root: URL(fileURLWithPath: site.dir))
    server.start()
    let profile = FileManager.default.temporaryDirectory.appendingPathComponent("drag-bench-\(getpid())-\(index)").path
    try? FileManager.default.createDirectory(atPath: profile, withIntermediateDirectories: true)
    let chrome = Chrome(path: options.chrome, profile: profile, width: options.width, height: options.height, flags: options.chromeFlags)
    defer {
        chrome.stop()
        try? FileManager.default.removeItem(atPath: profile)
        try? FileManager.default.removeItem(atPath: chrome.logPath)
    }
    guard let target = chrome.send("Target.createTarget", ["url": "about:blank"], timeout: 60)?["targetId"] as? String,
          let session = chrome.send("Target.attachToTarget", ["targetId": target, "flatten": true])?["sessionId"] as? String
    else { fail("\(site.name): Chrome never answered (\(options.chrome))") }
    func evaluate(_ expression: String, timeout: Double = 30) -> Any? {
        let result = chrome.send("Runtime.evaluate", ["expression": expression, "awaitPromise": true, "returnByValue": true],
                                 session: session, timeout: timeout)
        return (result?["result"] as? [String: Any])?["value"]
    }
    func metrics() -> [String: Double] {
        let list = chrome.send("Performance.getMetrics", session: session)?["metrics"] as? [[String: Any]] ?? []
        var out: [String: Double] = [:]
        for metric in list {
            if let name = metric["name"] as? String, let value = (metric["value"] as? NSNumber)?.doubleValue { out[name] = value }
        }
        return out
    }
    func stats() -> [String: Double] {
        guard let text = evaluate("JSON.stringify(window.__isoPatchStats || {})") as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [:] }
        return object.compactMapValues { ($0 as? NSNumber)?.doubleValue }
    }

    func capture(_ phase: String) {
        guard !options.captures.isEmpty else { return }
        let directory = URL(fileURLWithPath: options.captures, isDirectory: true)
        guard let png = chrome.send("Page.captureScreenshot", ["format": "png"], session: session)?["data"] as? String,
              let data = Data(base64Encoded: png), !data.isEmpty else { fail("Could not capture \(site.name)") }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appendingPathComponent("\(index)-\(phase).png"), options: .atomic)
        } catch { fail("Writing screenshot: \(error)") }
    }
    chrome.send("Page.enable", session: session)
    chrome.send("Emulation.setLocaleOverride", ["locale": "en_US"], session: session)
    chrome.send("Emulation.setTimezoneOverride", ["timezoneId": "UTC"], session: session)
    chrome.send("Runtime.enable", session: session)
    chrome.send("Emulation.setDeviceMetricsOverride",
                ["width": options.width, "height": options.height, "deviceScaleFactor": 1, "mobile": false], session: session)
    chrome.send("Emulation.setEmulatedMedia", ["features": [["name": "prefers-color-scheme", "value": "light"]]], session: session)
    let url = "http://127.0.0.1:\(server.port)/index.html" + (site.query.isEmpty ? "" : "?" + site.query)
    log("\(site.name): \(url)")
    chrome.send("Page.navigate", ["url": url], session: session)
    let deadline = Date().addingTimeInterval(90)
    while (evaluate("Boolean(\(options.until))") as? Bool) != true {
        if Date() > deadline { fail("\(site.name): not ready in 90 s (\(options.until))") }
        usleep(250_000)
    }
    usleep(1_500_000)
    // An Isomer page's tree: how many nodes a frame that rendered all of
    // them would render.
    let treeNodes = (evaluate("""
        (() => { const t = window.__isoLastTree; if (!t) return 0; let c = 0;
          const walk = (n) => { c += 1; (n.ch || []).forEach(walk); }; walk(JSON.parse(t)); return c; })()
        """) as? NSNumber)?.intValue ?? 0
    capture("initial")
    var environment = evaluate("""
        ({ browser: navigator.userAgent, width: innerWidth, height: innerHeight,
           scale: devicePixelRatio, locale: Intl.DateTimeFormat().resolvedOptions().locale,
           renderer: window.__dragCards?.rendererName, startup_ms: window.__dragCards?.startupMs })
        """) as? [String: Any] ?? [:]
    environment["query"] = site.query
    if let gpu = chrome.send("SystemInfo.getInfo")?["gpu"] as? [String: Any] {
        environment["devices"] = gpu["devices"]
    }
    _ = evaluate(recorder)
    chrome.send("Performance.enable", ["timeDomain": "timeTicks"], session: session)
    if options.throttle > 1 { chrome.send("Emulation.setCPUThrottlingRate", ["rate": options.throttle], session: session) }
    usleep(500_000)

    let before = metrics()
    let statsBefore = stats()
    _ = evaluate("window.__bench.start()")
    let centerX = Double(options.width) / 2, centerY = Double(options.height) / 2
    let step = 0.008
    let moves = max(2, options.swipeMs / 8)
    for swipe in 0..<options.swipes {
        // Leftward first (to the next card), then back.
        let direction = swipe % 2 == 0 ? -1.0 : 1.0
        let fromX = centerX - direction * options.distance / 2
        // A selection left by the last drag (a page that lets a mouse's drag
        // select its text) would be dragged away by the browser itself.
        _ = evaluate("getSelection().removeAllRanges()")
        chrome.send("Input.dispatchMouseEvent",
                    ["type": "mousePressed", "x": fromX, "y": centerY, "button": "left", "buttons": 1, "clickCount": 1], session: session)
        let start = Date()
        for move in 1...moves {
            let x = fromX + direction * options.distance * Double(move) / Double(moves)
            chrome.send("Input.dispatchMouseEvent",
                        ["type": "mouseMoved", "x": x, "y": centerY, "button": "left", "buttons": 1], session: session)
            let next = start.addingTimeInterval(step * Double(move))
            let wait = next.timeIntervalSinceNow
            if wait > 0 { usleep(useconds_t(wait * 1_000_000)) }
        }
        chrome.send("Input.dispatchMouseEvent",
                    ["type": "mouseReleased", "x": fromX + direction * options.distance, "y": centerY, "button": "left", "buttons": 0,
                     "clickCount": 1], session: session)
        // The settling animation (a quarter of a second) and a little rest.
        usleep(450_000)
        // DRAG_BENCH_TRACE: each swipe's patches so far, to see that every
        // swipe reached the page.
        if ProcessInfo.processInfo.environment["DRAG_BENCH_TRACE"] != nil {
            log("\(site.name): swipe \(swipe + 1): \(stats())")
        }
    }
    let recorded = evaluate("window.__bench.stop()") as? String ?? "{}"
    let after = metrics()
    let statsAfter = stats()
    chrome.send("Emulation.setCPUThrottlingRate", ["rate": 1], session: session)

    capture("settled")
    let object = (try? JSONSerialization.jsonObject(with: Data(recorded.utf8)) as? [String: Any]) ?? [:]
    let times = (object["frames"] as? [NSNumber] ?? []).map(\.doubleValue)
    let long = (object["long"] as? [NSNumber] ?? []).map(\.doubleValue)
    var intervals: [Double] = []
    if times.count > 1 { for i in 1..<times.count { intervals.append(times[i] - times[i - 1]) } }
    let sorted = intervals.sorted()
    var result = Result()
    result.name = site.name
    result.environment = environment
    result.treeNodes = treeNodes
    result.frames = times.count
    result.p50 = percentile(sorted, 50)
    result.p90 = percentile(sorted, 90)
    result.p99 = percentile(sorted, 99)
    result.janky = intervals.isEmpty ? 0 : Double(intervals.filter { $0 > 25 }.count) / Double(intervals.count)
    result.moved = (object["moved"] as? NSNumber)?.intValue ?? 0
    if environment["renderer"] != nil && (result.moved == 0 || intervals.isEmpty) {
        fail("\(site.name): no renderer activity during the drag")
    }
    let frames = Double(max(1, result.moved))
    func delta(_ name: String) -> Double { (after[name] ?? 0) - (before[name] ?? 0) }
    result.taskPerFrame = delta("TaskDuration") * 1000 / frames
    result.scriptPerFrame = delta("ScriptDuration") * 1000 / frames
    result.stylePerFrame = delta("RecalcStyleDuration") * 1000 / frames
    result.layoutPerFrame = delta("LayoutDuration") * 1000 / frames
    result.layoutsPerFrame = delta("LayoutCount") / frames
    result.stylesPerFrame = delta("RecalcStyleCount") / frames
    result.longTasks = long.count
    result.longTotal = long.reduce(0, +)
    if let patchesBefore = statsBefore["patches"], let patchesAfter = statsAfter["patches"] {
        let patches = patchesAfter - patchesBefore
        result.patches = Int(patches)
        if patches > 0 {
            for key in ["same", "layer", "other"] where statsAfter[key] != nil {
                result.opsPerPatch[key] = ((statsAfter[key] ?? 0) - (statsBefore[key] ?? 0)) / patches
            }
            result.nodesPerPatch = ((statsAfter["nodes"] ?? 0) - (statsBefore["nodes"] ?? 0)) / patches
            result.frameMsPerPatch = ((statsAfter["frameMs"] ?? 0) - (statsBefore["frameMs"] ?? 0)) / patches
            result.hostMsPerPatch = ((statsAfter["hostMs"] ?? 0) - (statsBefore["hostMs"] ?? 0)) / patches
        }
    }
    return result
}

var results: [Result] = []
for (index, site) in options.sites.enumerated() {
    results.append(run(site, index: index))
}

print("CPU slowed \(format(options.throttle, 0))x; \(options.swipes) swipes of \(options.swipeMs) ms, \(Int(options.distance)) px; work per frame that moved, ms")
print("| Page | frames (moved) | interval p50 / p90 / p99 | janky | main thread | script | style | layout | layouts | long tasks | tree nodes | patch: runtime frame / host ms | patch: ops (same/layer/other), nodes rendered |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
for r in results {
    let times = r.patches == 0 ? "-" : "\(format(r.frameMsPerPatch)) / \(format(r.hostMsPerPatch))"
    let ops = r.patches == 0 || r.opsPerPatch.isEmpty ? "-" : "\(r.patches): \(format(r.opsPerPatch["same"] ?? 0, 1))/\(format(r.opsPerPatch["layer"] ?? 0, 1))/\(format(r.opsPerPatch["other"] ?? 0, 1)), \(format(r.nodesPerPatch, 1))"
    print("| \(r.name) | \(r.frames) (\(r.moved)) | \(format(r.p50, 1)) / \(format(r.p90, 1)) / \(format(r.p99, 1)) | \(format(r.janky * 100, 1))% | \(format(r.taskPerFrame)) | \(format(r.scriptPerFrame)) | \(format(r.stylePerFrame)) | \(format(r.layoutPerFrame)) | \(format(r.layoutsPerFrame)) | \(r.longTasks) (\(Int(r.longTotal)) ms) | \(r.treeNodes) | \(times) | \(ops) |")
}
if !options.json.isEmpty {
    let record: [String: Any] = [
        "revision": options.revision, "chrome_flags": options.chromeFlags,
        "swipes": options.swipes, "swipe_ms": options.swipeMs, "distance": options.distance,
        "throttle": options.throttle, "results": results.map(\.json),
    ]
    do {
        let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: options.json), options: .atomic)
    } catch { fail("Writing results: \(error)") }
}
