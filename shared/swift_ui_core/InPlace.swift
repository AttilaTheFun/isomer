// Building one view again in place. A frame whose changes are all state
// that views own (a `@State` write, an observed model's change, a list's
// window) builds again only the views owning that state, each where it
// stands in last frame's tree, instead of the tree from its root down to
// them. SwiftUI re-evaluates only the bodies whose dependencies changed;
// the core built every view above a change (most of them reused, but each
// one on the way down built, and those holding closures rebuilt whole). In
// Visor each step of a chat's reveal rebuilt the app's root, its split view
// and the sidebar's chrome: 80 of each 100 ms.
//
// Each composite's build is kept as a rebuild site: its view, the context
// it was built in (path, environment, navigation, the style stacks, the
// split column) and the node it built. A partial frame:
//   - finds, for each key written, the nearest site at or above the view
//     owning it that can be built alone;
//   - builds each such site again from its view and context (views inside
//     it are reused as in any build);
//   - makes again what the modifiers around it did to its node in place
//     (an `.onAppear`, an `.id`, a frame's flags), recorded as they ran;
//   - puts the new node where the old one was in last frame's tree, marks
//     the nodes above it changed (`contentEpoch`, for the encoder's cached
//     flattenings), and adds what it read, kept and registered to the
//     cached views above it (whose subtree it now is).
// A frame in which nothing was written (or only state of views that are
// gone) builds nothing: last frame's tree is this frame's.
// A site can be built alone when nothing about it reaches outside it:
//   - no registration in it is read by a container above it (a title, a
//     toolbar item, a URL handler: `registerFrameEffect`'s, unless local),
//     or what it registers for them is what it registered last time (a
//     screen's own navigation title, `registerFrameEffect(same:)`);
//   - no view around it changed its node in a way that cannot be made again
//     (a list's row environment: `pinRebuildSite`), and its node is not also
//     an enclosing view's;
//   - its node's kind and size behaviour come out the same (what the
//     containers above it read while they were built).
// A build that read or registered runtime state (a volatile build: a
// control reading its binding, an `@AppStorage`, a value animating) is
// redone every frame: the composite it was in is a site of its own each
// frame, built alone like any other, unless it has none that can be built
// alone (it is in the root's own body). Built again, a site must leave the
// frame's registrations as they were (the presentations, the URL handlers,
// the navigation stacks, the search field, the colour scheme): those are
// made afresh only by a whole build, so a site that makes them again (a
// sheet it presents) has the frame built whole.
// And a frame is partial only when nothing else could have changed: the
// root's environment is the same (colour scheme, scene phase), the
// renderer keeps the tree as given (component-system renderers: the
// self-drawing one, and the headless head, which lays its tree out as that
// one does, expand chrome into it) and no navigation transition is
// running. Otherwise, or when a check fails partway, the whole tree is
// built, as before; the frame and render logs say which check it was.
//
// With `ISO_VERIFY_PARTIAL` in the host's environment (or
// `verifyPartialFrames` set), each partial frame is followed by a whole
// build of the same changes, and a difference between the two trees is
// logged ("[partial] differs …") and counted (`partialMismatches`).

/// A composite view's last build, to build it again alone.
final class _RebuildSite {
    let path: String
    let view: any View
    let ctx: BuildContext
    let stacks: _BuildStacks
    /// Built as the one view its body came to among a container's children
    /// (`appendChildren`), not through `buildNode`.
    let asPart: Bool
    /// What the registrations in its build that reach the views above it
    /// registered (`_FrameEffect.same`, nil where not comparable).
    let reachingEffects: [AnyHashable?]
    /// It can still be built alone: what it registers for the views above
    /// it (a screen's navigation title) is compared with this build's, and
    /// the frame is partial only when they are the same.
    var reachesUpComparably: Bool { reachingEffects.allSatisfy { $0 != nil } }
    weak var node: RenderNode?
    /// What the modifiers around it did to its node in place after it was
    /// built (or reused), in order: made again on a new node.
    var mutators: [_NodeMutator] = []
    /// A view around it changed its node in a way not made again, or its
    /// node is an enclosing view's too: it is built with what is around it.
    var pinned = false

    init(path: String, view: any View, ctx: BuildContext, stacks: _BuildStacks, asPart: Bool, reachingEffects: [AnyHashable?], node: RenderNode) {
        self.path = path
        self.view = view
        self.ctx = ctx
        self.stacks = stacks
        self.asPart = asPart
        self.reachingEffects = reachingEffects
        self.node = node
    }
}

