// A navigation stack's levels under the top, kept alive on hosts that keep
// them (`TreeRenderer.keepsNavigationLevels`), as SwiftUI keeps the screens
// under a pushed one. Without them a push takes the level under the new top
// out of the tree (the encoder frees it, the host disposes of what it
// composed) and a pop builds, encodes, sends and composes it again from
// nothing: on Android, most of a back's latency.
//
// On a host that keeps them, the stack keeps each level's last build (its
// content node and the registrations its build made) by the level's key,
// and sends the nearest levels under the top (as many as the host keeps:
// `TreeRenderer.keptNavigationLevels`, three unless it says otherwise)
// as hidden trailing children of its `navstack` node (params "hiddenLevels",
// their number, and "hiddenKeys", their keys, U+001E apart, in depth order).
// A push moves the old top into that tail and a pop moves it back: both
// reorders, the level's subtree as it was on both sides.
//
// A level kept is built again only when something it was built from changed
// (`_KeptNavigationLevel.isFresh`): state under it, state it read through a
// binding, state of a view around the stack, its environment, or the
// runtime's caches reset; a level gone stale under the top is built again
// hidden in that frame, as SwiftUI updates a screen under a pushed one.
// A level whose build read runtime state (a volatile build: a control
// reading its binding, a sheet it presents), read a binding of unknown
// state, or holds a navigation container of its own is not kept: it is
// built when shown again, as before.
//
// A hidden level must not show: its chrome registrations (its toolbar, its
// search field, the tab bar's visibility, a nested stack for the system
// Back, the destinations its links push) are not made while it builds or
// replays (`_FrameEffect.chrome`, `hiddenNavigationLevelDepth`), and are
// made when it is the top again; it presents nothing; its appearances are
// off screen, so its `onDisappear` runs and its tasks end on the push, and
// its `onAppear` runs on the pop, in the pop's render; a field in it is no
// longer focused; and drivers' paging, lists' window reports and scroll
// requests leave it alone.
//
// With `verifyNavigationLevels` (the tests), every level taken as kept is
// also built afresh, aside, and the two compared (`navigationLevelMismatches`).

/// One navigation level's last build, kept while it stays on its stack.
final class _KeptNavigationLevel {
    /// Its key (`NavigationState.levelKeys`) and its place ("<stack>/level<i>").
    let key: String
    let path: String
    /// Its content as built (under a bottom bar, when it shows one).
    var node: RenderNode
    /// The registrations its build made, as made: replayed with chrome off
    /// while it is hidden, on when it is the top again.
    var effects: [_FrameEffect]
    /// The reusable entries its build reached, the views keeping state in it,
    /// the state outside it it read through bindings, and the state reads
    /// its build made for the view around the stack (a `ForEach`'s closure).
    var inner: [String]
    var owners: [String]
    var bindingDependencies: Set<String>
    var stateReads: [String]
    /// What it was built under.
    let env: EnvironmentValues
    let context: String
    let buttonStyle: ButtonStyleOption?
    let epoch: Int
    /// Its build can be taken again: nothing in it read runtime state or a
    /// binding of unknown state, and it holds no navigation container.
    var retainable: Bool
    /// Built while hidden (counted for the tests).
    let builtHidden: Bool

    init(key: String, path: String, node: RenderNode, effects: [_FrameEffect], inner: [String], owners: [String],
         bindingDependencies: Set<String>, stateReads: [String], env: EnvironmentValues, context: String,
         buttonStyle: ButtonStyleOption?, epoch: Int, retainable: Bool, builtHidden: Bool) {
        self.key = key
        self.path = path
        self.node = node
        self.effects = effects
        self.inner = inner
        self.owners = owners
        self.bindingDependencies = bindingDependencies
        self.stateReads = stateReads
        self.env = env
        self.context = context
        self.buttonStyle = buttonStyle
        self.epoch = epoch
        self.retainable = retainable
        self.builtHidden = builtHidden
    }
}

