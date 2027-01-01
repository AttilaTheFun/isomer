// Subtree reuse: SwiftUI's rule that a view whose inputs have not changed is
// not re-evaluated. A composite view (an app's `struct: View`) whose stored
// properties equal last frame's, under the same environment and context,
// with no state below it written since, hands back the subtree it built
// last time instead of running its body again — so a streaming update to one
// row of a long list rebuilds that row, not the list.
//
// What makes a subtree reusable is decided while it builds, conservatively:
//   • every built-in view in it builds purely (`_ReusableBuild`): its node is
//     a function of its inputs, the environment and the context stacks. Views
//     that read or register runtime state (navigation, tabs, presentations,
//     tasks, `onChange`, remote images, …) don't conform, and building one
//     marks the build volatile, which no enclosing view can be reused across;
// A view whose own inputs cannot be compared (closures, class references,
// bindings) is simply rebuilt each frame; views inside it can still be reused.
// The root view always rebuilds.

/// A built-in view that says whether building it this time is pure. The
/// default is yes; `_ModifiedView` and the animation modifiers decide per use.
protocol _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool
}

extension _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool { true }
}

extension Text: _ReusableBuild {}
extension Color: _ReusableBuild {}
extension VStack: _ReusableBuild {}
extension HStack: _ReusableBuild {}
extension ZStack: _ReusableBuild {}
extension LazyVStack: _ReusableBuild {}
extension LazyHStack: _ReusableBuild {}
extension Spacer: _ReusableBuild {}
extension Divider: _ReusableBuild {}
extension ProgressView: _ReusableBuild {}
extension Button: _ReusableBuild {}
/// An app's button style's label is the button's label, built where the
/// style puts it: a view holding buttons in a style of its own (a card's
/// row of actions) is reused like one holding plain ones.
extension ButtonStyleConfiguration.Label: _ReusableBuild {}
extension PrimitiveButtonStyleConfiguration.Label: _ReusableBuild {}
extension _StackScopedView: _ReusableBuild {}
extension _EnvironmentModifier: _ReusableBuild {}
extension _TaggedView: _ReusableBuild {}
extension AnyView: _ReusableBuild {}
extension GeometryReader: _ReusableBuild {}
extension Image: _ReusableBuild {}
extension _ShapeView: _ReusableBuild {}
extension _GradientShapeView: _ReusableBuild {}
extension Rectangle: _ReusableBuild {}
extension RoundedRectangle: _ReusableBuild {}
extension Circle: _ReusableBuild {}
extension Capsule: _ReusableBuild {}
extension LinearGradient: _ReusableBuild {}
extension RadialGradient: _ReusableBuild {}
extension AngularGradient: _ReusableBuild {}

extension _ModifiedView: _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool { pure }
}

/// A share link's node is its item and label, under the button style (part
/// of the reuse context).
extension ShareLink: _ReusableBuild {}

/// `.onChange` compares its value when it builds, against the one stored at
/// its path (kept while the app runs); a subtree reused unchanged has no
/// change to report, as SwiftUI's does not when it skips a body.
extension _OnChangeView: _ReusableBuild {}

/// `.animation(_:value:)` compares its value with the one stored at its
/// path, as `.onChange` does: reused unchanged, its value is the stored one
/// and it arms nothing (an animation in flight is marked changed each frame
/// on its own).
extension _AnimationValueModifier: _ReusableBuild {}

/// `.task` runs from its node's appearance (a reused node keeps its own),
/// and its id is one of the inputs compared.
extension _TaskModifier: _ReusableBuild {}

/// Views that register what a container reads after building its content
/// (a title, toolbar items, a search field, a column width): their
/// registrations are made again when a view around them is reused
/// (`registerFrameEffect`), so they build purely.
extension _NavigationTitleView: _ReusableBuild {}
extension _NavigationSubtitleView: _ReusableBuild {}
extension _ToolbarTitleDisplayModeView: _ReusableBuild {}
extension _ToolbarView: _ReusableBuild {}
extension ToolbarItem: _ReusableBuild {}
extension ToolbarItemGroup: _ReusableBuild {}
extension ToolbarSpacer: _ReusableBuild {}
extension DefaultToolbarItem: _ReusableBuild {}
extension _ColumnWidthView: _ReusableBuild {}
/// (The bars' visibility and background and the back button hidden: theirs
/// are registrations too. They read as runtime state, so a screen using one
/// was built every frame, and the screen under a pushed one could not be
/// kept, NavigationLevels.swift.)
extension _BackButtonHiddenView: _ReusableBuild {}
extension _ToolbarVisibilityView: _ReusableBuild {}
extension _ToolbarBackgroundView: _ReusableBuild {}
extension _RegisterSearch: _ReusableBuild {}

/// A safe-area inset is its two parts, stacked.
extension _SafeAreaInsetView: _ReusableBuild {}

/// A scroll view's build is its content's (where it is scrolled to is the
/// host's, and the encoder reads a scroll afresh every pass).
extension ScrollView: _ReusableBuild {}

/// On hosts with native navigation a stack's build is its content's and its
/// state's: a push or a pop marks it changed, and what it clears, takes and
/// registers each build is made again when a view around it is reused. A
/// split view's likewise (its bindings are tracked, its columns' width and
/// selection are registrations, a re-tap marks it changed). The drawn ones
/// animate their transitions in the core: built every frame while one is
/// in flight (and the frames built whole then, `navTransitionActive`), and
/// like the native ones otherwise.
extension NavigationStack: _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool { Renderer.hostRendersNavigation || !Runtime.shared.navTransitionActive }
}
extension NavigationSplitView: _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool { Renderer.hostRendersNavigation || !Runtime.shared.navTransitionActive }
}

/// A link is its label with a tap that pushes onto its stack (the same
/// stack while the link is reused).
extension NavigationLink: _ReusableBuild {}

/// `navigationDestination(for:)` is its child; what it shows a value with
/// is registered with its stack each build, and again when a view around
/// it is reused (`registerFrameEffect`). It read as runtime state, so a
/// screen declaring one was built whole every frame, and the screen under
/// a pushed one could not be kept (NavigationLevels.swift).
extension _NavigationDestinationView: _ReusableBuild {}

/// A list's build depends on the rows the host shows: a report that needs
/// rows built, the rest of a page built a few a frame, and a scroll request
/// mark the list's state changed (`#window`), so the views around it are
/// rebuilt then and reused otherwise. Its other registrations (a sidebar's
/// selection, its cached cells) are made again when they are reused.
extension List: _ReusableBuild {}

/// A text field's node reads its text when it is encoded (the encoder
/// flattens a field afresh every pass), so a reused one shows the current
/// text; the rest is its inputs and the environment.
extension TextField: _ReusableBuild {}
extension TextEditor: _ReusableBuild {}
/// A secure field is a text field's node, marked secure.
extension SecureField: _ReusableBuild {}