/// What a whole build registers for the frame (`Runtime._frameRegistrations`).
struct _FrameRegistrations: Equatable {
    let presentations: [String]
    let urlHandlers: Int
    let shakeHandlers: Int
    let navigationStacks: Int
    let search: Bool
    let colorScheme: ColorScheme
    let preferredColorScheme: ColorScheme?
}

/// A change a frame built in place made to last frame's tree: `new` put
/// where `old` was (the same node when it changed where it stands), under
/// `trail`, the nodes from the root down to its parent. What an encoder
/// works from instead of the whole tree (TreeEncoder.swift).
package struct _TreeChange {
    package let old: RenderNode
    package let new: RenderNode
    package let trail: [RenderNode]
}

/// A modifier that changed its child's node in place (`_ModifiedView`).
struct _NodeMutator {
    let configure: @MainActor (RenderNode, inout BuildContext) -> RenderNode
    let ctx: BuildContext
}

/// What a build reads besides its `BuildContext`: the style stacks and the
/// split view column being built.
struct _BuildStacks {
    let tabViewStyle: [String]
    let pickerStyle: [String]
    let buttonStyle: [ButtonStyleOption]
    let controlSize: [ControlSize]
    let buttonBorderShape: [ButtonBorderShape]
    let textAlignment: [TextAlignment]
    let labelStyle: [LabelStyleOption]
    let toggleStyle: [ToggleStyleOption]
    let groupBoxStyle: [GroupBoxStyleOption]
    let controlGroupStyle: [ControlGroupStyleOption]
    let tabCustomization: [Binding<TabViewCustomization>?]
    let splitColumn: String?
    let compactSplitBack: (() -> Void)?
}

extension RenderNode {
    /// A view around this node changes it in a way a view built alone would
    /// not have made again: the composite that built it is not built alone.
    func pinRebuildSite() {
        rebuildSite?.pinned = true
    }
}

extension Runtime {
    var buildStacks: _BuildStacks {
        get {
            _BuildStacks(
                tabViewStyle: tabViewStyleStack, pickerStyle: pickerStyleStack, buttonStyle: buttonStyleStack,
                controlSize: controlSizeStack, buttonBorderShape: buttonBorderShapeStack,
                textAlignment: textAlignmentStack, labelStyle: labelStyleStack,
                toggleStyle: toggleStyleStack, groupBoxStyle: groupBoxStyleStack, controlGroupStyle: controlGroupStyleStack, tabCustomization: tabCustomizationStack, splitColumn: splitColumnBuilding,
                compactSplitBack: compactSplitBack)
        }
        set {
            tabViewStyleStack = newValue.tabViewStyle
            pickerStyleStack = newValue.pickerStyle
            buttonStyleStack = newValue.buttonStyle
            controlSizeStack = newValue.controlSize
            buttonBorderShapeStack = newValue.buttonBorderShape
            textAlignmentStack = newValue.textAlignment
            labelStyleStack = newValue.labelStyle
            toggleStyleStack = newValue.toggleStyle
            groupBoxStyleStack = newValue.groupBoxStyle
            controlGroupStyleStack = newValue.controlGroupStyle
            tabCustomizationStack = newValue.tabCustomization
            splitColumnBuilding = newValue.splitColumn
            compactSplitBack = newValue.compactSplitBack
        }
    }

    /// Whether the view at `path` may still be in the tree: its site's node
    /// is alive (or sites are not kept, or a build is under way, or it is the
    /// root or a view whose body is several rows or views, which have none). A change
    /// a view that is gone observed marks nothing: marked, it had the views
    /// still above its place built again.
    func viewMayBeLive(_ path: Substring) -> Bool {
        !keepsRebuildSites || buildingFrame || path == "root" || rebuildSites[String(path)]?.node != nil
            || multiRowViewPaths.contains(String(path)) || severalViewPaths.contains(String(path)) || keptNavigationLevel(at: String(path)) != nil
    }

    /// Whether builds keep their sites (partial frames possible at all).
    /// Self-drawing renderers too (the GPU heads, the headless head): their
    /// chrome is expanded into the tree as it is laid out, which a site built
    /// alone gets as any new subtree does (a site whose node the expansion
    /// replaced is no longer in the tree, and the frame is built whole); their
    /// drawn navigation stacks build impurely, so the views holding them are
    /// built again each frame, as before, and a transition builds whole.
    var keepsRebuildSites: Bool {
        partialFramesEnabled && subtreeReuseEnabled
    }

