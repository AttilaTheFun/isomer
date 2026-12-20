// The Storybook's screens: the stories in a sidebar by area, and a story's
// page beside it (its code, what it does, the code running). Visor's
// two-column shape: a phone shows one column at a time, the sidebar first.
//
// Launch hooks (the process environment natively, a reactor's WASI
// environment, an Android intent's ISO_ extras, the web page's ISO_ query):
// ISO_STORYBOOK_STORY=<id> opens that story; ISO_STORYBOOK_CONTROL=<file> (relative: the home's)
// opens whichever story the file names ("stories": the list, as at
// launch), read four times a second, and
// writes `<file>.shown` with the story once it is open; and the URL
// iso://story/<id> opens one too (Android's VIEW intents): the proof's ways
// through every page without a launch each.

import Foundation
import Isomer
import SwiftUI
#if canImport(Darwin)
import Darwin
#elseif canImport(WASILibc)
import WASILibc
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Android)
import Android
#elseif canImport(ucrt)
import ucrt
#endif

/// A launch-environment variable: the process environment natively, the
/// WASI environment in a reactor.
func launchEnvironment(_ name: String) -> String? {
    guard let value = getenv(name) else { return nil }
    let text = String(cString: value)
    return text.isEmpty ? nil : text
}

/// The Storybook: every story, by area.
public struct StorybookView: View {
    @State private var selection: String?
    @State private var settingsPresented = false
    @State private var rendererChoice: String? = nil
    private let component: String?
    private let active: String?
    private let saved: String?
    private let saveRenderer: ((String) -> Void)?
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @Environment(\.horizontalSizeClass) private var sizeClass

    public init(componentRenderer: String? = nil, activeRenderer: String? = nil,
                next: String? = nil, save: ((String) -> Void)? = nil) {
        component = componentRenderer ?? launchEnvironment("ISOMER_COMPONENT_RENDERER")
        active = activeRenderer ?? launchEnvironment("ISOMER_RENDERER_ACTIVE")
        saved = next ?? launchEnvironment("ISOMER_RENDERER_NEXT")
        saveRenderer = save
        if let id = launchEnvironment("ISO_STORYBOOK_STORY"), StoryCatalog.story(id) != nil {
            _selection = State(initialValue: id)
            _compactColumn = State(initialValue: .detail)
        }
    }

    private var compact: Bool { sizeClass == .compact }