/// Shapes filled or stroked, as the bare shapes above: their node is their
/// kind, their style or the environment's colour, and their stroke. A
/// `.fill(Color)` anywhere in a screen (a card's background) was a build
/// that read runtime state, so every frame of the screen was built whole: a
/// keystroke in a field rebuilt and diffed it all.
extension _ShapeFill: _ReusableBuild {}
extension _ForegroundFill: _ReusableBuild {}
extension _ForegroundStroke: _ReusableBuild {}
extension _StrokedShape: _ReusableBuild {}
extension _TrimmedShape: _ReusableBuild {}
extension StrokeShapeView: _ReusableBuild {}
extension Ellipse: _ReusableBuild {}
extension EllipticalGradient: _ReusableBuild {}

/// A form and its sections are their rows, in cards over the grouped
/// background, under the environment: built purely (the rows are boxed,
/// not changed, so a row built again alone is put back in its card).
extension Form: _ReusableBuild {}
extension Section: _ReusableBuild {}

/// A file or photo picker while closed is its child, as a presentation is.
extension _PickerRequest: _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool { !isPresented.wrappedValue }
    static var _impureBuildRegistersForFrame: Bool { true }
}

/// A presentation while closed is its child; open, it registers what it
/// presents with every build. Reading `isPresented` counts as a binding
/// read, so a view holding a binding to it from above is rebuilt as before.
extension _PresentationModifier: _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool { !isPresented.wrappedValue }
    static var _impureBuildRegistersForFrame: Bool { true }
}

/// Interpolated modifiers are pure while their own value is not animating:
/// their value is then their target. One that is animating is marked changed
/// each frame (`Runtime.buildFrameTree`), so the views around it are built
/// again then; before, any animation anywhere (a chat's reveal) made every
/// such modifier, and every view holding one, rebuild each frame.
extension _AnimatableEnvModifier: _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool {
        !Runtime.shared.animator.isAnimating(at: ctx.path)
    }
}

/// A transform animating is pure too: its node is moved where it stands
/// each frame built in place, and its view built again in a whole one.
extension _AnimatableBoxModifier: _ReusableBuild {}

/// A per-frame registration (`registerFrameEffect`), kept to be made again.
struct _FrameEffect {
    let run: @MainActor () -> Void
    /// Read by no container: the build's own bookkeeping.
    let local: Bool
    /// What it registers, for a registration made the same way each time
    /// (a navigation title: the stack, the level and the title): a view
    /// whose build registers just what it did last time can be built again
    /// alone (InPlace.swift). Nil: not comparable.
    var same: AnyHashable? = nil
    /// What the screen shows around its content (its stack's bar and
    /// toolbar, its search field, the tab bar's visibility, a split's
    /// column): made only by the screen on top, never by a navigation
    /// level kept hidden under it (NavigationLevels.swift).
    var chrome = false
    /// A navigation container's registration (a stack's, for the system
    /// Back): a level whose build makes one is not kept hidden.
    var container = false

    /// Made now, unless it is chrome and a level kept hidden is building
    /// or making its registrations again.
    @MainActor
    func perform() {
        if chrome, Runtime.shared.hiddenNavigationLevelDepth > 0 { return }
        run()
    }
}

/// A registration's `same`: its parts, compared together.
func _sameEffect(_ parts: AnyHashable?...) -> AnyHashable { AnyHashable(parts) }

/// A style can delegate to the next one out. Even a view that only shows
/// text today can reveal a control on a later edit, using its saved scope.
/// Subtrees and hidden navigation levels must agree on that entire scope.
struct _BuildStyleStacks {
    private let buttons: [ButtonStyleOption]
    private let toggles: [ToggleStyleOption]
    private let labels: [LabelStyleOption]
    private let groupBoxes: [GroupBoxStyleOption]
    private let controlGroups: [ControlGroupStyleOption]

    init(_ runtime: Runtime) {
        buttons = runtime.buttonStyleStack
        toggles = runtime.toggleStyleStack
        labels = runtime.labelStyleStack
        groupBoxes = runtime.groupBoxStyleStack
        controlGroups = runtime.controlGroupStyleStack
    }

    func matches(_ runtime: Runtime) -> Bool {
        buttons == runtime.buttonStyleStack
            && toggles == runtime.toggleStyleStack
            && labels == runtime.labelStyleStack
            && groupBoxes == runtime.groupBoxStyleStack
            && controlGroups == runtime.controlGroupStyleStack
    }
}

/// Whether two of an app's styles make the same: the same type, and equal
/// inputs (a tint it was given). Nil is a style of Isomer's own.
func _sameAppStyle(_ a: Any?, _ b: Any?) -> Bool {
    switch (a, b) {
    case (nil, nil): return true
    case let (a?, b?): return type(of: a) == type(of: b) && reuseEqual(a, b)
    default: return false
    }
}

/// One reusable subtree: the view and what it was built under, the node it
/// built, and the reusable views built inside it (kept alive while it is).
struct _BuildCacheEntry {
    let view: Any
    let env: EnvironmentValues
    let context: String
    let navigationLevel: Int
    let navigation: ObjectIdentifier?
    let styles: _BuildStyleStacks
    let node: RenderNode
    var inner: [String]
    /// The per-frame registrations its build made (a navigation title,
    /// toolbar items, a URL handler, …), made again when it is reused.
    var effects: [_FrameEffect]
    /// The state outside it that it read through bindings: it is rebuilt
    /// when any of it changes.
    var bindingDependencies: Set<String>
    /// The views keeping state that its build reached, but for those inside
    /// the entries in `inner` (which keep their own): reused, it hands them
    /// to the frame as reached (State.swift), as a build would have.
    var owners: [String]
}

extension Runtime {
    /// Marks the build in progress as reading or registering runtime state:
    /// no view around it is reused.
    /// The composite it is in is built again every frame (InPlace.swift),
    /// unless the build only `registersForFrame` (a presentation open, the
    /// preferred colour scheme): what a whole build makes afresh and a
    /// partial frame keeps.
    func markBuildVolatile(registersForFrame: Bool = false) {
        buildVolatility &+= 1
        if !registersForFrame { volatileOwnersBuilding.insert(compositePathStack.last ?? "root") }
    }