    /// The sites to build again alone this frame, outermost first; nil when
    /// the frame is to be built whole.
    func planPartialFrame(rootEnv: EnvironmentValues) -> [_RebuildSite]? {
        // Each refusal says its own reason: one label for them all ("the
        // root's environment") sent a look at an environment that was the
        // same frame to frame, when the host drew its chrome.
        guard keepsRebuildSites else {
            notePartialRefused(!partialFramesEnabled ? "partial frames off" : "subtree reuse off")
            return nil
        }
        guard retainedTree != nil, let last = lastRootEnv else { return nil }
        guard !wholeFrameRequested, !treeVolatile, !navTransitionActive else {
            notePartialRefused(wholeFrameRequested ? "asked for" : treeVolatile ? "a volatile build" : "a transition")
            return nil
        }
        guard last.scenePhase == rootEnv.scenePhase else {
            notePartialRefused("the scene phase")
            return nil
        }
        guard last._sameForReuse(rootEnv) else {
            notePartialRefused("the root's environment" + _frameLogEnvironmentDifference(last, rootEnv))
            return nil
        }
        // (The size class is worked out from the width as it is read.)
        guard lastCompactWidth == compactWidth else {
            notePartialRefused("the size class")
            return nil
        }
        var chosen: [String: _RebuildSite] = [:]
        for key in dirtyStateKeys {
            // State of a view that is gone (a task of a closed chat): its
            // place is built again when it is shown again.
            let owner = key.lastIndex(of: "#").map { String(key[..<$0]) } ?? key
            if let site = rebuildSites[owner], site.node == nil { continue }
            // A `@State`: the views whose builds read it, as SwiftUI updates
            // them, not the view owning it (a composer's draft, passed down
            // as a binding, rebuilt the chat around it on every keystroke).
            // One that no build read changes nothing built (a field shows
            // its own text live).
            if stateKeys.contains(key), !keysReadOutsideBuild.contains(key) {
                for reader in stateReaders[key] ?? [] {
                    if let gone = rebuildSites[reader], gone.node == nil { continue }
                    guard reader != "root", let site = rebuildSite(atOrAbove: reader) else {
                        notePartialRefused("no site for \(_pathTail(reader, 2)), a reader")
                        return nil
                    }
                    chosen[site.path] = site
                }
                continue
            }
            guard let site = rebuildSite(owning: key) else {
                // Of a view inside one that left the tree (an animation's
                // key is a primitive's, which has no site of its own: the
                // nearest site above it is the gone view's): nothing to
                // build. (Animations stop with their views,
                // `suspendAnimationsNotAsked`, so this is a key written in
                // the frame its view went.)
                if viewIsGone(owner) { continue }
                notePartialRefused("no site for \(_pathTail(key, 2))")
                return nil
            }
            chosen[site.path] = site
        }
        // The views whose builds read runtime state, built again each frame.
        for owner in volatileOwners {
            if let site = rebuildSites[owner], site.node == nil { continue }
            guard owner != "root", let site = rebuildSite(atOrAbove: owner) else {
                notePartialRefused("no site for \(_pathTail(owner, 2)), a volatile build")
                return nil
            }
            chosen[site.path] = site
        }
        // The outermost: a site inside another is built with it.
        let sites = chosen.values.filter { site in
            !chosen.keys.contains { $0 != site.path && _byteAfterPrefix(site.path, $0) == UInt8(ascii: "/") }
        }
        return sites.sorted { $0.path < $1.path }
    }

    /// Whether the view at `path` left the tree: the nearest site at or above
    /// it was freed (its node, weakly held, is gone with the tree it was in).
    /// No site above it at all says nothing: false.
    func viewIsGone(_ start: String) -> Bool {
        var path = Substring(start)
        while !path.isEmpty, path != "root" {
            if let site = rebuildSites[String(path)] { return site.node == nil }
            guard let slash = path.lastIndex(of: "/") else { return false }
            path = path[..<slash]
        }
        return false
    }

    /// The nearest site at or above the view owning `key` ("<path>#<name>")
    /// that can be built alone; nil when there is none below the root.
    private func rebuildSite(owning key: String) -> _RebuildSite? {
        guard let hash = key.lastIndex(of: "#") else { return rebuildSite(atOrAbove: key) }
        return rebuildSite(atOrAbove: String(key[..<hash]))
    }