/// A kept level, by its place, held weakly (its stack holds it).
final class _KeptNavigationLevelRef {
    weak var level: _KeptNavigationLevel?
    init(_ level: _KeptNavigationLevel) { self.level = level }
}

extension Runtime {
    /// How many levels under a stack's top are kept, the nearest ones, on a
    /// host that keeps them and doesn't say how many
    /// (`TreeRenderer.keptNavigationLevels`).
    package static let keptNavigationLevels = 3

    /// Whether the view at `path` is in a navigation level kept hidden under
    /// its stack's top: the levels the frame being built hides, or else
    /// those the last frame hid.
    func isInHiddenNavigationLevel(_ path: String) -> Bool {
        let paths = buildingFrame ? hiddenNavigationLevelPathsBuilding : hiddenNavigationLevelPaths
        guard !paths.isEmpty else { return false }
        for level in paths where path == level || _isPathBelow(path, level) { return true }
        return false
    }

    /// The same for an appearance id ("<prefix>|<path>").
    func isAppearanceInHiddenNavigationLevel(_ id: String) -> Bool {
        guard !hiddenNavigationLevelPaths.isEmpty, let bar = id.utf8.firstIndex(of: UInt8(ascii: "|")) else { return false }
        let path = String(id[id.utf8.index(after: bar)...])
        for level in hiddenNavigationLevelPaths where path == level || _isPathBelow(path, level) { return true }
        return false
    }

    /// A frame built in place starts from the levels the last frame hid (a
    /// stack it builds again says its own afresh).
    func beginHiddenNavigationLevels(partial: Bool) {
        hiddenNavigationLevelPathsBuilding = partial ? hiddenNavigationLevelPaths : []
        if !partial { keptNavigationStacksTouched = [] }
    }

    /// Frame end: the levels it hid are the frame's. A text field going
    /// hidden is no longer the one focused. A whole frame lets go of the
    /// levels of the stacks it no longer reached.
    func commitHiddenNavigationLevels(partial: Bool) {
        if !partial, keptNavigationLevelsByStack.keys.contains(where: { !keptNavigationStacksTouched.contains($0) }) {
            keptNavigationLevelsByStack = keptNavigationLevelsByStack.filter { keptNavigationStacksTouched.contains($0.key) }
        }
        guard hiddenNavigationLevelPaths != hiddenNavigationLevelPathsBuilding else { return }
        hiddenNavigationLevelPaths = hiddenNavigationLevelPathsBuilding
        if let focused = focusedFieldPath,
           hiddenNavigationLevelPaths.contains(where: { focused == $0 || _isPathBelow(focused, $0) }) {
            focusedFieldPath = nil
            focusedFieldSet = nil
        }
        if navigationLevelRefs.count > 64, navigationLevelRefs.values.contains(where: { $0.level == nil }) {
            navigationLevelRefs = navigationLevelRefs.filter { $0.value.level != nil }
        }
    }

    /// After a render: the appearances again when the hidden levels changed
    /// (a pop may leave the tree's appearances as they were, the level
    /// popped to having been in the tree all along, hidden).
    func reconcileHiddenNavigationLevels() {
        guard reconciledHiddenNavigationLevelPaths != hiddenNavigationLevelPaths else { return }
        reconcileAppearances()
    }

    /// A kept level, by its place, while its stack keeps it.
    func keptNavigationLevel(at path: String) -> _KeptNavigationLevel? {
        navigationLevelRefs[path]?.level
    }

    /// A view built again alone (InPlace.swift) inside a kept level: the
    /// level's build holds what that view's now does, as a cached view's
    /// above it does; one that read a binding of unknown state, or built
    /// volatile, makes the level not kept. Its node put in for the level's
    /// own when it was the level's.
    func noteBuiltInPlace(at path: String, old: RenderNode, new: RenderNode, effects: [_FrameEffect], inner: [String],
                          owners: [String], reads: [String], unknownRead: Bool) {
        guard !navigationLevelRefs.isEmpty else { return }
        var prefix = Substring(path)
        while true {
            if let level = navigationLevelRefs[String(prefix)]?.level {
                if level.node === old { level.node = new }
                if unknownRead {
                    level.retainable = false
                } else {
                    level.bindingDependencies.formUnion(reads.filter { !_isPathBelow(_stateOwner($0), level.path) })
                    level.inner += inner
                    for owner in owners where !level.owners.contains(owner) { level.owners.append(owner) }
                    level.effects += effects.filter(\.local)
                }
            }
            guard let slash = prefix.lastIndex(of: "/") else { return }
            prefix = prefix[..<slash]
        }
    }
}