    /// Makes a registration the frame's build expects (a navigation title,
    /// toolbar items, a search field, a URL handler: what a container reads
    /// after building its content, cleared each frame): now, and again
    /// whenever a view built around it is reused instead of built, so a
    /// built-in view that only registers builds purely. `local`: what it
    /// registers is the build's own bookkeeping, read by no container (a
    /// list's cells kept); any other reaches the views above it, and a view
    /// holding one is not built again alone (InPlace.swift).
    ///
    /// `chrome`: what it registers is the screen's chrome (its stack's bar,
    /// toolbar and search field, the tab bar's visibility, a split's column):
    /// not made while a navigation level kept hidden under the top builds or
    /// makes its registrations again (`hiddenNavigationLevelDepth`), checked
    /// each time it is made, so the same registration is made when that
    /// level is the top again. `container`: a navigation container's own
    /// (a stack's, for the system Back), which a hidden level must not hold.
    @MainActor
    func registerFrameEffect(chrome: Bool = false, container: Bool = false, local: Bool = false, same: AnyHashable? = nil,
                             _ effect: @escaping @MainActor () -> Void) {
        let registered = _FrameEffect(run: effect, local: local, same: same, chrome: chrome, container: container)
        registered.perform()
        if !buildEffectStack.isEmpty {
            buildEffectStack[buildEffectStack.count - 1].append(registered)
        }
    }

    /// A reused entry's registrations, made again, and kept with the views
    /// being built around it.
    @MainActor
    func replayFrameEffects(_ effects: [_FrameEffect]) {
        guard !effects.isEmpty else { return }
        for effect in effects { effect.perform() }
        if !buildEffectStack.isEmpty { buildEffectStack[buildEffectStack.count - 1] += effects }
    }

    /// The registrations a composite's build made, handed to the one around
    /// it (whose reuse makes them too).
    func popFrameEffects() -> [_FrameEffect] {
        let effects = buildEffectStack.removeLast()
        if !effects.isEmpty, !buildEffectStack.isEmpty { buildEffectStack[buildEffectStack.count - 1] += effects }
        return effects
    }

    /// Called when state at `key` ("<view path>#<property>") changes: the
    /// view that owns it, and every view around it, rebuild next frame.
    func stateDidChange(key: String) {
        dirtyStateKeys.insert(key)
    }

    /// The context stacks' tops descendants read while building: part of
    /// what a reused subtree must have been built under.
    func reuseContext() -> String {
        if let reuseContextCache { return reuseContextCache }
        var s = ""
        s += textAlignmentStack.last.map { "\($0)" } ?? "-"; s += "|"
        // (Styles an app can write are compared by value, _BuildStyleStacks.)
        s += controlSizeStack.last.map { "\($0)" } ?? "-"; s += "|"
        s += buttonBorderShapeStack.last.map { "\($0)" } ?? "-"; s += "|"
        s += pickerStyleStack.last ?? "-"; s += "|"
        s += tabViewStyleStack.last ?? "-"; s += "|"
        s += "\(tabCustomizationStack.count)"
        reuseContextCache = s
        return s
    }

    /// Whether state owned by the view at `path`, or by any view below it,
    /// was written since the last frame.
    func hasDirtyState(under path: String) -> Bool {
        guard !buildDirtyKeys.isEmpty else { return false }
        for key in buildDirtyKeys {
            if let next = _byteAfterPrefix(key, path), next == UInt8(ascii: "/") || next == UInt8(ascii: "#") { return true }
        }
        return false
    }

    /// Keeps a reused entry, and the reusable entries inside it, for the next
    /// frame.
    func touchBuildCache(_ path: String) {
        guard buildCacheTouched.insert(path).inserted, let entry = buildCache[path] else { return }
        if recordingStateOwners { liveStateOwners.formUnion(entry.owners) }
        for inner in entry.inner { touchBuildCache(inner) }
    }

    /// Hands the views keeping state that a composite's build reached (and
    /// that it keeps no entry for) to the build around it.
    func forwardStateOwners(_ owners: [String]) {
        guard !owners.isEmpty, !stateOwnerStack.isEmpty else { return }
        stateOwnerStack[stateOwnerStack.count - 1] += owners
    }

    /// Records a reusable entry built (or reused) inside the view building
    /// now, so reusing that view keeps it alive.
    func noteInnerCacheEntry(_ path: String) {
        guard !buildCacheInnerStack.isEmpty else { return }
        buildCacheInnerStack[buildCacheInnerStack.count - 1].append(path)
    }

    /// Frame start: the state written since the last build is what this
    /// build must not reuse across.
    func beginReuseFrame() {
        _bindingReadKeys.removeAll(keepingCapacity: true)
        buildDirtyKeys = dirtyStateKeys
        dirtyStateKeys = []
        buildCacheTouched.removeAll(keepingCapacity: true)
        liveStateOwners.removeAll(keepingCapacity: true)
        keptStatePrefixes.removeAll(keepingCapacity: true)
        keptStateLists.removeAll(keepingCapacity: true)
    }

    /// Frame end: entries no view reached this frame are gone. A partial
    /// frame (InPlace.swift) reached only the views it built: nothing goes.
    func endReuseFrame(partial: Bool = false) {
        if !partial {
            if buildCache.count != buildCacheTouched.count {
                buildCache = buildCache.filter { buildCacheTouched.contains($0.key) }
            }
            if listCells.count != listCellsTouched.count {
                listCells = listCells.filter { listCellsTouched.contains($0.key) }
            }
            // The rows a list built are gone with it when the frame left it
            // out (its cells went above): back in the tree, it builds what
            // its host shows again (listBuildWindow).
            if listBuiltPaths.keys.contains(where: { !lazyListsInTree.contains($0) }) {
                listBuiltPaths = listBuiltPaths.filter { lazyListsInTree.contains($0.key) }
            }
            // Sites whose node is gone, once they add up.
            if rebuildSites.count > rebuildSitesKept * 2 + 256 {
                rebuildSites = rebuildSites.filter { $0.value.node != nil }
                rebuildSitesKept = rebuildSites.count
            }
        }
        listCellsTouched.removeAll(keepingCapacity: true)
        if !partial { lazyListsInTree.removeAll(keepingCapacity: true) }
        // The navigation levels this frame hid (NavigationLevels.swift).
        commitHiddenNavigationLevels(partial: partial)
        buildDirtyKeys = []
    }

    /// Forget every reusable subtree (a new root, a hot reload, a restart).
    func resetBuildCache() {
        buildCache = [:]
        rebuildSites = [:]
        stateReaders = [:]
        compositeStateReads = [:]
        keysReadOutsideBuild = []
        treeVolatile = true
        volatileOwners = []
        lastRootEnv = nil
        buildCacheTouched = []
        dirtyStateKeys = []
        buildDirtyKeys = []
        listVisibleRows = [:]
        listBuiltRows = [:]
        listRowCounts = [:]
        listRowPaths = [:]
        lazyListsInTree = []
        listsWithRepeatedRows = []
        listVisibleAnchor = [:]
        multiRowViewPaths = []
        severalViewPaths = []
        outlineRowPaths = []
        listCells = [:]
        listCellsTouched = []
        listRowTargets = [:]
        appearanceRowPaths = [:]
        // The navigation levels kept were built with what was just reset.
        navigationLevelsEpoch &+= 1
    }
}