    /// The nearest site at or above the view at `start` that can be built
    /// alone.
    private func rebuildSite(atOrAbove start: String) -> _RebuildSite? {
        var path = Substring(start)
        while !path.isEmpty, path != "root" {
            if let site = rebuildSites[String(path)], site.node != nil, !site.pinned, site.reachesUpComparably {
                return site
            }
            guard let slash = path.lastIndex(of: "/") else { return nil }
            path = path[..<slash]
        }
        return nil
    }

    /// A composite's build read these states (its own reads, not those of
    /// the views built inside it): it is their reader until it builds again.
    func noteStateReads(path: String, _ reads: [String]) {
        let new = Set(reads)
        let old = compositeStateReads[path] ?? []
        guard new != old else { return }
        for key in old.subtracting(new) {
            stateReaders[key]?.remove(path)
            if stateReaders[key]?.isEmpty == true { stateReaders[key] = nil }
        }
        for key in new.subtracting(old) { stateReaders[key, default: []].insert(path) }
        compositeStateReads[path] = new.isEmpty ? nil : new
    }

    private func notePartialRefused(_ reason: @autoclosure () -> String?) {
        guard frameLog != nil || renderLogOn, let reason = reason() else { return }
        noteBuiltWhole(reason)
    }

    /// Why this frame is built whole after all, for the frame and render
    /// logs (FrameLog.swift).
    func noteBuiltWhole(_ reason: @autoclosure () -> String) {
        guard frameLog != nil || renderLogOn else { return }
        let reason = reason()
        frameLog?.partial = "whole: " + reason
        noteFrameDetail(reason)
    }