/// Whether `path` runs on below `prefix` ("<prefix>/…" or "<prefix>#…").
func _isPathBelow(_ path: String, _ prefix: String) -> Bool {
    let next = _byteAfterPrefix(path, prefix)
    return next == UInt8(ascii: "/") || next == UInt8(ascii: "#")
}

extension NavigationState {
    /// Whether a kept level can be taken as it was: nothing it was built
    /// from changed since. `aboveChanged`: state of a view around the stack
    /// changed (or a whole frame was asked for), which may have changed
    /// what the stack's levels are made from.
    @MainActor
    func isFresh(_ level: _KeptNavigationLevel, ctx: BuildContext, aboveChanged: Bool) -> Bool {
        let runtime = Runtime.shared
        guard level.retainable, !aboveChanged, level.epoch == runtime.navigationLevelsEpoch,
              level.env._sameForReuse(ctx.env), level.context == runtime.reuseContext(),
              level.buttonStyle == runtime.buttonStyleStack.last,
              level.bindingDependencies.isDisjoint(with: runtime.buildDirtyKeys) else { return false }
        for key in runtime.buildDirtyKeys {
            // State of a view in it, or read by one.
            if _isPathBelow(key, level.path) { return false }
            if let readers = runtime.stateReaders[key], readers.contains(where: { $0 == level.path || _isPathBelow($0, level.path) }) {
                return false
            }
        }
        return true
    }

    /// Whether state that may reach the stack's levels from around it
    /// changed: state of a view around the stack (its owner a view at or
    /// above the stack, or read by one), but for the stack's own (a push or
    /// a pop) and its bound path's (read as the stack builds). A frame
    /// asked for whole (a change the runtime cannot see per view) counts.
    @MainActor
    func stateAroundChanged(stackPath: String, pathKeys: Set<String>, wholeAsked: Bool) -> Bool {
        let runtime = Runtime.shared
        if wholeAsked { return true }
        func around(_ path: String) -> Bool {
            path == "app" || path == stackPath || _byteAfterPrefix(stackPath, path) == UInt8(ascii: "/")
        }
        for key in runtime.buildDirtyKeys where key != self.key && !pathKeys.contains(key) {
            if around(_stateOwner(key)) { return true }
            if let readers = runtime.stateReaders[key], readers.contains(where: around) { return true }
        }
        return false
    }
}