    public var body: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            List(selection: $selection) {
                ForEach(StoryCatalog.areas) { area in
                    Section(area.title) {
                        ForEach(area.stories) { story in
                            Text(story.title)
                                .tag(story.id)
                                .accessibilityIdentifier("story-\(story.id)")
                        }
                    }
                }
            }
            .navigationTitle("Storybook")
            .toolbar {
                if component != nil {
                    ToolbarItem(placement: .navigation) {
                        Button { settingsPresented = true } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .accessibilityIdentifier("storybook-settings")
                    }
                }
            }
        } detail: {
            // The page has its own stack: a story may push a screen.
            NavigationStack {
                if let id = selection, let story = StoryCatalog.story(id) {
                    StoryPage(story: story)
                } else {
                    VStack {
                        Spacer()
                        Text("Pick a story").font(.headline).foregroundColor(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .id(selection)
        }
        // Only a user change writes the preference. A launch override can
        // select a different renderer without becoming the new default.
        .platformCommand("nextRenderer", rendererChoice ?? "")
        .sheet(isPresented: $settingsPresented) {
            if let component, let active {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Settings").font(.title)
                    Text("Running with \(active)")
                    Picker("Renderer on next launch", selection: Binding(
                        get: { rendererChoice ?? (saved == "MetalRenderer" || saved == "metal" ? "metal" : "component") },
                        set: { rendererChoice = $0; saveRenderer?($0) }
                    )) {
                        Text(component).tag("component")
                        Text("MetalRenderer").tag("metal")
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("storybook-renderer")
                    Text("Reload the page or quit and reopen the app to apply your choice.")
                        .foregroundColor(.secondary)
                    Button("Done") { settingsPresented = false }
                }
                .padding()
            }
        }
        .onAppear { openFirstStoryIfWide() }
        .onChange(of: sizeClass) { openFirstStoryIfWide() }
        .task { await followControl() }
        .task { await followOpenRequests() }
        .onOpenURL { url in
            let id = url.path.split(separator: "/").last.map(String.init) ?? ""
            if url.host == "story" { open(id) }
        }
        .onChange(of: selection) { _, value in
            // A phone shows the story picked, and the sidebar again when none is.
            if compact { compactColumn = value == nil ? .sidebar : .detail }
        }
    }

    /// ISO_STORYBOOK_CONTROL: the story its file names, opened as it
    /// changes; `<file>.shown` names it once its page has had a moment to
    /// build. A relative path is the app's home's (an iPhone app's data
    /// container, which the host finds with simctl's get_app_container).
    private func followControl() async {
        guard let named = launchEnvironment("ISO_STORYBOOK_CONTROL") else { return }
        let path = named.hasPrefix("/") ? named : NSHomeDirectory() + "/" + named
        var shown: String?
        while !Task.isCancelled {
            let named = (try? String(contentsOfFile: path, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let id = named, id != shown, id == "stories" || StoryCatalog.story(id) != nil {
                // A phone goes back to the list first, as a tap would: Apple's
                // split view can keep drawing the last story's page when the
                // selection changes under an open one (Toolbar and Sheet did).
                // On a phone every story is pushed over the list.
                let pushed = compact && id != "stories"
                if pushed, shown != nil, shown != "stories" {
                    show("stories")
                    // The list's own slide back has to finish first: pushed
                    // sooner (half a second on an agent-sim phone), the next
                    // page came up without its large title.
                    try? await Task.sleep(for: .milliseconds(1500))
                }
                shown = id
                show(id)
                // A page pushed over the list has its slide in to finish first (slower on a simulator under load).
                try? await Task.sleep(for: .milliseconds(pushed ? 1200 : 300))
                // Atomically where it can be; Wine's file replacement fails
                // on its Unix drive, so plainly there (whoever reads it
                // reads until it names the story).
                if (try? id.write(toFile: path + ".shown", atomically: true, encoding: .utf8)) == nil {
                    try? id.write(toFile: path + ".shown", atomically: false, encoding: .utf8)
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// A test hosted in the app (HeadlessApp.hosted) opens a story the
    /// same way, in-process: it posts `storybookOpenStory` with the story's
    /// id ("stories": the list, as at launch), and is told by
    /// `storybookShownStory` once the page has had a moment to build. Its
    /// own environment it can't set, so not the control file.
    private func followOpenRequests() async {
        let token = NotificationCenter.default.addObserver(forName: storybookOpenStory, object: nil, queue: .main) { note in
            guard let id = note.object as? String else { return }
            MainActor.assumeIsolated { show(id) }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                NotificationCenter.default.post(name: storybookShownStory, object: id)
            }
        }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        NotificationCenter.default.removeObserver(token)
    }

    /// The list (as at launch) or a story.
    private func show(_ id: String) {
        if id == "stories" {
            selection = nil
            openFirstStoryIfWide()
        } else {
            open(id)
        }
    }

    private func open(_ id: String) {
        guard StoryCatalog.story(id) != nil else { return }
        selection = id
        compactColumn = .detail
    }

    /// Wide, the first story is open beside the sidebar; a phone stays on
    /// the sidebar until a story is picked.
    private func openFirstStoryIfWide() {
        guard !compact, selection == nil, let first = StoryCatalog.stories.first else { return }
        selection = first.id
    }
}

/// What a test hosted in the app posts to open a story, and is told back
/// (StorybookView's followOpenRequests).
let storybookOpenStory = Notification.Name("IsomerStorybookOpenStory")
let storybookShownStory = Notification.Name("IsomerStorybookShownStory")

/// A story's page: its code, what it does, and the code running; or, for a
/// story whose code fills the screen (`resultFirst`), what it does, the
/// code running, and its code.
struct StoryPage: View {
    let story: Story

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if story.resultFirst {
                    summary
                    resultHeading
                    resultCard
                    CodeCard(code: story.code)
                } else {
                    CodeCard(code: story.code)
                    summary
                    resultHeading
                    resultCard
                }
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(story.title)
    }

    private var summary: some View {
        Text(story.summary)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var resultHeading: some View {
        Text("Result")
            .font(.headline)
            .accessibilityIdentifier("story-result")
    }

    private var resultCard: some View {
        result
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.08)))
    }

    @ViewBuilder
    private var result: some View {
        if let height = story.height {
            story.make().frame(maxWidth: .infinity, maxHeight: .infinity).frame(height: height)
        } else {
            story.make()
        }
    }
}

/// A story's source in a monospaced card, coloured as the Playground's
/// editor colours it.
struct CodeCard: View {
    let code: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(.horizontal) {
            SwiftHighlighter.text(code, dark: colorScheme == .dark)
            .font(.system(size: 12, design: .monospaced))
            .fixedSize(horizontal: true, vertical: true)
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12)))
        .accessibilityIdentifier("story-code")
    }
}