    /// Builds `sites` again where they stand in `tree`. False when one could
    /// not be built alone after all (the frame is then built whole).
    @MainActor
    func buildInPlace(_ sites: [_RebuildSite], in tree: RenderNode) -> Bool {
        if sites.isEmpty { frameLog?.inPlace = ["nothing"] }
        let outside = buildStacks
        defer { buildStacks = outside }
        volatileOwnersBuilding = []
        let registered = _frameRegistrations
        recordingStateOwners = true
        defer { recordingStateOwners = false }
        for site in sites {
            guard let old = site.node, let trail = self.trail(to: old, path: site.path, in: tree), let parent = trail.last else {
                noteBuiltWhole("\(typeName(site.view)) not in the tree")
                return false
            }
            // A presentation it holds is registered by a whole build (and
            // closed, by one that doesn't register it): built with the rest.
            if pendingPresentations.contains(where: { $0.id == site.path || _byteAfterPrefix($0.id, site.path) == UInt8(ascii: "/") }) {
                noteBuiltWhole("\(typeName(site.view)) presents")
                return false
            }
            buildStacks = site.stacks
            var ctx = site.ctx
            // The frame's transaction, unless a modifier above chose another.
            if !ctx.env.animationChosen { ctx.env.animation = transactionAnimation }
            buildCache[site.path] = nil
            buildCacheInnerStack.append([])
            stateOwnerStack.append([])
            buildEffectStack.append([])
            let readsBefore = _bindingReadKeys.count
            let volatilityBefore = buildVolatility
            // In a navigation level kept hidden: built as hidden (its chrome
            // not registered), as the level was.
            let hidden = isInHiddenNavigationLevel(site.path)
            if hidden { hiddenNavigationLevelDepth += 1 }
            // The app's scheme, asked for in here, is asked for again by this
            // build, or let go.
            if schemeChoosers.contains(where: { $0 == site.path || _byteAfterPrefix($0, site.path) == UInt8(ascii: "/") }) {
                if schemeChoosers.count > 1 {
                    noteBuiltWhole("\(typeName(site.view)) asks for a scheme, as another does")
                    return false
                }
                schemeChoosers = []
                preferredColorScheme = nil
            }
            var node = _buildCompositeAlone(site.view, ctx: &ctx, asPart: site.asPart)
            if let built = node {
                for mutator in site.mutators {
                    var mctx = mutator.ctx
                    if mutator.configure(built, &mctx) !== built { node = nil; break }
                }
            }
            if hidden { hiddenNavigationLevelDepth -= 1 }
            let effects = buildEffectStack.removeLast()
            let inner = buildCacheInnerStack.removeLast()
            let owners = stateOwnerStack.removeLast()
            let reads = Array(_bindingReadKeys[min(readsBefore, _bindingReadKeys.count)...])
            guard let node else {
                noteBuiltWhole("\(typeName(site.view)) came to another node")
                return false
            }
            // What it registers for the views above it (a title) must be
            // what it registered before: those views are not built again.
            let reaching = effects.filter { !$0.local }.map(\.same)
            // Losing the last registration also changes what the enclosing view reads.
            if reaching.contains(where: { $0 == nil }) || reaching != site.reachingEffects {
                noteBuiltWhole("\(typeName(site.view)) registers for a view above it")
                return false
            }
            guard _sameLayout(old, node) else {
                noteBuiltWhole("\(typeName(site.view)) changed kind or size behaviour")
                return false
            }
            // What only a whole build makes afresh, as it was.
            guard _frameRegistrations == registered else {
                noteBuiltWhole("\(typeName(site.view)) registers for the frame (a presentation, a stack, the scheme)")
                return false
            }
            guard moveRowLinkTap(from: old, to: node) else {
                noteBuiltWhole("\(typeName(site.view)) is a list row's link that gained or lost its tap")
                return false
            }
            // Retarget the header only after all checks pass, with no
            // second site that could still force a whole build.
            if let nav = ctx.navigation, nav.changesTitleScroll(replacing: old, with: node) {
                guard sites.count == 1, !hidden, pendingSearch == nil, reaching == site.reachingEffects,
                      parent.children.contains(where: { $0 === old }),
                      nav.reattachTitle(from: old, to: node, bodyPath: ctx.descend(typeName(site.view)).path) else {
                    noteBuiltWhole("\(typeName(site.view)) changed the navigation title's scroll")
                    return false
                }
            }
            // The views around it are as they were: what they did to its node
            // holds for the next time it is built alone.
            if let fresh = node.rebuildSite, fresh.node === node { fresh.mutators = site.mutators }
            _replace(old, with: node, in: parent)
            forgetTrails()
            for above in trail {
                // A drawn navigation column also keeps the page directly,
                // one level above the box holding it among the children.
                if above.navigationContent === old { above.navigationContent = node }
                above.contentEpoch &+= 1
            }
            frameChangesBuilding?.append(_TreeChange(old: old, new: node, trail: trail))
            // The cached views above it hold its subtree now: what it read
            // through bindings, the cached views in it and its registrations
            // (local ones) are theirs too. One that read a binding of unknown
            // state, or whose build was volatile (a sheet it now presents,
            // registered by building it, which reusing the views above
            // would not make again), makes them rebuild when next reached.
            let unknownRead = reads.contains("") || buildVolatility != volatilityBefore
            // A navigation level kept around it holds it now too.
            noteBuiltInPlace(at: site.path, old: old, new: node, effects: effects, inner: inner, owners: owners,
                             reads: reads, unknownRead: unknownRead)
            var prefix = Substring(site.path)
            while let slash = prefix.lastIndex(of: "/") {
                prefix = prefix[..<slash]
                let path = String(prefix)
                guard var entry = buildCache[path] else { continue }
                if unknownRead {
                    buildCache[path] = nil
                    continue
                }
                entry.bindingDependencies.formUnion(reads)
                entry.inner += inner
                // The views keeping state that it reached and keeps no
                // entry for (itself, when its inputs can't be compared),
                // each added once: a site built every frame (a volatile
                // one) would add them every frame.
                for owner in owners where !entry.owners.contains(owner) { entry.owners.append(owner) }
                // Its registrations for the views above are theirs already
                // (the same as before); its own bookkeeping is added.
                entry.effects += effects.filter(\.local)
                buildCache[path] = entry
            }
            frameLog?.inPlace.append(typeName(site.view))
        }
        // The views that were inside the sites and are no longer lose their
        // state (State.swift).
        for site in sites { dropStateGone(inside: site.path) }
        // The volatile builds now: those in the sites built are as found.
        let built = sites.map(\.path)
        volatileOwners = volatileOwners.filter { owner in
            !built.contains { owner == $0 || _byteAfterPrefix(owner, $0) == UInt8(ascii: "/") }
        }.union(volatileOwnersBuilding)
        return true
    }

