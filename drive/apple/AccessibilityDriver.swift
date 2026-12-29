// The driver of an app on Apple's SwiftUI (iOS, macOS), built in with
// --@isomer//drive:headful: the app's screen read through its accessibility
// tree, in process, and used through it (activate, press, select, a text
// field's value, increment, escape), as headless.proto's commands drive an
// Isomer app through its runtime (drive/driver). The same names on the
// screen (`button-3`, `text-2`), the same answers, so one test drives either.
//
// When the app is launched with ISO_DRIVER=<ws://… a hub or a test's own>
// (simctl's SIMCTL_CHILD_ISO_DRIVER, a Mac app's environment), it dials out
// once it runs (iso_apple_drive_attach.c starts it) and is driven over that
// connection (session_service.proto's Driver.Attach), through Foundation's
// URLSession. ISO_DRIVER_TOKEN is the hub's token, if it wants one;
// ISO_DRIVER_NAME the name the hub knows the app by. Launched without it, the
// app dials the iso CLI's hub on its machine (IsomerDriving), as `ios` or
// `macos`.
//
// Each platform reads the tree its way (an extension of the driver a file):
// iOS walks UIKit's accessibility containers (UIKitAccessibility.swift) once
// SwiftUI's elements are on (libAccessibility's
// _AXSApplicationAccessibilitySetEnabled, as accessibility snapshot tests
// do); the Mac asks its own process as an accessibility client would
// (AXClientAccessibility.swift, AXUIElement off the main thread, which
// answers). A build for driving, never a release.

import Foundation
import IsomerServing
import IsomerWire

/// One frame as the accessibility tree has it.
struct AccessibilityScreen {
    struct Element {
        var role: String
        var label: String
        var id: String?
        var value: String?
        var options: [String] = []
        var name = ""
        /// The element itself: a view or an accessibility element (iOS), an
        /// AXUIElement (the Mac).
        var object: AnyObject
        /// What the tree has it as (its class, its accessibility role).
        var kind = ""
        /// What `inspect` shows beside it: its frame, traits, role, hint.
        var params: [String: String] = [:]
        /// Listed, but takes no input (UIKit's notEnabled trait, AXEnabled
        /// false): a tap on it fails, as Isomer's driver's does.
        var disabled = false
    }

    struct Text {
        var text: String
        var object: AnyObject
        var kind = ""
        var params: [String: String] = [:]
        /// Its accessibility identifier: a list's row of texts takes it.
        var id: String?
    }

    var texts: [Text] = []
    var elements: [Element] = []
    var presented: [(style: String, title: String, message: String)] = []

    /// A frame as `inspect` shows it (`x y width height`, in points); a
    /// frame that is null or infinite (an element UIKit places nowhere) as
    /// "none", where converting its numbers to integers would trap.
    static func describe(_ frame: CGRect, separator: String = " ") -> String {
        let numbers = [frame.minX, frame.minY, frame.width, frame.height]
        guard numbers.allSatisfy(\.isFinite) else { return "none" }
        return numbers.map { String(Int($0)) }.joined(separator: separator)
    }

    /// The names: each element's role and its place among that role's.
    mutating func name() {
        var counts: [String: Int] = [:]
        for index in elements.indices {
            let role = elements[index].role
            counts[role, default: 0] += 1
            elements[index].name = "\(role)-\(counts[role]!)"
        }
    }

    mutating func add(_ object: AnyObject, role: String, label: String, value: String? = nil, id: String? = nil,
                      options: [String] = [], kind: String = "", params: [String: String] = [:], disabled: Bool = false) {
        if role == "text" {
            guard !label.isEmpty else { return }
            texts.append(Text(text: label, object: object, kind: kind, params: params, id: id))
            // A text with an identifier is also an element a test finds by
            // it (XCUITest's `staticTexts["id"]`), as Isomer's driver lists
            // a view with an identifier and nothing to use in it.
            if let id {
                elements.append(Element(role: "staticText", label: label, id: id, object: object, kind: kind, params: params))
            }
            return
        }
        elements.append(Element(role: role, label: label, id: id, value: value, options: options, object: object,
                                kind: kind, params: params, disabled: disabled))
    }

    /// A name on the screen (`button-3`, `text-2`): its role and place.
    static func parseName(_ target: String) -> (role: String, number: Int)? {
        guard let dash = target.lastIndex(of: "-"), let number = Int(target[target.index(after: dash)...]), number > 0 else {
            return nil
        }
        let role = String(target[..<dash])
        guard !role.isEmpty, role.allSatisfy(\.isLetter) else { return nil }
        return (role, number)
    }