extension Runtime {
    /// Builds a navigation level (`ctx` at "<stack>/level<i>"), as the top
    /// or hidden, keeping what its build made the way a composite's build
    /// keeps it: handed to the build around it (a hidden level's
    /// registrations with chrome off), and returned as the level kept.
    @MainActor
    func buildNavigationLevel(_ view: any View, key: String, ctx: inout BuildContext, hidden: Bool) -> _KeptNavigationLevel {
        let volatility = buildVolatility
        let bindingReads = _bindingReadKeys.count
        let readsBefore = stateReadStack.last?.count ?? 0
        let context = reuseContext()
        let buttonStyle = buttonStyleStack.last
        buildCacheInnerStack.append([])
        stateOwnerStack.append([])
        buildEffectStack.append([])
        if hidden { hiddenNavigationLevelDepth += 1 }
        // A hidden level presents nothing (a sheet it holds open shows when
        // it is the top again, as before).
        let presentations = pendingPresentations.count
        let path = ctx.path
        // What it reads of observable models marks it, not only the view
        // around the stack (whose body may be built again while this level
        // is taken as kept).
        var sub = ctx
        let node = _trackingObservation(at: path) { buildNode(view: view, ctx: &sub) }
        ctx = sub
        if hidden {
            hiddenNavigationLevelDepth -= 1
            if pendingPresentations.count > presentations { pendingPresentations.removeLast(pendingPresentations.count - presentations) }
        }
        let effects = buildEffectStack.removeLast()
        let inner = buildCacheInnerStack.removeLast()
        let owners = stateOwnerStack.removeLast()
        let dependencies = _bindingDependencies(since: bindingReads, path: path)
        let reads = stateReadStack.last.map { Array($0[min(readsBefore, $0.count)...]) } ?? []
        for entry in inner { noteInnerCacheEntry(entry) }
        forwardStateOwners(owners)
        handOnNavigationLevelEffects(effects, hidden: hidden)
        let retainable = buildVolatility == volatility && dependencies != nil && !effects.contains(where: \.container)
        // The same node comes back while it is kept: an encoder keeps its
        // flattening, and a push or a pop moves it whole.
        if retainable { node.isReusedSubtreeRoot = true }
        if hidden { navigationLevelsBuiltHidden &+= 1 }
        return _KeptNavigationLevel(
            key: key, path: path, node: node, effects: effects, inner: inner, owners: owners,
            bindingDependencies: dependencies ?? [], stateReads: reads, env: ctx.env, context: context,
            buttonStyle: buttonStyle, epoch: navigationLevelsEpoch, retainable: retainable, builtHidden: hidden)
    }

    /// A kept level taken as it was: what its build made, made again (its
    /// chrome off while hidden), as a reused composite's is.
    @MainActor
    func reuseNavigationLevel(_ level: _KeptNavigationLevel, hidden: Bool) {
        _bindingReadKeys += level.bindingDependencies
        if !level.stateReads.isEmpty, !stateReadStack.isEmpty { stateReadStack[stateReadStack.count - 1] += level.stateReads }
        for entry in level.inner {
            touchBuildCache(entry)
            noteInnerCacheEntry(entry)
        }
        if recordingStateOwners { liveStateOwners.formUnion(level.owners) }
        forwardStateOwners(level.owners)
        if hidden { hiddenNavigationLevelDepth += 1 }
        for effect in level.effects { effect.perform() }
        if hidden { hiddenNavigationLevelDepth -= 1 }
        handOnNavigationLevelEffects(level.effects, hidden: hidden)
        navigationLevelsReused &+= 1
    }

    /// A level's registrations, kept with the views around the stack (made
    /// again when one of them is reused): a hidden level's made as hidden.
    private func handOnNavigationLevelEffects(_ effects: [_FrameEffect], hidden: Bool) {
        guard !effects.isEmpty, !buildEffectStack.isEmpty else { return }
        if !hidden {
            buildEffectStack[buildEffectStack.count - 1] += effects
            return
        }
        buildEffectStack[buildEffectStack.count - 1] += effects.map { effect in
            _FrameEffect(run: {
                Runtime.shared.hiddenNavigationLevelDepth += 1
                effect.perform()
                Runtime.shared.hiddenNavigationLevelDepth -= 1
            }, local: effect.local, same: effect.same, chrome: effect.chrome, container: effect.container)
        }
    }