    /// Sets the animating transforms' values on their nodes where they stand
    /// in `tree` (a site built this frame registered its own afresh), and
    /// marks the nodes above them changed for the encoder.
    func moveAnimatedBoxes(_ paths: [String], in tree: RenderNode) {
        for path in paths {
            guard let box = animatedBoxes[path], let node = box.node, let trail = self.trail(to: node, path: path, in: tree) else { continue }
            box.configure(node, box.env, path, animationTime)
            node.contentEpoch &+= 1
            for above in trail { above.contentEpoch &+= 1 }
            frameChangesBuilding?.append(_TreeChange(old: node, new: node, trail: trail))
            frameLog?.inPlace.append("moved " + _pathTail(path, 2))
        }
    }

    /// The frame's registrations that only a whole build makes afresh,
    /// to tell whether a site built alone made any of them again.
    private var _frameRegistrations: _FrameRegistrations {
        _FrameRegistrations(
            presentations: pendingPresentations.map(\.id), urlHandlers: openURLHandlers.count,
            shakeHandlers: shakeHandlers.count,
            navigationStacks: navigationStates.count, search: pendingSearch != nil,
            colorScheme: colorScheme, preferredColorScheme: preferredColorScheme)
    }
}

/// Builds a composite view (not reusing it), as `buildCompositeReusing` or a
/// container's `appendChildren` does; nil when a body that was one view
/// among a container's children comes to several now.
@MainActor
func _buildCompositeAlone(_ view: any View, ctx: inout BuildContext, asPart: Bool) -> RenderNode? {
    _frameLogBuilt(view, ctx: ctx)
    var build = beginCompositeBuild(ctx: ctx)
    build.asPart = asPart
    var sub = ctx.descend(typeName(view))
    guard asPart else {
        let node = _trackingObservation(at: ctx.path) { buildNode(view: _connectedBody(of: view, ctx: ctx), ctx: &sub) }
        finishCompositeBuild(build, view: view, ctx: ctx, node: node)
        return node
    }
    var parts: [RenderNode] = []
    _trackingObservation(at: ctx.path) { appendChildren(of: _connectedBody(of: view, ctx: ctx), ctx: &sub, into: &parts) }
    guard parts.count == 1 else {
        abandonCompositeBuild(build)
        return nil
    }
    if parts[0].buildPath == nil { parts[0].buildPath = sub.path }
    finishCompositeBuild(build, view: view, ctx: ctx, node: parts[0])
    return parts[0]
}

extension Runtime {
    /// The nodes from `root` down to the parent of `target` (root first),
    /// `target` being the node of the view at `path` (a site's, or a
    /// modifier's at its place); nil when it is not in the tree. Found by
    /// way of the sites above it: the trail to the nearest one, then that
    /// view's own nodes down to `target`, never the views beside it (a
    /// search of the whole tree, once per site and animated value a frame,
    /// cost a frame in proportion to the tree). Where that does not find
    /// it, the whole tree is searched, as before.
    func trail(to target: RenderNode, path: String, in root: RenderNode) -> [RenderNode]? {
        if trailMemoRoot !== root {
            trailMemo.removeAll(keepingCapacity: true)
            trailMemoRoot = root
        }
        if let found = _sitesTrail(to: target, path: Substring(path), in: root, depth: 0) { return found }
        return _trail(to: target, in: root)
    }

    /// The trails found to the sites' nodes, for the frame's other searches
    /// through them (a frame moving many animated values under one view):
    /// forgotten when a node is put in for another (`forgetTrails`).
    func forgetTrails() {
        trailMemo.removeAll(keepingCapacity: true)
        trailMemoRoot = nil
    }

    private func _sitesTrail(to target: RenderNode, path: Substring, in root: RenderNode, depth: Int) -> [RenderNode]? {
        guard depth < 64 else { return nil }
        // The nearest site above `path` whose node is not `target` itself (a
        // view whose body is another view shares that view's node).
        var prefix = path
        var above: (site: _RebuildSite, node: RenderNode)?
        while let slash = prefix.lastIndex(of: "/") {
            prefix = prefix[..<slash]
            if let site = rebuildSites[String(prefix)], let node = site.node, node !== target {
                above = (site, node)
                break
            }
        }
        guard let above else {
            return root === target ? nil : _localTrail(to: target, path: path, from: root, start: [])
        }
        if above.node === root { return _localTrail(to: target, path: path, from: root, start: []) }
        let id = ObjectIdentifier(above.node)
        let upper: [RenderNode]
        if let known = trailMemo[id], known.node === above.node {
            upper = known.trail
        } else {
            guard let found = _sitesTrail(to: above.node, path: Substring(above.site.path), in: root, depth: depth + 1) else { return nil }
            trailMemo[id] = (above.node, found)
            upper = found
        }
        return _localTrail(to: target, path: path, from: above.node, start: upper)
    }
}