/// Builds a composite view, reusing last frame's subtree when its inputs,
/// environment and context are unchanged and nothing below it changed.
@MainActor
func buildCompositeReusing(_ view: any View, ctx: inout BuildContext) -> RenderNode {
    if let node = reusedSubtree(for: view, ctx: ctx) { return node }
    _frameLogBuilt(view, ctx: ctx)
    let build = beginCompositeBuild(ctx: ctx)
    var sub = ctx.descend(typeName(view))
    // Its body (on its copy with its properties connected), and the build
    // of what it returned (a ForEach's rows), with the observable properties
    // they read tracked (ObservationSupport).
    let node = _trackingObservation(at: ctx.path) { buildNode(view: _connectedBody(of: view, ctx: ctx), ctx: &sub) }
    finishCompositeBuild(build, view: view, ctx: ctx, node: node)
    return node
}

/// Last frame's subtree for the composite view at `ctx.path`, when it can be
/// handed back unbuilt.
@MainActor
func reusedSubtree(for view: any View, ctx: BuildContext) -> RenderNode? {
    let runtime = Runtime.shared
    let path = ctx.path
    guard runtime.subtreeReuseEnabled, path != "root", let entry = runtime.buildCache[path],
          type(of: entry.view) == type(of: view),
          entry.navigationLevel == ctx.navigationLevel,
          entry.navigation == ctx.navigation.map(ObjectIdentifier.init),
          !runtime.hasDirtyState(under: path),
          runtime.sameEnvironment(entry.env, ctx.env),
          reuseEqual(entry.view, view),
          entry.context == runtime.reuseContext(),
          entry.styles.matches(runtime),
          entry.bindingDependencies.isDisjoint(with: runtime.buildDirtyKeys)
    else { return nil }
    // What it read through bindings, for the views around it to depend on.
    _bindingReadKeys += entry.bindingDependencies
    // Handed to the views around it again: what they do to its node now is
    // recorded afresh (InPlace.swift).
    if let site = runtime.rebuildSites[path], site.node === entry.node {
        site.mutators.removeAll()
        site.pinned = false
        entry.node.rebuildSite = site
    }
    runtime.touchBuildCache(path)
    runtime.noteInnerCacheEntry(path)
    runtime.replayFrameEffects(entry.effects)
    runtime.reusedSubtrees &+= 1
    return entry.node
}

/// Two environments compared in the frame being built, and the answer.
struct _ComparedEnvironments {
    let before: EnvironmentValues
    let now: EnvironmentValues
    let same: Bool
}

extension Runtime {
    /// `_sameForReuse`, asked once for views beside each other: a list's rows
    /// have one environment, last frame's and this one's, and comparing it
    /// costs more than comparing a row. (Kept, neither is changed in place.)
    func sameEnvironment(_ before: EnvironmentValues, _ now: EnvironmentValues) -> Bool {
        if before._storage === now._storage { return true }
        if let last = comparedEnvironments, last.before._storage === before._storage, last.now._storage === now._storage { return last.same }
        environmentsCompared &+= 1
        let same = before._sameForReuse(now)
        if buildingFrame { comparedEnvironments = _ComparedEnvironments(before: before, now: now, same: same) }
        return same
    }
}

/// A composite view's build in progress (its body is evaluated by the
/// caller, through `_connectedBody`, which connects its state).
struct _CompositeBuild {
    let volatility: Int
    let context: String
    let styles: _BuildStyleStacks
    /// Identified bindings read before the build (a build that reads one's
    /// value is not reusable: only the binding is compared).
    let bindingReads: Int
    /// When it started (the frame log's timing; 0 when off).
    var started = 0.0
    /// The context stacks it was built in (nil when sites are not kept).
    let stacks: _BuildStacks?
    /// Built as the one view its body came to among a container's
    /// children (InPlace.swift).
    var asPart = false
}

func beginCompositeBuild(ctx: BuildContext) -> _CompositeBuild {
    let runtime = Runtime.shared
    let build = _CompositeBuild(
        volatility: runtime.buildVolatility,
        context: runtime.subtreeReuseEnabled ? runtime.reuseContext() : "",
        styles: _BuildStyleStacks(runtime),
        bindingReads: _bindingReadKeys.count,
        started: _frameLogStart(),
        stacks: runtime.keepsRebuildSites ? runtime.buildStacks : nil)
    runtime.buildCacheInnerStack.append([])
    runtime.stateOwnerStack.append([])
    runtime.buildEffectStack.append([])
    runtime.stateReadStack.append([])
    runtime.compositePathStack.append(ctx.path)
    return build
}

/// Ends a composite view's build with the node it produced: kept for reuse
/// when nothing in the build was volatile and the view's inputs compare.
func finishCompositeBuild(_ build: _CompositeBuild, view: any View, ctx: BuildContext, node: RenderNode) {
    let runtime = Runtime.shared
    if build.started != 0 { _frameLogTime(view, started: build.started) }
    let inner = runtime.buildCacheInnerStack.removeLast()
    let owners = runtime.stateOwnerStack.removeLast()
    let effects = runtime.popFrameEffects()
    runtime.noteStateReads(path: ctx.path, runtime.stateReadStack.removeLast())
    runtime.compositePathStack.removeLast()
    if !runtime.severalViewPaths.isEmpty { runtime.severalViewPaths.remove(ctx.path) }
    if let stacks = build.stacks, ctx.path != "root" {
        // Its node is also the one an inner view's build ended with: that
        // view is built with this one (InPlace.swift).
        if let innerSite = node.rebuildSite, innerSite.node === node, innerSite.path != ctx.path { innerSite.pinned = true }
        let site = _RebuildSite(path: ctx.path, view: view, ctx: ctx, stacks: stacks, asPart: build.asPart,
                                reachingEffects: effects.filter { !$0.local }.map(\.same), node: node)
        node.rebuildSite = site
        runtime.rebuildSites[ctx.path] = site
    }
    if runtime.subtreeReuseEnabled, ctx.path != "root",
       runtime.buildVolatility == build.volatility,
       let dependencies = _bindingDependencies(since: build.bindingReads, path: ctx.path),
       _frameLogTypeFact("comparable", type(of: view), { reuseComparable(view) }) {
        node.isReusedSubtreeRoot = true
        runtime.buildCache[ctx.path] = _BuildCacheEntry(
            view: view, env: ctx.env, context: build.context, navigationLevel: ctx.navigationLevel,
            navigation: ctx.navigation.map(ObjectIdentifier.init), styles: build.styles, node: node, inner: inner, effects: effects,
            bindingDependencies: dependencies, owners: owners)
        runtime.buildCacheTouched.insert(ctx.path)
        runtime.noteInnerCacheEntry(ctx.path)
    } else {
        if runtime.subtreeReuseEnabled {
            // Nor is the build before it, which this one takes the place of:
            // a frame built in place lets go of no entry by itself, and the
            // view given its old inputs again would show what it was then.
            runtime.buildCache[ctx.path] = nil
            _frameLogNotKept(path: ctx.path, volatile: runtime.buildVolatility != build.volatility,
                             bindingRead: _bindingDependencies(since: build.bindingReads, path: ctx.path) == nil)
        }
        // Not reusable itself: what was reusable inside it stays reachable
        // through the views around it, and so do the views it reached.
        for entry in inner { runtime.noteInnerCacheEntry(entry) }
        runtime.forwardStateOwners(owners)
    }
}