    /// The test-only check of a level taken as kept: the same level built
    /// afresh, aside (no view reused, nothing it registers or caches kept),
    /// compared with it.
    @MainActor
    func verifyNavigationLevel(_ level: _KeptNavigationLevel, build: () -> RenderNode) {
        guard verifyNavigationLevels else { return }
        let reuse = subtreeReuseEnabled
        let lists = listWindowState
        let cells = listCells, touched = listCellsTouched, lazy = lazyListsInTree
        let rowIndex = listRowIndex, rowTargets = listRowTargets, rowPaths = appearanceRowPaths
        let presentations = pendingPresentations, urls = openURLHandlers, shakes = shakeHandlers
        let stacks = navigationStates, search = pendingSearch
        let scheme = colorScheme, preferred = preferredColorScheme
        let volatility = buildVolatility, volatileBuilding = volatileOwnersBuilding
        let bindingReads = _bindingReadKeys.count
        let reads = stateReadStack.last?.count
        let kept = keptStatePrefixes, keptLists = keptStateLists
        let wanted = needsRender, dirty = dirtyStateKeys
        subtreeReuseEnabled = false
        verifyingNavigationLevel = true
        buildCacheInnerStack.append([])
        stateOwnerStack.append([])
        buildEffectStack.append([])
        hiddenNavigationLevelDepth += 1
        let fresh = build()
        hiddenNavigationLevelDepth -= 1
        _ = buildEffectStack.removeLast()
        _ = stateOwnerStack.removeLast()
        _ = buildCacheInnerStack.removeLast()
        verifyingNavigationLevel = false
        subtreeReuseEnabled = reuse
        listWindowState = lists
        listCells = cells
        listCellsTouched = touched
        lazyListsInTree = lazy
        listRowIndex = rowIndex
        listRowTargets = rowTargets
        appearanceRowPaths = rowPaths
        pendingPresentations = presentations
        openURLHandlers = urls
        shakeHandlers = shakes
        navigationStates = stacks
        pendingSearch = search
        colorScheme = scheme
        preferredColorScheme = preferred
        buildVolatility = volatility
        volatileOwnersBuilding = volatileBuilding
        if _bindingReadKeys.count > bindingReads { _bindingReadKeys.removeLast(_bindingReadKeys.count - bindingReads) }
        if let reads, !stateReadStack.isEmpty, stateReadStack[stateReadStack.count - 1].count > reads {
            stateReadStack[stateReadStack.count - 1].removeLast(stateReadStack[stateReadStack.count - 1].count - reads)
        }
        keptStatePrefixes = kept
        keptStateLists = keptLists
        needsRender = wanted
        dirtyStateKeys = dirty
        let expected = _describeTree(fresh)
        let found = _describeTree(level.node)
        guard expected != found else { return }
        navigationLevelMismatches &+= 1
        let a = expected.split(separator: "\n", omittingEmptySubsequences: false)
        let b = found.split(separator: "\n", omittingEmptySubsequences: false)
        var at = 0
        while at < min(a.count, b.count), a[at] == b[at] { at += 1 }
        let line = { (lines: [Substring]) in at < lines.count ? String(lines[at].prefix(600)) : "(end)" }
        host?.log("[navlevels] \(level.path) kept differs from a fresh build at node \(at):\n  fresh: \(line(a))\n  kept:  \(line(b))")
    }
}

extension NavigationStack {
    /// The top level on a host that keeps levels: the level popped back to
    /// as it was kept, when nothing it was built from changed; otherwise
    /// built, and kept.
    @MainActor
    func _topNavigationLevel(nav: NavigationState, sub: inout BuildContext, aboveChanged: Bool) -> RenderNode {
        let runtime = Runtime.shared
        let key = nav.levelKeys[nav.stack.count]
        let wasHidden = nav.hiddenLevelKeys.contains(key)
        if wasHidden, let level = nav.keptLevels[key], nav.isFresh(level, ctx: sub, aboveChanged: aboveChanged) {
            runtime.reuseNavigationLevel(level, hidden: false)
            var fresh = sub
            runtime.verifyNavigationLevel(level) { buildNode(view: levelView(nav, nav.stack.count), ctx: &fresh) }
            return level.node
        }
        let level = runtime.buildNavigationLevel(levelView(nav, nav.stack.count), key: key, ctx: &sub, hidden: false)
        nav.keptLevels[key] = level
        return level.node
    }