/// `start` and the nodes from `from` down to the parent of `target`,
/// searching `from`'s own nodes: not into the nodes of the views built
/// inside it (sites), which `target`, the node of a view of `from`'s own
/// body, is not inside.
private func _localTrail(to target: RenderNode, path: Substring, from: RenderNode, start: [RenderNode]) -> [RenderNode]? {
    let path = String(path)
    var trail = start
    func visit(_ node: RenderNode) -> Bool {
        trail.append(node)
        func reach(_ child: RenderNode) -> Bool {
            if child === target { return true }
            if let site = child.rebuildSite, site.node === child { return false }
            // Built at a place `target`'s is not under (a list's rows beside
            // it): not searched.
            if let built = child.buildPath, built != path, _byteAfterPrefix(path, built) != UInt8(ascii: "/") {
                return false
            }
            return visit(child)
        }
        for child in node.children where reach(child) { return true }
        for child in node.background where reach(child) { return true }
        for child in node.overlay where reach(child) { return true }
        for child in node.mask where reach(child) { return true }
        if let content = node.navigationContent, reach(content) { return true }
        trail.removeLast()
        return false
    }
    return visit(from) ? trail : nil
}

/// The nodes from `root` down to the parent of `target` (root first); nil
/// when `target` is not in the tree.
func _trail(to target: RenderNode, in root: RenderNode) -> [RenderNode]? {
    var trail: [RenderNode] = []
    func visit(_ node: RenderNode) -> Bool {
        trail.append(node)
        for child in node.children where child === target || visit(child) { return true }
        for child in node.background where child === target || visit(child) { return true }
        for child in node.overlay where child === target || visit(child) { return true }
        for child in node.mask where child === target || visit(child) { return true }
        if let content = node.navigationContent, content === target || visit(content) { return true }
        trail.removeLast()
        return false
    }
    return root !== target && visit(root) ? trail : nil
}

/// Puts `new` where `old` is among `parent`'s children.
func _replace(_ old: RenderNode, with new: RenderNode, in parent: RenderNode) {
    if let i = parent.children.firstIndex(where: { $0 === old }) { parent.children[i] = new }
    if let i = parent.background.firstIndex(where: { $0 === old }) { parent.background[i] = new }
    if let i = parent.overlay.firstIndex(where: { $0 === old }) { parent.overlay[i] = new }
    if let i = parent.mask.firstIndex(where: { $0 === old }) { parent.mask[i] = new }
    if parent.navigationContent === old { parent.navigationContent = new }
}

/// Whether two nodes are the same to the containers above them, which read
/// them while they were built: their kind, how they size, and what a list
/// reads of its rows. Compared field by field: described (the case through
/// `Mirror`, each value as text), the comparison cost a keystroke's partial
/// frame more than the view it built.
func _sameLayout(_ a: RenderNode, _ b: RenderNode) -> Bool {
    a.kind.caseIndex == b.kind.caseIndex
        && a.expandsWidth == b.expandsWidth && a.expandsHeight == b.expandsHeight
        && a.fixedWidth == b.fixedWidth && a.fixedHeight == b.fixedHeight
        && a.minWidth == b.minWidth && a.minHeight == b.minHeight
        && a.maxWidth == b.maxWidth && a.maxHeight == b.maxHeight
        && a.spacerAxis == b.spacerAxis && a.scrollTarget == b.scrollTarget
        && a.ownsNavigation == b.ownsNavigation && a.hidesRowSeparator == b.hidesRowSeparator
        && a.isRowPlaceholder == b.isRowPlaceholder && a.isList == b.isList
        && a.formRole == b.formRole && (a.line == nil) == (b.line == nil)
}

// MARK: - Verifying partial frames