/// Ends a composite view's build that produced no single node (a view whose
/// body is several list rows): it is not kept, what was inside it is.
func abandonCompositeBuild(_ build: _CompositeBuild) {
    let runtime = Runtime.shared
    let inner = runtime.buildCacheInnerStack.removeLast()
    runtime.forwardStateOwners(runtime.stateOwnerStack.removeLast())
    _ = runtime.popFrameEffects()
    // Read by a view that is several rows: the view around it reads it.
    let reads = runtime.stateReadStack.removeLast()
    let path = runtime.compositePathStack.removeLast()
    if runtime.stateReadStack.isEmpty {
        // Without an enclosing build, record the reader itself. A binding
        // can belong to a sibling whose rebuild would miss this view.
        runtime.noteStateReads(path: path, reads)
    } else {
        runtime.stateReadStack[runtime.stateReadStack.count - 1] += reads
    }
    // Its volatile builds are the view's around it.
    runtime.severalViewPaths.insert(path)
    // (A site of when it was one view says that the view is gone.)
    runtime.rebuildSites[path] = nil
    // (And what was kept of it then is an older build, as above.)
    if runtime.subtreeReuseEnabled { runtime.buildCache[path] = nil }
    if runtime.volatileOwnersBuilding.remove(path) != nil {
        runtime.volatileOwnersBuilding.insert(runtime.compositePathStack.last ?? "root")
    }
    for entry in inner { runtime.noteInnerCacheEntry(entry) }
}

// MARK: - Comparing inputs

/// Whether two values of a view's inputs are the same, the way SwiftUI
/// compares a view's fields: Equatable values by `==`, other structs, enums
/// and tuples field by field. Closures, class instances and anything else
/// that cannot be compared are never the same (the view rebuilds).
func reuseEqual(_ a: Any, _ b: Any, depth: Int = 0) -> Bool {
    // Different views in an erased input can have identical fields and
    // still build different content.
    guard type(of: a) == type(of: b) else { return false }
    // A struct, by its type's plan (ReusePlan.swift): no reflection.
    if let planned = _plannedReuseEqual(a, b, depth: depth) { return planned }
    switch _generalComparison(of: type(of: a)) {
    case .never:
        return false
    case .binding:
        // Bindings to the same state (its identity) read and write the same
        // value.
        guard let x = a as? _IdentifiedBinding, let y = b as? _IdentifiedBinding else { break }
        guard let identity = x._reuseIdentity else { return false }
        return identity == y._reuseIdentity
    case .transparent:
        // `@Environment` reads the environment, compared separately. (A
        // `@State` is compared by its location, by its type's plan.)
        return true
    case .equatable(let same):
        return same(a, b)
    case .other:
        break
    }
    #if canImport(Observation)
    // The same `@Observable` model: what the view reads of it is tracked.
    if let same = _sameObservableInstance(a, b) { return same }
    #endif
    guard depth < 8 else { return false }
    let ma = Mirror(reflecting: a)
    let mb = Mirror(reflecting: b)
    switch ma.displayStyle {
    case .struct?, .tuple?, .optional?, .collection?:
        break
    case .enum?:
        // Payload-free cases have no children: compare the case.
        if ma.children.isEmpty, mb.children.isEmpty { return "\(a)" == "\(b)" }
    default:
        return false
    }
    guard ma.children.count == mb.children.count else { return false }
    for (x, y) in zip(ma.children, mb.children) {
        if x.label != y.label || !reuseEqual(x.value, y.value, depth: depth + 1) { return false }
    }
    return true
}

/// Whether a view's inputs can be compared at all (no closures, class
/// instances or bindings among them).
func reuseComparable(_ value: Any, depth: Int = 0) -> Bool {
    if _metadataKind(type(of: value)) == 0x302 { return false }
    if let planned = _plannedReuseComparable(value, depth: depth) { return planned }
    switch _generalComparison(of: type(of: value)) {
    case .never: return false
    case .binding: if let binding = value as? _IdentifiedBinding { return binding._reuseIdentity != nil }
    case .transparent, .equatable: return true
    case .other: break
    }
    #if canImport(Observation)
    if _sameObservableInstance(value, value) != nil { return true }
    #endif
    guard depth < 8 else { return false }
    let mirror = Mirror(reflecting: value)
    switch mirror.displayStyle {
    case .struct?, .tuple?, .optional?, .collection?, .enum?:
        return mirror.children.allSatisfy { reuseComparable($0.value, depth: depth + 1) }
    default:
        return false
    }
}

/// How a value of a type with no plan (an enum, an optional, a standard
/// type) compares, asked once per type: each question of a conformance
/// (`as? any Equatable`) went through the runtime's conformance lookup on
/// every comparison, every frame.
enum _GeneralComparison {
    /// A closure: never the same.
    case never
    case binding
    case transparent
    /// Its `==`, the values cast to the type.
    case equatable((Any, Any) -> Bool)
    case other
}

func _generalComparison(of type: Any.Type) -> _GeneralComparison {
    let id = ObjectIdentifier(type)
    if let known = _generalComparisons[id] { return known }
    let made: _GeneralComparison
    if _metadataKind(type) == 0x302 {
        made = .never
    } else if _isBindingType(type) {
        // (Known by descriptor, before Equatable is asked, which a binding
        // is not.)
        made = .binding
    } else if _isReuseTransparentType(type) {
        made = .transparent
    } else if let equatable = type as? any Equatable.Type {
        made = .equatable(_sameByEquatable(equatable))
    } else {
        made = .other
    }
    _generalComparisons[id] = made
    return made
}

// Unguarded: read and written only by builds, which all run on the main
// actor. A build off the main thread (encoding a snapshot elsewhere, say)
// would race it: guard it with a lock, or make it the runtime's, first.
nonisolated(unsafe) private var _generalComparisons: [ObjectIdentifier: _GeneralComparison] = [:]