    /// The levels under the top kept hidden (the nearest
    /// `Runtime.hostKeptNavigationLevels`, in depth order): each as it was kept
    /// while nothing it was built from changed, built again hidden when
    /// something did; a level not kept is not among them. The levels the
    /// stack no longer keeps are let go.
    @MainActor
    func _hiddenNavigationLevels(nav: NavigationState, ctx: BuildContext, aboveChanged: Bool)
        -> (nodes: [RenderNode], keys: [String]) {
        let runtime = Runtime.shared
        let keys = nav.levelKeys
        let top = keys.count - 1
        let first = max(0, top - runtime.hostKeptNavigationLevels)
        let live = Set(keys[first...top])
        nav.keptLevels = nav.keptLevels.filter { live.contains($0.key) }
        // (What this stack hid before, said afresh: a frame built in place
        // starts from the last frame's.)
        let levelPrefix = ctx.path + "/level"
        if runtime.hiddenNavigationLevelPathsBuilding.contains(where: { $0.hasPrefix(levelPrefix) }) {
            runtime.hiddenNavigationLevelPathsBuilding = runtime.hiddenNavigationLevelPathsBuilding.filter { !$0.hasPrefix(levelPrefix) }
        }
        var nodes: [RenderNode] = [], hiddenKeys: [String] = [], paths: [String] = []
        for index in first..<top {
            let key = keys[index]
            guard var level = nav.keptLevels[key], level.retainable else {
                nav.keptLevels[key] = nil
                continue
            }
            var sub = ctx.descend("level\(index)")
            sub.navigation = nav
            sub.navigationLevel = index
            runtime.hiddenNavigationLevelPathsBuilding.insert(sub.path)
            if nav.isFresh(level, ctx: sub, aboveChanged: aboveChanged) {
                runtime.reuseNavigationLevel(level, hidden: true)
                var fresh = sub
                runtime.verifyNavigationLevel(level) { buildNode(view: levelView(nav, index), ctx: &fresh) }
            } else {
                level = runtime.buildNavigationLevel(levelView(nav, index), key: key, ctx: &sub, hidden: true)
                guard level.retainable else {
                    // (Built as it is now, it can't be kept: shown again, it
                    // is built then, as before.)
                    nav.keptLevels[key] = nil
                    runtime.hiddenNavigationLevelPathsBuilding.remove(sub.path)
                    continue
                }
                nav.keptLevels[key] = level
            }
            nodes.append(level.node)
            hiddenKeys.append(key)
            paths.append(sub.path)
        }
        nav.hiddenLevelKeys = hiddenKeys
        // Where its levels are, for a view built again alone in one.
        let stackPath = ctx.path
        for path in nav.levelPaths where !(first...top).contains(where: { stackPath + "/level\($0)" == path }) {
            runtime.navigationLevelRefs[path] = nil
        }
        nav.levelPaths = []
        for index in first...top {
            let path = stackPath + "/level\(index)"
            if let level = nav.keptLevels[keys[index]] {
                runtime.navigationLevelRefs[path] = _KeptNavigationLevelRef(level)
                nav.levelPaths.insert(path)
            } else {
                runtime.navigationLevelRefs[path] = nil
            }
        }
        // The levels hidden this frame, again when a view around the stack
        // is reused.
        let hiddenPaths = paths, stackKey = nav.levelsKey
        runtime.registerFrameEffect(local: true) {
            Runtime.shared.hiddenNavigationLevelPathsBuilding.formUnion(hiddenPaths)
            Runtime.shared.keptNavigationStacksTouched.insert(stackKey)
        }
        return (nodes, hiddenKeys)
    }

    /// The view at level `index`: the root, or the screen pushed there.
    func levelView(_ nav: NavigationState, _ index: Int) -> any View {
        if index == 0 { return content }
        return nav.stack[index - 1].makeView()
    }
}

/// The first navigation stack in `tree` as built (the tests'): its top's
/// content (under a bottom bar, when it shows one), its levels kept hidden,
/// and its params.
package func _navigationStackLevels(in tree: RenderNode) -> (top: RenderNode, hidden: [RenderNode], params: [String: String])? {
    if case .hostView(let spec) = tree.kind, spec.kind == "navstack", let top = tree.navigationContent {
        let hidden = Int(spec.params["hiddenLevels"] ?? "") ?? 0
        return (top, Array(tree.children.suffix(hidden)), spec.params)
    }
    for child in tree.children {
        if let found = _navigationStackLevels(in: child) { return found }
    }
    return nil
}
