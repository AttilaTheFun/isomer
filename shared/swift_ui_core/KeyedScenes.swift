// Scenes a host shows by key (N18; Android's `rememberIsomerScene(key)`):
// roots of their own beside the process's root, each showing the app's
// window group with that id (else its first), with its own state,
// navigation and handlers. Each one's handler ids start with a prefix of its
// own, so a host routes an event to its root by id. A scene lives until its
// host forgets it; forgotten, nothing here holds its root, so the root and
// everything its views made go with it (tasks it started keep it until they
// end, as a task keeps what it captured).

package final class KeyedScene {
    package let key: String
    package let root: Runtime
    /// What every handler id of the scene's starts with (`s<n>_`).
    package let prefix: String

    init(key: String, root: Runtime, prefix: String) {
        self.key = key
        self.root = root
        self.prefix = prefix
    }
}

package enum KeyedScenes {
    /// The scenes alive, by key. Main thread only, as hosts' calls are.
    nonisolated(unsafe) package private(set) static var all: [String: KeyedScene] = [:]
    nonisolated(unsafe) private static var made = 0

    /// The scene `key`, or nil when none is alive.
    package static func scene(_ key: String) -> KeyedScene? { all[key] }

    /// Makes the scene `key`: a root of its own showing the app's window
    /// group `key` (else its first; `Runtime.sceneRootView(id:)`), current
    /// while `start` binds its renderer and starts it (with the scene's
    /// prefix for the renderer's ids). Nil when no app or root view is
    /// installed in the process's root yet.
    @MainActor
    package static func make(_ key: String, start: (KeyedScene, _ rootView: @escaping () -> any View) -> Void) -> KeyedScene? {
        if let scene = all[key] { return scene }
        guard let shown = Runtime.primary.sceneRootView(id: key) else { return nil }
        made += 1
        let scene = KeyedScene(key: key, root: Runtime(), prefix: "s\(made)_")
        all[key] = scene
        Runtime.run(in: scene.root) {
            scene.root.displayScale = Runtime.primary.displayScale
            scene.root.setSystemColorScheme(dark: Runtime.primary.systemColorScheme == .dark)
            scene.root.setReduceMotion(Runtime.primary.reduceMotion)
            start(scene, shown.make)
        }
        return scene
    }

    /// The scene whose handler `id` is, nil for the process's root's.
    package static func scene(forHandle id: String) -> KeyedScene? {
        guard id.hasPrefix("s") else { return nil }
        return all.values.first { id.hasPrefix($0.prefix) }
    }

    /// Ends the scene `key`: it goes to the background, and nothing here
    /// holds its root any more. Answers it, for the host to let go of what
    /// it kept for it.
    @discardableResult
    package static func forget(_ key: String) -> KeyedScene? {
        guard let scene = all.removeValue(forKey: key) else { return nil }
        Runtime.run(in: scene.root) { scene.root.setScenePhase(.background) }
        return scene
    }
}