    /// The element a target names: its name on the screen, its identifier,
    /// its label exactly, then the last whose label holds it.
    func element(_ target: String, roles: Set<String>? = nil) -> Element? {
        if let (role, number) = Self.parseName(target), role.lowercased() != "text" {
            guard let element = elements.filter({ $0.role.lowercased() == role.lowercased() }).dropFirst(number - 1).first
            else { return nil }
            return roles == nil || roles!.contains(element.role) ? element : nil
        }
        let candidates = elements.filter { roles == nil || roles!.contains($0.role) }
        return candidates.first { $0.id == target }
            ?? candidates.last { $0.label == target }
            // A static text (an identified text) only by its words whole.
            ?? candidates.last { $0.role != "staticText" && $0.label.contains(target) }
    }

    /// `tap` on a text (`text-<n>`, or a text's exact words): the button
    /// holding it, else the text's own element (iOS gives a List's rows as
    /// texts that take activation).
    func textTarget(_ target: String) -> Element? {
        let found: Text?
        if let (role, number) = Self.parseName(target), role.lowercased() == "text" {
            found = number <= texts.count ? texts[number - 1] : nil
        } else {
            found = texts.last { $0.text == target }
        }
        guard let found else { return nil }
        if let button = elements.last(where: { $0.role == "button" && $0.label.contains(found.text) }) { return button }
        return Element(role: "text", label: found.text, object: found.object, kind: found.kind, params: found.params)
    }

    var wire: Wire_Screen {
        var screen = Wire_Screen()
        screen.texts = texts.map(\.text)
        screen.elements = elements.map { element in
            var entry = Wire_Element()
            entry.role = element.role
            entry.label = element.label
            if let id = element.id { entry.id = id }
            if let value = element.value { entry.value = value }
            entry.options = element.options
            entry.name = element.name
            entry.disabled = element.disabled
            return entry
        }
        screen.presented = presented.map { presentation in
            var entry = Wire_Presentation()
            entry.style = presentation.style
            entry.title = presentation.title
            entry.message = presentation.message
            return entry
        }
        return screen
    }

    /// `inspect`: an element or a text as the accessibility tree has it.
    func inspection(_ target: String) -> Wire_Inspection? {
        var inspection = Wire_Inspection()
        if let (role, number) = Self.parseName(target), role.lowercased() == "text" {
            guard number <= texts.count else { return nil }
            let text = texts[number - 1]
            inspection.name = "text-\(number)"
            inspection.role = "text"
            inspection.label = text.text
            inspection.kind = text.kind
            inspection.params = text.params
            return inspection
        }
        guard let element = element(target) else { return nil }
        inspection.name = element.name
        inspection.role = element.role
        inspection.label = element.label
        if let id = element.id { inspection.id = id }
        if let value = element.value { inspection.value = value }
        inspection.options = element.options
        inspection.kind = element.kind
        inspection.params = element.params
        // What it takes, as Isomer's driver names it.
        switch element.role {
        case "textField", "slider", "stepper", "picker", "segmented": inspection.actions = ["edit"]
        case "button", "toggle": inspection.actions = ["tap"]
        default: inspection.actions = []
        }
        return inspection
    }
}

/// Drives the app running in this process through its accessibility tree.
/// Each platform's file gives it `screen()`, `transitioning()`, `reveal`, and
/// the actions (`activate`, `type`, `set`, `select`, `swipe`, `back`,
/// `dismiss`, `scene`).
@MainActor
final class AccessibilityDriver {
    var info: Wire_Info
    /// A context menu the driver holds open (the Mac's `longPress`), until a
    /// command other than reading the screen closes it.
    var heldMenu: AnyObject?
    /// Why the last element didn't take its tap, where the platform's file knows.
    var refusal: String?
    /// The screen as it last held still (nil after a wait that ran out).
    var settled: Wire_Screen?

    init() {
        let bundle = Bundle.main
        var info = Wire_Info()
        info.name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ProcessInfo.processInfo.processName
        info.bundleIdentifier = bundle.bundleIdentifier ?? ""
        info.version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        info.platform = Self.platform
        info.renderer = "SwiftUI"
        self.info = info
        Self.enableAccessibility()
    }