private func _sameByEquatable<T: Equatable>(_: T.Type) -> (Any, Any) -> Bool {
    { a, b in
        guard let x = a as? T, let y = b as? T else { return false }
        return x == y
    }
}

/// Property wrappers whose changes the reuse check sees another way.
protocol _ReuseTransparentProperty {}
extension Environment: _ReuseTransparentProperty {}

extension EnvironmentValues {
    /// Whether a subtree built under `self` would build the same under
    /// `other`. Closures compare by presence (an `onSubmit` or `dismiss` in
    /// scope comes from the same presentation or field frame to frame);
    /// custom values by `==` when they are Equatable.
    func _sameForReuse(_ other: EnvironmentValues) -> Bool {
        // Not the transaction's animation: a subtree whose inputs, state and
        // environment are otherwise the same has nothing that animation would
        // move (the animator interpolates values whose targets changed, and
        // a view mid-animation makes its build volatile). Compared, every
        // view was rebuilt on each frame in or out of a `withAnimation`, a
        // chat's reveal and settling among them.
        // The same storage: no copy of it was changed since.
        if _storage === other._storage { return true }
        guard font == other.font, foregroundColor == other.foregroundColor, tint == other.tint,
              foregroundColorSet == other.foregroundColorSet, fontSet == other.fontSet,
              labelsHidden == other.labelsHidden, formRow == other.formRow,
              containerAlignment == other.containerAlignment,
              (onSubmit == nil) == (other.onSubmit == nil),
              (refresh == nil) == (other.refresh == nil),
              textFieldStyle == other.textFieldStyle, listStyle == other.listStyle,
              listRowSeparators == other.listRowSeparators, outlineLevel == other.outlineLevel,
              listRowInsets == other.listRowInsets, listRowBackground == other.listRowBackground,
              // A view can't be compared: an environment holding one is
              // never taken to be the same.
              listRowBackgroundView == nil, other.listRowBackgroundView == nil,
              scrollIndicatorsHidden == other.scrollIndicatorsHidden,
              scrollContentBackgroundHidden == other.scrollContentBackgroundHidden,
              defaultMinListRowHeight == other.defaultMinListRowHeight,
              scrollDismissesKeyboard == other.scrollDismissesKeyboard,
              scrollBounceBehavior == other.scrollBounceBehavior,
              _isScrollEnabled == other._isScrollEnabled,
              scrollEdgeTop == other.scrollEdgeTop, scrollEdgeBottom == other.scrollEdgeBottom,
              keyboardType == other.keyboardType, autocapitalization == other.autocapitalization,
              autocorrectionDisabled == other.autocorrectionDisabled,
              truncationMode == other.truncationMode, minimumScaleFactor == other.minimumScaleFactor,
              menuIndicatorHidden == other.menuIndicatorHidden,
              textCase == other.textCase, lineSpacing == other.lineSpacing,
              opacity == other.opacity, _isEnabled == other._isEnabled, lineLimit == other.lineLimit,
              lineRange == other.lineRange,
              colorScheme == other.colorScheme,
              horizontalSizeClass == other.horizontalSizeClass,
              verticalSizeClass == other.verticalSizeClass,
              tabIconSize == other.tabIconSize,
              custom.count == other.custom.count, objects.count == other.objects.count,
              environmentObjects.count == other.environmentObjects.count
        else { return false }
        for (key, value) in custom {
            guard let theirs = other.custom[key], reuseEqual(value, theirs) else { return false }
        }
        for (key, object) in objects {
            guard let theirs = other.objects[key], theirs === object else { return false }
        }
        for (key, object) in environmentObjects {
            guard let theirs = other.environmentObjects[key], theirs === object else { return false }
        }
        return true
    }
}

// Wrappers over state the core cannot see change per view. (Not the
// observed objects: a change to one marks the views observing it, as a
// `@State` write does — ObservableObject.swift.)
extension AppStorage { var _blocksSubtreeReuse: Bool { true } }
// Not `@FocusState`: it is a `@State` underneath (the same storage slot,
// written when the host moves focus), so a change to it marks its view
// changed as any state does; treated as unseen, it made the view holding it
// (a composer) and every view around it rebuild on every frame.

// MARK: - Lazy list rows

/// The rows of a List built this frame: around what the host shows, and
/// any row a scroll request is after.
struct _ListBuildWindow {
    let ranges: [ClosedRange<Int>]
    let extra: Set<Int>
    /// Rows in the ranges left for a later frame (see `listNewRowsPerFrame`).
    var deferred: Set<Int> = []
    func contains(_ index: Int) -> Bool {
        extra.contains(index) || (ranges.contains { $0.contains(index) } && !deferred.contains(index))
    }
}

/// What a list cell's tap does: looked up when tapped, so a cell kept from an
/// earlier frame does what its row does now.
final class _RowTap {
    var action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
}

/// A List row's cell as built last frame, and what it was built from.
struct _ListCell {
    let content: RenderNode?
    let placeholder: Bool
    let selectable: Bool
    let selected: Bool
    let hidesSeparator: Bool
    let cell: RenderNode
    /// The exact NavigationLink whose action belongs to this cell.
    let link: RenderNode?
    /// What a tap on it selects, set to the list's selection of today.
    var select: _RowTap? = nil
    /// A span's rows (its cell's `rowSpan`), by their places.
    var spanPaths: [String]? = nil
}

extension Runtime {
    /// Rows beyond what the host shows that are built too, so a scroll
    /// finds them ready.
    static let listOverscan = 100
    /// How near the edge of the built rows the shown ones may come before
    /// the list is built again: a rebuild is a whole render, so it should
    /// come seldom while scrolling (tall rows cross many rows a fling).
    static let listRebuildMargin = 30
    /// Rows built at each end of a list the host has not reported on yet
    /// (a chat opens at its end).
    static let listInitialRows = 30
    /// Rows a frame builds that the last frame did not, beyond those on
    /// screen: a page of earlier rows put in above the reader would otherwise
    /// all be built in one frame (the overscan's worth of new rows, whole
    /// messages laid out), and that frame came late. The rest follow in the
    /// next frames, nearest first; they are off screen meanwhile.
    static let listNewRowsPerFrame = 24