/// The tree as text, every field of each node that differs from a new
/// node's, children indented under it: two builds of the same frame read
/// the same. (What layout and the encoder keep on nodes is left out.)
func _describeTree(_ root: RenderNode) -> String {
    var lines: [String] = []
    func visit(_ drawn: RenderNode, _ indent: String, _ role: String) {
        // A host view a self-drawing renderer drew in its place (the tree
        // kept from its last layout): the host view, as a build makes it.
        let node = drawn.semanticNode ?? drawn
        var line = indent + role
        for field in Mirror(reflecting: node).children {
            guard let label = field.label, !_describeSkipped.contains(label) else { continue }
            let value = _describeField(field.value)
            if _describeDefaults[label] != value { line += " \(label)=\(value)" }
        }
        lines.append(line)
        let deeper = indent + "  "
        for child in node.children { visit(child, deeper, "") }
        for child in node.background { visit(child, deeper, "bg ") }
        for child in node.overlay { visit(child, deeper, "ov ") }
        for child in node.mask { visit(child, deeper, "mask ") }
        if let content = node.navigationContent { visit(content, deeper, "nav ") }
    }
    visit(root, "", "")
    return lines.joined(separator: "\n")
}

/// A field as text; a host view's parameters in key order (a dictionary's
/// order is its own, two equal ones printing differently).
private func _describeField(_ value: Any) -> String {
    if let kind = value as? RenderNode.Kind, case .hostView(let spec) = kind {
        let params = spec.params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        return "hostView(\(spec.id) \(spec.kind) [\(params)] \(spec.value) \(spec.options) \(spec.onChange == nil ? "" : "onChange"))"
    }
    return String(describing: value)
}

private let _describeSkipped: Set<String> = [
    "children", "background", "overlay", "navigationContent", "rebuildSite", "contentEpoch",
    "isReusedSubtreeRoot", "frame", "measuredChildSizes", "scrollContentSize",
    // (What layout keeps on a node from its last pass.)
    "measuredInPass", "flexibleInPass", "flexibleKnown", "measuredProposal", "measuredAxis", "measuredSize", "gridColumnWidths", "fitsChosen",
    "laidOutEpoch", "laidOutMutations", "laidOutInputs", "placedEpoch", "placedMutations", "placedInputs",
    "measurePure", "placePure", "placedFrame", "layoutMutations", "chromeExpandedAt", "reportsCheckedAt", "hasReports",
]

nonisolated(unsafe) private var _describeDefaultsMade: [String: String]?
private var _describeDefaults: [String: String] {
    if let made = _describeDefaultsMade { return made }
    var made: [String: String] = [:]
    for field in Mirror(reflecting: RenderNode(kind: .box)).children {
        if let label = field.label { made[label] = String(describing: field.value) }
    }
    _describeDefaultsMade = made
    return made
}

/// What decides which of a list's rows a build builds.
struct _ListWindowState {
    let visible: [String: ClosedRange<Int>]
    let anchors: [String: String]
    let built: [String: [ClosedRange<Int>]]
    let builtPaths: [String: Set<String>]
    let counts: [String: Int]
    let paths: [String: [String]]
    let epochs: [String: Int]
    let scrollSeen: (tick: Int, frames: Int)
}

extension Runtime {
    var listWindowState: _ListWindowState {
        get {
            _ListWindowState(visible: listVisibleRows, anchors: listVisibleAnchor, built: listBuiltRows,
                             builtPaths: listBuiltPaths, counts: listRowCounts, paths: listRowPaths,
                             epochs: listEpochs, scrollSeen: scrollRequestSeen)
        }
        set {
            listVisibleRows = newValue.visible
            listVisibleAnchor = newValue.anchors
            listBuiltRows = newValue.built
            listBuiltPaths = newValue.builtPaths
            listRowCounts = newValue.counts
            listRowPaths = newValue.paths
            listEpochs = newValue.epochs
            scrollRequestSeen = newValue.scrollSeen
        }
    }

    /// A partial frame's tree was not the whole build's: logged with where.
    func notePartialMismatch(whole: String, partial: String, sites: [_RebuildSite]) {
        partialMismatches &+= 1
        let a = whole.split(separator: "\n", omittingEmptySubsequences: false)
        let b = partial.split(separator: "\n", omittingEmptySubsequences: false)
        var at = 0
        while at < min(a.count, b.count), a[at] == b[at] { at += 1 }
        let names = sites.map { typeName($0.view) }.joined(separator: ", ")
        let line = { (lines: [Substring]) in at < lines.count ? String(lines[at].prefix(600)) : "(end)" }
        host?.log("[partial] differs (in place: \(names)) at node \(at):\n  whole:   \(line(a))\n  partial: \(line(b))")
    }
}