    /// Frames until the screen holds still (alike for a quarter of a second, in
    /// three readings at least, or the timeout): animations, transitions and the
    /// app's tasks run meanwhile. By the clock more than by readings: where one
    /// takes long, many of them took seconds, and ran into the timeout.
    /// After an action (`unchanged`: the screen before it), a screen still as
    /// it was is given a while longer to change: what a tap starts may begin
    /// a few turns of the run loop later (a sheet presented from a sheet,
    /// which SwiftUI presents once the one below has settled; Quick Look's
    /// controls), and the answer is the screen it leads to.
    func settle(timeout: Double = 3, after unchanged: AccessibilityScreen? = nil) async -> AccessibilityScreen {
        // What an action starts (a navigation's push, a sheet) begins on the
        // next turns of the run loop: a moment before reading the screen.
        if unchanged != nil { try? await Task.sleep(nanoseconds: 150_000_000) }
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        let before = unchanged?.wire
        func busy() async {
            // A navigation's push or pop, a sheet's coming or going: the
            // screen is the one it ends on.
            while Date() < deadline, transitioning() {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await busy()
        var current = await screen()
        var last = current.wire
        var still = 0, stillSince = Date()
        settled = nil
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if transitioning() {
                await busy()
                still = 0
                stillSince = Date()
            }
            let began = Date()
            current = await screen()
            let reading = current.wire
            if reading == last {
                still += 1
                // Still as it was before the action: up to a second and a
                // half for what it started to show.
                if still >= 3, began.timeIntervalSince(stillSince) >= 0.25,
                   before != reading || Date().timeIntervalSince(start) > 1.5 {
                    settled = reading
                    break
                }
            } else {
                still = 0
                stillSince = Date()
                last = reading
            }
        }
        return current
    }

    /// The screen a command begins on: as the last one left it, if a reading
    /// finds it so (it held still then); else once it holds still.
    func beginning() async -> AccessibilityScreen {
        if let settled, !transitioning() {
            let now = await screen()
            if now.wire == settled { return now }
        }
        return await settle()
    }

    func handle(_ command: Wire_Command) async -> Wire_Answer {
        var error: String?
        var waited: AccessibilityScreen?
        let target = command.target
        // Settled first, but for what doesn't act on what is there.
        let before = ["quit", "thaw"].contains(command.cmd) ? await screen() : await beginning()
        switch command.cmd {
        case "ls", "info", "quit":
            break
        case "freeze":
            // Every animation held still before a picture (docs/drive.md,
            // "Pictures"): the windows' animations removed, none started,
            // spinners stopped where they stand, until `thaw`.
            AnimationFreeze.freeze()
        case "thaw":
            AnimationFreeze.thaw()
        case "inspect":
            if let inspection = before.inspection(target) {
                var answer = Wire_Answer()
                answer.ok = true
                answer.inspection = inspection
                answer.screen = before.wire
                return answer
            }
            error = "no element \(target)"
        case "tap":
            // A button (or toggle) by its name, label or identifier, scrolled
            // to if need be; else a text of exactly those words.
            var element = await reveal(before, { $0.element(target, roles: ["button", "toggle"]) })
            if element == nil { element = await reveal(before, { $0.textTarget(target) }) }
            // Else a segmented control's option by its title (the Mac's
            // segments are its options, not buttons of their own, where a
            // TabView's tabs may be drawn as one).
            let segmented = element == nil ? before.elements.last(where: { $0.role == "segmented" && $0.options.contains(target) }) : nil
            if let segmented {
                error = await select(segmented, target)
            } else if let element, element.disabled {
                error = "\(element.name.isEmpty ? target : element.name) is disabled"
            } else if let element {
                refusal = nil
                if !(await activate(element)) {
                    error = "\(element.name.isEmpty ? target : element.name) didn't take the tap" + (refusal.map { ": \($0)" } ?? "")
                }
            } else {
                error = "no button \(target)"
            }
        case "type":
            if let element = await reveal(before, { $0.element(target, roles: ["textField"]) }) {
                if !(await type(command.text, into: element)) { error = "\(element.name) takes no text" }
            } else {
                error = "no text field \(target)"
            }
        case "set":
            if let element = await reveal(before, { $0.element(target) }) {
                error = await set(element, command.value)
            } else {
                error = "no control \(target)"
            }
        case "select":
            if let element = await reveal(before, { $0.element(target, roles: ["picker", "segmented", "button"]) }) {
                error = await select(element, command.value)
            } else {
                error = "no picker \(target)"
            }
        case "swipe":
            if command.value.isEmpty {
                error = await swipe(before, target, command.direction)
            } else {
                // A row's swipe action, by its title: what the platform's
                // accessibility offers of it (iOS: the row's custom actions).
                error = await swipeAction(before, target, command.value)
            }
        case "longpress":
            error = await longPress(before, target)
        case "scene":
            // The app's scene phase, as leaving it and coming back moves it
            // (each platform's file says how).
            if ["active", "inactive", "background"].contains(command.value) {
                error = await scene(command.value)
            } else {
                error = "scene: active, inactive or background, not \(command.value)"
            }
        case "back":
            if !(await back(before)) { error = "nothing to go back from" }
        case "dismiss":
            if heldMenu != nil {
                // A held menu closes, as Escape closes an open one.
                heldMenu = nil
            } else if before.presented.isEmpty {
                error = "nothing presented"
            } else if !(await dismiss(before)) {
                error = "\(before.presented.last!.style) didn't close"
            }
        case "wait":
            let text = command.text
            let deadline = Date().addingTimeInterval(command.timeout > 0 ? command.timeout : 5)
            var shown = false
            var frame = before
            while true {
                if frame.texts.contains(where: { $0.text.contains(text) })
                    || frame.elements.contains(where: { $0.label.contains(text) || ($0.value ?? "").contains(text) }) {
                    shown = true
                    waited = frame
                    break
                }
                if Date() >= deadline { break }
                frame = await settle(timeout: 0.5)
            }
            if !shown { error = "\(text) didn't show" }
        default:
            error = "unknown command: \(command.cmd)"
        }
        // A held menu stays open for what only reads the screen, and the
        // long press that opened it.
        if !["ls", "info", "inspect", "wait", "quit", "longpress"].contains(command.cmd) { heldMenu = nil }
        var answer = Wire_Answer()
        answer.ok = error == nil
        if let error { answer.error = error }
        // What only reads the screen answers with the reading it made; an
        // action, with the screen it leads to.
        if ["ls", "info", "inspect", "quit"].contains(command.cmd) {
            answer.screen = before.wire
        } else if command.cmd == "wait", let waited {
            answer.screen = waited.wire
        } else if ["freeze", "thaw"].contains(command.cmd) {
            // Neither leads anywhere: no while for something to begin.
            answer.screen = await settle().wire
        } else {
            answer.screen = await settle(after: before).wire
        }
        if command.cmd == "info" { answer.info = info }
        return answer
    }

    /// Dials out to `connection` (a hub, a test) and is driven over it until
    /// the call ends.
    func dialOut(_ connection: any IsomerConnection, context: IsomerCallContext) async throws {
        let call = try await connection.attach(context: context)
        // The hello first: a connection is made as it's written, so with no
        // hub there this fails before anything is read. Reading the screen
        // (every window, every menu opened) on each try kept an app with no
        // hub busy.
        var hello = Wire_Answer()
        hello.ok = true
        hello.info = info
        try await call.write(hello)
        _ = await screen()
        for try await command in call.inbound {
            try await call.write(await handle(command))
            if command.cmd == "quit" { break }
        }
        await call.finish()
    }
}

/// Started once the app runs (iso_apple_drive_attach.c): the app's own
/// driver, for a test bundle hosted in it (IsomerLocalServer, synchronous),
/// and dialled out (IsomerDriving: ISO_DRIVER, else the iso CLI's hub on this
/// machine, which a simulator's apps share), attached again whenever the
/// call ends.
@_cdecl("iso_apple_drive_attach")
public func isoAppleDriveAttach() {
    let environment = ProcessInfo.processInfo.environment
    let driver = MainActor.assumeIsolated {
        let driver = AccessibilityDriver()
        IsomerLocalServer.register(IsomerLocalServer { await driver.handle($0) })
        return driver
    }
    guard let (url, name) = IsomerDriving.destination(environment, platform: AccessibilityDriver.platform) else { return }
    let context = IsomerCallContext.authorized(environment["ISO_DRIVER_TOKEN"], metadata: name.map { ["iso-target": $0] } ?? [:])
    MainActor.assumeIsolated {
        Task { @MainActor in
            // (On standard error, which isn't buffered: an app's log ends
            // with what its driver last said, attached or waiting, however
            // the app was ended.)
            await IsomerDriving.keepAttached(to: url.absoluteString, report: {
                FileHandle.standardError.write(Data("[iso] \($0)\n".utf8))
            }) {
                try await driver.dialOut(IsomerURLSessionConnection(url), context: context)
            }
        }
    }
}