    /// Which of a list's rows to build this frame (`rowPaths`: each row's
    /// place in the list's content).
    func listBuildWindow(list: String, rowPaths: [String]) -> _ListBuildWindow {
        let count = rowPaths.count
        guard count > 0 else { return _ListBuildWindow(ranges: [], extra: []) }
        var ranges: [ClosedRange<Int>]
        // A report that saw the whole list (a thread still loading: its
        // placeholder and status rows) says nothing about where a longer one
        // is shown: it is built as it opens, at both ends.
        if let visible = listVisibleRows[list], let shown = listRowCounts[list],
           count > shown, visible.lowerBound == 0, visible.upperBound >= shown - 1 {
            listVisibleRows[list] = nil
            listVisibleAnchor[list] = nil
            listEpochs[list, default: 0] += 1
        }
        // What the host showed, where its top row is now: rows loaded above
        // move it down; rows that are not these rows at all (another
        // conversation in the same pane) leave nothing to follow, and the
        // list is built as it opens, at both ends.
        if var visible = listVisibleRows[list], let anchor = listVisibleAnchor[list] {
            let at = visible.lowerBound < count && rowPaths[visible.lowerBound] == anchor
                ? visible.lowerBound : rowPaths.firstIndex(of: anchor)
            if let at {
                visible = at...(at + visible.count - 1)
                listVisibleRows[list] = visible
            } else {
                listVisibleRows[list] = nil
                listVisibleAnchor[list] = nil
                listEpochs[list, default: 0] += 1
            }
        }
        var deferred: Set<Int> = []
        if let visible = listVisibleRows[list], listBuiltPaths[list] == nil {
            // Back in the tree after a frame without it (a stack's level
            // popped back to, a tab selected again): nothing it built is
            // left. The rows its host shows, and the margin within which
            // the host's reports build no more (listWindowReported), are
            // built now, in this frame; the overscan beyond them as the
            // reader scrolls on, as when the window first moves. Not the
            // whole overscan at once: built ahead of what shows, it was most
            // of a pop's work, all in the frame that shows the list again.
            let margin = Runtime.listRebuildMargin
            let shown = min(visible.lowerBound, count - 1)...min(max(visible.upperBound, visible.lowerBound), count - 1)
            let lower = max(0, shown.lowerBound - margin)
            ranges = [lower...min(count - 1, shown.upperBound + margin)]
        } else if let visible = listVisibleRows[list] {
            let lower = max(0, min(visible.lowerBound, count - 1) - Runtime.listOverscan)
            let upper = min(count - 1, visible.upperBound + Runtime.listOverscan)
            ranges = [lower...max(lower, upper)]
            // Off screen and not built last frame: a few a frame.
            let built = listBuiltPaths[list] ?? []
            let shown = min(visible.lowerBound, count - 1)...min(max(visible.upperBound, visible.lowerBound), count - 1)
            var fresh: [Int] = []
            for index in lower...max(lower, upper) where !shown.contains(index) && !built.contains(rowPaths[index]) {
                fresh.append(index)
            }
            if fresh.count > Runtime.listNewRowsPerFrame {
                fresh.sort { distance($0, to: shown) < distance($1, to: shown) }
                deferred = Set(fresh[Runtime.listNewRowsPerFrame...])
                // The rest next frame: the list builds again then.
                stateDidChange(key: list + "#window")
                requestFrame()
            }
        } else {
            let head = 0...min(count - 1, Runtime.listInitialRows - 1)
            let tail = max(0, count - Runtime.listInitialRows)...(count - 1)
            // A list that opens at its end (a chat) builds its end alone:
            // its first rows are far off screen, and a row there that loads
            // more when it appears (an earlier page) would load on opening.
            ranges = listsAnchoredAtBottom.contains(list) ? [tail] : [head, tail]
        }
        // A scroll request for a row's `ForEach` id builds that row, for the
        // few frames the host takes to act on it.
        var extra: Set<Int> = []
        if let request = pendingScroll {
            if request.tick != scrollRequestSeen.tick {
                scrollRequestSeen = (request.tick, 0)
            }
            scrollRequestSeen.frames += 1
            if scrollRequestSeen.frames <= 8 {
                let marker = "/fe-" + _pathSegment(request.target)
                let known = listRowTargets[list]?[request.target]
                for (index, path) in rowPaths.enumerated() where path.hasSuffix(marker) || path == known {
                    extra.insert(index)
                }
            }
        }
        listBuiltRows[list] = ranges
        listRowCounts[list] = count
        if listRowPaths[list] != rowPaths {
            if let old = listRowPaths[list] {
                for path in old { listRowIndex[path] = nil }
            }
            var repeated = false
            for (index, path) in rowPaths.enumerated() {
                // (An earlier row of these at the same place; not an entry
                // left from before the build cache was reset.)
                if let earlier = listRowIndex.updateValue((list, index), forKey: path), earlier.list == list,
                   earlier.index < index, rowPaths[earlier.index] == path {
                    repeated = true
                }
            }
            if repeated { listsWithRepeatedRows.insert(list) } else { listsWithRepeatedRows.remove(list) }
            appearanceRowPaths.removeAll(keepingCapacity: true)
        }
        listRowPaths[list] = rowPaths
        var builtPaths: Set<String> = []
        for range in ranges {
            for index in range where !deferred.contains(index) { builtPaths.insert(rowPaths[index]) }
        }
        listBuiltPaths[list] = builtPaths
        return _ListBuildWindow(ranges: ranges, extra: extra, deferred: deferred)
    }

    /// The lists with a row for `target` (a `ForEach` id, or a view's `.id`
    /// in a row) that they have not built.
    func listsMissingScrollTarget(_ target: String) -> [String] {
        let marker = "/fe-" + _pathSegment(target)
        return listRowPaths.compactMap { list, paths in
            // (A list in a hidden navigation level is left as it is.)
            guard !isInHiddenNavigationLevel(list) else { return nil }
            let known = listRowTargets[list]?[target]
            guard let path = paths.first(where: { $0.hasSuffix(marker) || $0 == known }) else { return nil }
            return (listBuiltPaths[list] ?? []).contains(path) ? nil : list
        }
    }

    /// Whether the list at `list` has the row the pending scroll request is
    /// for (worked out once per request and row count): only that list is
    /// handed the request, so the others' encoding stays cached.
    func listHoldsScrollTarget(_ list: String) -> Bool {
        guard let request = pendingScroll, !isInHiddenNavigationLevel(list) else { return false }
        let rows = listRowCounts[list]
        if let memo = scrollTargetMemo[list], memo.tick == request.tick, memo.rows == rows { return memo.holds }
        let marker = "/fe-" + _pathSegment(request.target)
        let known = listRowTargets[list]?[request.target]
        let holds = (listRowPaths[list] ?? []).contains { $0.hasSuffix(marker) || $0 == known }
        scrollTargetMemo[list] = (request.tick, rows, holds)
        return holds
    }

    private func distance(_ index: Int, to range: ClosedRange<Int>) -> Int {
        index < range.lowerBound ? range.lowerBound - index : index - range.upperBound
    }

    /// The lazy lists with rows they haven't built, each with its row count
    /// and what its host last showed: what a driver (drive/driver) pages
    /// through for a target on no row built.
    package var listsWithUnbuiltRows: [(list: String, rows: Int, shown: ClosedRange<Int>?)] {
        listRowPaths.compactMap { list, paths in
            // (Not a list in a navigation level hidden under its stack's top.)
            guard !isInHiddenNavigationLevel(list) else { return nil }
            return (listBuiltPaths[list]?.count ?? 0) < paths.count ? (list, paths.count, listVisibleRows[list]) : nil
        }.sorted { $0.list < $1.list }
    }

    /// Builds rows `rows` of `list` as though its host showed them (a driver
    /// reaching a row off screen); given nil, what it showed before any.
    package func showListRows(_ list: String, _ rows: ClosedRange<Int>?) {
        if let rows, let count = listRowCounts[list] {
            listWindowReported(list: list, value: "\(rows.lowerBound),\(rows.upperBound),\(count)")
        } else {
            listVisibleRows[list] = nil
            listVisibleAnchor[list] = nil
        }
        stateDidChange(key: list + "#window")
        requestFrame()
    }

    /// The host shows rows `first,last` of the list: rebuild when that
    /// comes near the edge of what was built.
    func listWindowReported(list: String, value: String) {
        // A list in a navigation level hidden under its stack's top shows
        // nothing: what it built stays as it was.
        if isInHiddenNavigationLevel(list) { return }
        let parts = value.split(separator: ",")
        guard parts.count >= 2, let first = Int(parts[0]), let last = Int(parts[1]), first <= last else { return }
        // A host that says which build it saw ("first,last,rows"): a report
        // about rows since replaced (a thread's loading rows, reported after
        // its transcript arrived) would place the new rows where the old
        // ones were.
        if parts.count >= 3, let rows = Int(parts[2]), rows != listRowCounts[list] { return }
        listVisibleRows[list] = first...last
        if let paths = listRowPaths[list], first < paths.count { listVisibleAnchor[list] = paths[first] }
        // Rows come on screen and leave it as the reader scrolls: their
        // onAppear/onDisappear now, without a render.
        reconcileAppearances()
        let margin = Runtime.listRebuildMargin
        // The margin stops at the list's ends: at the bottom of a chat there
        // is nothing further to build.
        let lastRow = (listRowCounts[list] ?? Int.max) - 1
        let covered = (listBuiltRows[list] ?? []).contains {
            $0.lowerBound <= max(0, first - margin) && min(lastRow, last + margin) <= $0.upperBound
        }
        if !covered {
            // The list builds the rows now near what is shown (the views
            // around it are not reused across that).
            stateDidChange(key: list + "#window")
            requestFrame()
        }
    }
}

/// An `AsyncImage` reads its image's load status only while loading: once
/// the image is ready (which it stays), or when the host draws it itself
/// (the plain form, a vector or animated format), its node depends on its
/// inputs alone, and rows holding it can be reused.
extension AsyncImage: _ReusableBuild {
    func _buildsPurely(_ ctx: BuildContext) -> Bool {
        guard let url, makeContent != nil, makePlaceholder != nil else { return true }
        let source = url.absoluteString
        if isNativeImageFormat(source) { return true }
        if case .ready = Runtime.shared.host?.imageInfo(source, isRemote: true) ?? .loading { return true }
        return false
    }
}

/// When `path` runs on past `prefix` (byte for byte), the byte after it;
/// nil otherwise. Compares the UTF-8 buffers directly: build paths are long
/// and share long prefixes.
func _byteAfterPrefix(_ path: String, _ prefix: String) -> UInt8? {
    var path = path
    var prefix = prefix
    return path.withUTF8 { p -> UInt8? in
        prefix.withUTF8 { q -> UInt8? in
            guard p.count > q.count else { return nil }
            var i = 0
            while i < q.count {
                if p[i] != q[i] { return nil }
                i += 1
            }
            return p[q.count]
        }
    }
}

/// The last `count` components of a build path ("a/b/c", 2: "b/c"), found
/// in its UTF-8 bytes: split by Characters, a long path took a wasm
/// interpreter over a millisecond (the frame log's names of paths).
func _pathTail(_ path: String, _ count: Int) -> String {
    var path = path
    return path.withUTF8 { bytes -> String in
        var seen = 0
        var i = bytes.count
        while i > 0 {
            i -= 1
            guard bytes[i] == UInt8(ascii: "/") else { continue }
            seen += 1
            if seen == count { return String(decoding: UnsafeBufferPointer(rebasing: bytes[(i + 1)...]), as: UTF8.self) }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

extension RenderNode {
    /// A List whose scroll is anchored at its bottom (`defaultScrollAnchor`):
    /// remembered by the list's path, for how its rows are first built.
    @MainActor
    func noteListAnchor() {
        guard isList, let path = identityPath, let anchor = scrollAnchor else { return }
        if anchor.y == 1 { Runtime.shared.listsAnchoredAtBottom.insert(path) }
    }
}

// MARK: - `.equatable()`

/// A view compared by its content's `==` alone (`.equatable()`), as
/// SwiftUI's `EquatableView` is: unchanged by that, its body is not
/// evaluated again and its subtree is kept, whatever else its fields hold
/// (a closure, a value its `==` leaves out). A view that is `Equatable`
/// without it is compared field by field where its fields can all be
/// compared cheaply, and by `==` otherwise.
public struct EquatableView<Content> where Content: Equatable, Content: View {
    public var content: Content

    nonisolated public init(content: Content) {
        self.content = content
    }

    public typealias Body = Never
}

extension EquatableView: View {}

extension EquatableView: _PrimitiveView, _ReusableBuild {
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        buildNode(view: _EquatableContent(content: content), ctx: &ctx)
    }
}

extension View where Self: Equatable {
    /// This view, compared with its last value by `==` before its body is
    /// evaluated again (SwiftUI's).
    nonisolated public func equatable() -> EquatableView<Self> {
        EquatableView(content: self)
    }
}

/// A type whose reuse plan is its `==` (ReusePlan.swift).
protocol _ComparedByEquality {
    static var _equalStep: (UnsafeRawPointer, UnsafeRawPointer) -> Bool { get }
}

/// An `EquatableView`'s content, as the composite view kept for reuse: the
/// same when its content is `==`.
struct _EquatableContent<Content: View & Equatable>: _ComparedByEquality {
    let content: Content

    static var _equalStep: (UnsafeRawPointer, UnsafeRawPointer) -> Bool {
        { a, b in
            a.assumingMemoryBound(to: Self.self).pointee.content == b.assumingMemoryBound(to: Self.self).pointee.content
        }
    }
}

// (The view conformance in an extension: on the type, it would make the
// whole type main-actor isolated, its comparison too.)
extension _EquatableContent: View {
    var body: Content { content }
}
