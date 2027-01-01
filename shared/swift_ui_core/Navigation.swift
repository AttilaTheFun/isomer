// Navigation: a simplified NavigationStack with push/pop, a drawn navigation
// bar, and `.navigationTitle`. The pushed-destination stack persists in
// state storage keyed by the stack's structural identity.

// One scrolling title per visible stack. The scroll owns the wrapper.
// A reused search field forwards edits to the current binding.
private final class ScrollingHeader {
    struct Inputs: Equatable {
        let title: String
        let opacity: Double
        let detail, reservesRow: Bool
        let prompt, query: String?
    }

    let inputs: Inputs
    weak var owner: RenderNode?
    weak var wrapper: RenderNode?
    var setSearch: ((String) -> Void)?

    init(_ inputs: Inputs) { self.inputs = inputs }

    var inlineAlpha = 0.0

    func wrap(_ children: [RenderNode], marker: String, on scroll: RenderNode) -> RenderNode {
        let node = RenderNode(kind: .stack(.vertical))
        node.identityPath = marker
        node.stackSpacing = 0
        node.expandsWidth = true
        node.stackAlignment = Alignment(horizontal: .leading, vertical: .center)
        node.children = children
        owner = scroll
        wrapper = node
        return node
    }
}

final class NavigationState {
    fileprivate var scrollingHeader: ScrollingHeader?

    // Keep the box around the content, which can itself be replaced in place.
    fileprivate weak var titleContent: RenderNode?

    func changesTitleScroll(replacing old: RenderNode, with new: RenderNode) -> Bool {
        // A new scroll at the same path still needs the stack to inject its header.
        guard let titleContent, firstVerticalScroll(old) !== firstVerticalScroll(new) else { return false }
        // A scroll before this site already owns the title. Leave later sites independent.
        return firstVerticalScroll(titleContent, stoppingAt: old) === old
    }

    // A view returning the same scroll directly can keep its title when
    // only its content changes. The old wrapper belongs to the old tree.
    // Share just the static title box, never a search field or its binding.
    func reattachTitle(from old: RenderNode, to new: RenderNode, bodyPath: String) -> Bool {
        guard let header = scrollingHeader, header.owner === old,
              case .scroll(.vertical) = old.kind, case .scroll(.vertical) = new.kind, !new.isList,
              old.identityPath == bodyPath, new.identityPath == bodyPath,
              old.buildPath == bodyPath, new.buildPath == bodyPath, new.contentEpoch == 0,
              header.inputs.title == currentTitle, header.inputs.opacity == 1,
              header.inputs.prompt == nil, header.inputs.query == nil, header.setSearch == nil,
              header.inlineAlpha == DrawnNavBar.titleAlpha(offset: Runtime.shared.scrollOffsets[bodyPath] ?? 0),
              let wrapper = header.wrapper, old.children.count == 1, old.children.first === wrapper,
              let marker = wrapper.identityPath, wrapper.children.count == 2,
              let title = wrapper.children.first, title.identityPath == marker + "/title",
              new.children.count == 1, new.children.first?.identityPath != marker else { return false }

        new.children = [header.wrap([title] + new.children, marker: marker, on: new)]
        new.contentEpoch &+= 1
        return true
    }

    typealias Destinations = [ObjectIdentifier: (AnyHashable) -> any View]

    struct Entry {
        let makeView: () -> any View
        var destinations: Destinations = [:]
        var title: String?
        var subtitle: String?
        /// The value this screen shows (value-based navigation:
        /// `NavigationLink(value:)`, a bound path), nil for a destination's.
        var value: AnyHashable? = nil
        /// A link above the value path supplied this screen. A new path
        /// binding cannot inherit a builder belonging to the old link.
        var insertedBelowLink = false
        /// `navigationDestination(isPresented:)` / `(item:)`: the modifier
        /// that pushed this screen (its tree path), the item it shows, and
        /// what Back does to its binding (sets it false, or nil).
        var presenter: String? = nil
        var presentedItem: AnyHashable? = nil
        var onPop: (() -> Void)? = nil
        /// A number of its own, for a screen pushed with neither a value nor
        /// a presenter (a destination link): what identifies it while it
        /// stays on the stack.
        var serial: Int = Entry.nextSerial()

        nonisolated(unsafe) private static var serials = 0
        private static func nextSerial() -> Int {
            serials &+= 1
            return serials
        }

        /// A direct link stays on top when a value is inserted under it.
        var isInlineLink: Bool { value == nil && presenter == nil }

        /// What identifies this screen at its place in the path: its value,
        /// the modifier that presented it and its item, or its own number.
        var levelKey: String {
            if let value {
                var hasher = Hasher()
                hasher.combine(ObjectIdentifier(type(of: value.base)))
                hasher.combine(value)
                return "v\(hasher.finalize())"
            }
            if let presenter { return "p\(presenter)|\(presentedItem.map { "\($0.hashValue)" } ?? "")" }
            return "e\(serial)"
        }
    }

    /// Each level's key, the root's first: the path to it, so a screen
    /// replaced at the same depth (a path set anew) has a key of its own,
    /// and its saved state (a host's scroll positions, fields) isn't the
    /// last one's.
    var levelKeys: [String] {
        var keys = ["root"]
        for entry in stack {
            keys.append(keys[keys.count - 1] + "/" + entry.levelKey)
        }
        return keys
    }

    /// An inline screen can move up a level when a value goes under it.
    /// Like the system stack it starts fresh at its new depth. The link
    /// number also keeps its old slot distinct from the inserted value.
    func levelPlace(_ index: Int) -> String {
        if index > 0, stack[index - 1].isInlineLink {
            return "level\(index)Link\(stack[index - 1].serial)"
        }
        return "level\(index)"
    }

    var stack: [Entry] = []
    /// `NavigationStack(path:)`: the bound path, read and written as values.
    /// Set by the stack each build (nil without one). Only a push or a pop
    /// writes it, and its `set` skips a write that would leave it as it is
    /// (an app's setter sees only real changes); a build, a resize or a
    /// focus change never writes it.
    typealias BoundPath = (source: AnyHashable?, get: () -> [AnyHashable], set: ([AnyHashable]) -> Void)
    var path: BoundPath?
    private enum PathSource {
        case projected(AnyHashable)
        case custom(Set<String>)

        func continues(_ previous: PathSource?) -> Bool {
            switch (previous, self) {
            case let (.projected(old), .projected(new)):
                return old == new
            case let (.custom(old), .custom(new)):
                // A condition can add or remove reads (path vs path + suffix).
                // A swap replaces a key, even if the flag itself is common.
                if old.isEmpty || new.isEmpty { return old == new }
                return old.isSubset(of: new) || new.isSubset(of: old)
            default:
                return false
            }
        }
    }
    private var pathSource: PathSource?
    private var pendingLink: (serial: Int, values: [AnyHashable])?
    /// Each screen owns its destination builders. Popping a screen removes
    /// them with it, even if the next route ends in the same value.
    var rootDestinations: Destinations = [:]
    /// `navigationDestination(isPresented:)` / `(item:)`, by the modifier's
    /// tree path: what the screen it pushed shows (the latest build's
    /// closure), and whether its binding still asks for the screen, read as
    /// the stack builds (the screen that declared it isn't built while the
    /// pushed one shows).
    var presentedDestinations: [String: () -> any View] = [:]
    var presenterActive: [String: () -> AnyHashable?] = [:]
    var rootTitle: String?
    var rootSubtitle: String?
    /// `ToolbarItem(placement: .bottomBar)` contents declared by the visible
    /// screen; rendered as a bar under the content. Reset every build.
    var bottomBarItems: [any View] = []
    /// A trailing navigation-bar button declared by the visible screen's
    /// `.toolbar { … }`. Recomputed every build (reset before the content runs).
    var trailingTitle: String?
    var trailingAction: (() -> Void)?
    /// Multi-item toolbar (`ToolbarItem(placement:)`): leading (.navigation /
    /// .topBarLeading) and trailing (.primaryAction / .topBarTrailing)
    /// bar buttons, in declaration order. Recomputed every build.
    var leadingItems: [_BarItem] = []
    var trailingItems: [_BarItem] = []
    /// Index into `trailingItems` of the `.principal` item, if any.
    var principalIndex: Int?
    /// A `.principal` item whose label is a view of its own (an avatar, a
    /// pill): hosts draw it in the centre slot instead of its words.
    var principalContent: RenderNode?
    /// `.toolbarTitleDisplayMode` of the visible screen (reset every build).
    var titleDisplayMode: ToolbarTitleDisplayMode = .automatic
    /// `.navigationBarBackButtonHidden` on the visible screen (reset every
    /// build): its bar has no Back (params "back" 0, "backHidden" 1).
    var backButtonHidden = false
    /// `.toolbarVisibility(_:for: .navigationBar)` (or `.toolbar(_:for:)`) on
    /// the visible screen (reset every build): `.hidden` takes the bar and
    /// its title away, `.visible` shows it where it would have none.
    var barVisibility: Visibility = .automatic
    /// `.toolbarVisibility(_:for: .bottomBar)` on the visible screen (reset
    /// every build): `.hidden` leaves its `.bottomBar` items out.
    var bottomBarVisibility: Visibility = .automatic
    /// `.toolbarBackground(_:for: .navigationBar)` (or
    /// `.toolbarBackgroundVisibility`) on the visible screen (reset every
    /// build): `.hidden` draws the bar on nothing, so what is behind the stack
    /// shows through it (params "barBackground" "hidden").
    var barBackground: Visibility = .automatic
    /// Push/pop transition animation state.
    var lastDepth = 0
    var transitionStart: Double = -1
    var lastTransitionWasPush = true

    /// Its storage key ("<stack path>#navigation"): a push or a pop marks it
    /// changed, so the stack is built again (and reused otherwise).
    var key: String?
    /// In a drawn compact split's column, the way back to the column before
    /// it: its root's Back, the bar's and the system's (set each build).
    var splitBack: (() -> Void)?
    /// On a host that keeps navigation levels (NavigationLevels.swift): each
    /// level's last build, by its key (held by the runtime, which lets them
    /// go with the stack: what they registered holds this state); the keys
    /// of those hidden under the top in the last build, in depth order; and
    /// the places registered for them (`Runtime.navigationLevelRefs`).
    var keptLevels: [String: _KeptNavigationLevel] {
        get { Runtime.shared.keptNavigationLevelsByStack[levelsKey] ?? [:] }
        set { Runtime.shared.keptNavigationLevelsByStack[levelsKey] = newValue.isEmpty ? nil : newValue }
    }
    /// What its levels are kept under: this state's own (a stack made again
    /// at the same place keeps none of the last one's).
    let levelsKey = "stack\(NavigationState.nextInstance())"
    nonisolated(unsafe) private static var instances = 0
    private static func nextInstance() -> Int {
        instances &+= 1
        return instances
    }
    var hiddenLevelKeys: [String] = []
    var levelPaths: Set<String> = []
    /// The state its bound path read as it was followed this build: a push
    /// or a pop, which leave the levels under the top as they were.
    var pathKeys: Set<String> = []

    func push(_ makeView: @escaping () -> any View) {
        stack.append(Entry(makeView: makeView, title: nil))
        if let key { Runtime.shared.stateDidChange(key: key) }
        Runtime.shared.requestFrame()
    }

    /// `NavigationLink(value:)`: the value onto the bound path, or (no path)
    /// onto the stack's own. A value the bound path can't hold (another
    /// type than its elements') changes nothing: no write, no rebuild.
    func push(value: AnyHashable) {
        if let path {
            let before = path.get()
            let request = before + [value]
            let source = stack.last?.serial
            path.set(request)
            let result = path.get()
            if result.elementsEqual(before, by: sameRoute) { return }
            pendingLink = nil
            if let source, stack.last?.serial == source, stack.last?.value == nil,
               result.elementsEqual(request, by: sameRoute) {
                pendingLink = (source, request)
            }
        } else if !insertBelowLinks(value, at: stack.firstIndex { $0.value == nil } ?? stack.count) {
            stack.append(entry(for: value))
        }
        if let key { Runtime.shared.stateDidChange(key: key) }
        Runtime.shared.requestFrame()
    }

    /// Following a value link from an inline screen grows the value path
    /// underneath it. Back reveals the value. The link may itself declare
    /// the destination, which must still work after its screen goes away.
    private func insertBelowLinks(_ value: AnyHashable, at index: Int) -> Bool {
        guard index < stack.count, stack[index...].allSatisfy({ $0.isInlineLink }),
              let make = destination(for: value, below: stack.count) else { return false }
        let next = Entry(makeView: { make(value) }, title: nil, value: value, insertedBelowLink: true)
        stack.insert(next, at: index)
        return true
    }

    /// The screen for a value: what the destination for its type makes.
    func entry(for value: AnyHashable) -> Entry {
        let index = stack.count
        return Entry(makeView: { [weak self] in
            guard let make = self?.destination(for: value, below: index) else { return EmptyView() }
            return make(value)
        }, title: nil, value: value)
    }

    /// The declaration closest to the root wins. The screen itself and
    /// any deeper screens cannot declare how to reach it.
    func destination(for value: AnyHashable, below index: Int) -> ((AnyHashable) -> any View)? {
        let type = ObjectIdentifier(type(of: value.base))
        if let make = rootDestinations[type] { return make }
        for entry in stack.prefix(index) {
            if let make = entry.destinations[type] { return make }
        }
        return nil
    }

    /// The stack as the bound path says it: a screen per value, those still
    /// where they were kept (with their titles); a destination's screens
    /// above them stay while the path under them is the same.
    func followPath(_ next: BoundPath?) {
        path = next
        let pending = pendingLink
        pendingLink = nil
        guard let path else { pathSource = nil; return }
        // A custom binding has no projection identity. Use the state keys
        // read by its getter, without calling the getter a second time.
        // A closure has no comparable identity. The same or nested read
        // sets (or two opaque getters) cannot prove a change of source.
        // An unbound stack is separate from any custom binding.
        let runtime = Runtime.shared
        let start = runtime.stateReadStack.last?.count ?? 0
        let values = path.get()
        let source: PathSource
        if let identity = path.source {
            source = .projected(identity)
        } else {
            source = .custom(runtime.stateReadStack.last.map { Set($0.dropFirst(start)) } ?? [])
        }
        let sameSource = source.continues(pathSource)
        pathSource = source
        var common = 0
        while common < values.count, common < stack.count, let old = stack[common].value, sameRoute(old, values[common]) {
            if stack[common].insertedBelowLink && !sameSource { break }
            common += 1
        }
        if common == values.count, stack.dropFirst(common).allSatisfy({ $0.value == nil }) { return }
        // A direct assignment, a replacement binding or a different source
        // screen must follow the path normally, dropping the inline views.
        if let pending, sameSource, stack.last?.serial == pending.serial, common + 1 == values.count,
           values.elementsEqual(pending.values, by: sameRoute),
           insertBelowLinks(values[common], at: common) { return }
        stack.removeSubrange(common...)
        for value in values.dropFirst(common) { stack.append(entry(for: value)) }
    }

    func pop() {
        if !stack.isEmpty {
            // A path's screen: the path loses its last value with it.
            if stack.last?.value != nil, let path {
                var values = path.get()
                if !values.isEmpty {
                    values.removeLast()
                    path.set(values)
                }
            }
            let popped = stack.removeLast()
            // A presented screen: its binding false (or nil) again.
            popped.onPop?()
            if let key { Runtime.shared.stateDidChange(key: key) }
            Runtime.shared.requestFrame()
        }
    }

    /// `navigationDestination(isPresented:)` / `(item:)` at `presenter`:
    /// its screen pushed when `item` is non-nil (another item replaces it),
    /// taken off (with the screens above it) when nil. Run after the build
    /// (a frame effect), from the modifier as it builds.
    func present(_ presenter: String, item: AnyHashable?, onPop: @escaping () -> Void) {
        let index = stack.firstIndex { $0.presenter == presenter }
        if let item {
            if let index, stack[index].presentedItem == item { return }
            if let index { stack.removeSubrange(index...) }
            var entry = Entry(makeView: { [weak self] in self?.presentedDestinations[presenter]?() ?? EmptyView() }, title: nil)
            entry.presenter = presenter
            entry.presentedItem = item
            entry.onPop = onPop
            stack.append(entry)
        } else {
            guard let index else { return }
            stack.removeSubrange(index...)
        }
        if let key { Runtime.shared.stateDidChange(key: key) }
        Runtime.shared.requestFrame()
    }

    /// Presented screens whose binding no longer asks for them (set false
    /// or nil while they showed, their declaring screen unbuilt) taken off,
    /// with the screens above them: as the stack builds.
    func followPresenters() {
        guard let index = stack.firstIndex(where: { entry in
            guard let presenter = entry.presenter, let active = presenterActive[presenter] else { return false }
            return active() != entry.presentedItem
        }) else { return }
        stack.removeSubrange(index...)
    }

    /// The root's title (and subtitle) start afresh with each build of the
    /// shown root, as its toolbar does: a title is what the shown content
    /// says, so a root whose content no longer names one (a split view's
    /// detail back at its placeholder once its selection is cleared) has
    /// none, as in SwiftUI, rather than the last one's. A pushed screen's
    /// title stays: its link may have given it one its content never sets.
    func resetRootTitle() {
        guard stack.isEmpty else { return }
        rootTitle = nil
        rootSubtitle = nil
    }

    func setTitle(_ title: String, level: Int) {
        if level == 0 {
            rootTitle = title
        } else if level - 1 < stack.count {
            stack[level - 1].title = title
        }
    }

    var currentTitle: String {
        (stack.last?.title ?? (stack.isEmpty ? rootTitle : nil)) ?? ""
    }

    /// The title of the page under the shown one (the root's while one page
    /// is pushed), "" at the root: what a Back reads as.
    var backTitle: String {
        guard !stack.isEmpty else { return "" }
        return (stack.count >= 2 ? stack[stack.count - 2].title : rootTitle) ?? ""
    }

    func setSubtitle(_ subtitle: String, level: Int) {
        if level == 0 {
            rootSubtitle = subtitle
        } else if level - 1 < stack.count {
            stack[level - 1].subtitle = subtitle
        }
    }

    var currentSubtitle: String {
        (stack.last?.subtitle ?? (stack.isEmpty ? rootSubtitle : nil)) ?? ""
    }
}

/// Whether a column's built content leads to navigation of its own — a
/// NavigationStack's or a TabView's node — through what only wraps it (the
/// boxes modifiers make); the app's own views, conditionals and groups
/// leave no node of their own. Seen in what was built, so a stack in an
/// app's view's body counts as one written in the column.
func _leadsToOwnNavigation(_ node: RenderNode) -> Bool {
    var current = node
    while true {
        if current.ownsNavigation { return true }
        guard case .box = current.kind, current.children.count == 1 else { return false }
        current = current.children[0]
    }
}

public struct NavigationStack<Content: View> {
    let content: Content
    /// Set for the NavigationSplitView-owned sidebar/content columns: a
    /// scroll-less column still leads with its `.navigationTitle` as a fixed
    /// header (app-owned stacks keep full-bleed roots, e.g. a map detail).
    var staticTitleFallback = false
    private var splitWrapper = false
    /// `init(path:)`: the bound path, as values, read and written.
    var path: NavigationState.BoundPath?

    public init(@ViewBuilder root: () -> Content) {
        content = root()
    }

    /// A stack whose screens above the root are a path of values, each shown
    /// by the `navigationDestination(for:)` for its type: a link with a
    /// value adds it, Back takes the last away, and the app can set it.
    public init<Data>(path: Binding<Data>, @ViewBuilder root: () -> Content)
    where Data: MutableCollection, Data: RandomAccessCollection, Data: RangeReplaceableCollection, Data.Element: Hashable {
        content = root()
        self.path = (source: path._identity, get: { path.wrappedValue.map { AnyHashable($0) } },
                     set: { values in
                         // A value of another type than the path's has
                         // nowhere to go. The binding is written only when
                         // the path changes: an app's setter (a model's
                         // `didSet`, a write that marks the model changed)
                         // must not see a stack that stayed as it was.
                         let elements = values.compactMap { $0.base as? Data.Element }
                         guard !elements.elementsEqual(path.wrappedValue) else { return }
                         path.wrappedValue = Data(elements)
                     })
    }

    public init(path: Binding<NavigationPath>, @ViewBuilder root: () -> Content) {
        content = root()
        self.path = (source: path._identity, get: { path.wrappedValue.elements }, set: { values in
            // Written only when the path changes (as above).
            let next = NavigationPath(elements: values)
            guard next != path.wrappedValue else { return }
            path.wrappedValue = next
        })
    }

    init(staticTitleFallback: Bool, @ViewBuilder root: () -> Content) {
        content = root()
        self.staticTitleFallback = staticTitleFallback
        splitWrapper = true
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

// A path dispatches on the concrete type. AnyHashable alone considers
// Int(1) and Double(1) equal even when they select different screens.
private func sameRoute(_ lhs: AnyHashable, _ rhs: AnyHashable) -> Bool {
    type(of: lhs.base) == type(of: rhs.base) && lhs == rhs
}

/// A path of values of any types, for `NavigationStack(path:)`: each shown
/// by the `navigationDestination(for:)` for its type.
public struct NavigationPath: Equatable {
    var elements: [AnyHashable]

    public init() { elements = [] }

    public init<S: Sequence>(_ elements: S) where S.Element: Hashable {
        self.elements = elements.map { AnyHashable($0) }
    }

    init(elements: [AnyHashable]) { self.elements = elements }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.elements.elementsEqual(rhs.elements, by: sameRoute)
    }

    public var count: Int { elements.count }
    public var isEmpty: Bool { elements.isEmpty }

    public mutating func append<V: Hashable>(_ value: V) { elements.append(AnyHashable(value)) }

    public mutating func removeLast(_ k: Int = 1) { elements.removeLast(k) }
}

extension NavigationStack {
    /// A screen of the path whose destination is not registered yet (the app
    /// started on a path, or the path was set before its screens were seen):
    /// the screen under it, which declares it, is built once to register it.
    @MainActor
    func _registerDestinations(nav: NavigationState, ctx: inout BuildContext) {
        for index in nav.stack.indices {
            guard let value = nav.stack[index].value, !nav.stack[index].insertedBelowLink,
                  nav.destination(for: value, below: index) == nil else { continue }
            var under = ctx.descend(nav.levelPlace(index))
            under.navigation = nav
            under.navigationLevel = index
            let screen: any View = index == 0 ? content : nav.stack[index - 1].makeView()
            _ = buildNode(view: screen, ctx: &under)
        }
    }
}

extension NavigationStack: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // The path is state the stack keeps at its place, which goes with
        // the stack (State.swift).
        Runtime.shared.noteStateOwner(ctx.path, type: ObjectIdentifier(NavigationState.self), storage: ctx.storage)
        let key = ctx.path + "#navigation"
        let nav: NavigationState
        if let existing = ctx.storage.locations[key] as? NavigationState {
            nav = existing
        } else {
            nav = NavigationState()
            ctx.storage.locations[key] = nav
        }
        nav.key = key
        nav.splitBack = Runtime.shared.compactSplitBack
        // Value-based navigation: the screens the path says, each built by
        // the destination for its value's type.
        let pathReads = _bindingReadKeys.count
        nav.followPath(path)
        if Renderer.hostKeepsNavigationLevels {
            nav.pathKeys = Set(_bindingReadKeys[min(pathReads, _bindingReadKeys.count)...])
        }
        nav.followPresenters()
        // The levels below the top keep their state while a level above
        // them shows, as SwiftUI's do; a level popped is no longer kept, and
        // pushed again starts afresh.
        if !nav.stack.isEmpty {
            let stackPath = ctx.path
            Runtime.shared.keepState(under: nav.stack.indices.map { stackPath + "/" + nav.levelPlace($0) })
        }
        _registerDestinations(nav: nav, ctx: &ctx)
        // A level may have removed a declaration while keeping the same
        // place in the stack. It and any reused children register afresh.
        // The screens below it retain their own registrations.
        if nav.stack.isEmpty {
            nav.rootDestinations.removeAll(keepingCapacity: true)
        } else {
            nav.stack[nav.stack.count - 1].destinations.removeAll(keepingCapacity: true)
        }
        // Track for the system back button (innermost visible stack pops first).
        Runtime.shared.registerFrameEffect(chrome: true, container: true) { Runtime.shared.navigationStates.append(nav) }

        // A host with REAL navigation containers (Apple's tree renderer):
        // serialize a semantic `navstack` node — the host owns the bar, the
        // title, the push/pop animation, everything.
        if Renderer.hostRendersNavigation {
            nav.titleContent = nil
            nav.lastDepth = nav.stack.count
            return makeNativeNode(nav: nav, ctx: &ctx)
        }

        // Push/pop transition: the incoming content fades in and slides in
        // horizontally — from the right on a push, from the left on a pop — so
        // it reads like a native screen change. (The outgoing screen isn't
        // retained, so only the incoming content animates; the fade hides the
        // small uncovered strip.) Driven by the render loop.
        let depth = nav.stack.count
        if depth != nav.lastDepth {
            nav.transitionStart = Runtime.shared.animationTime
            nav.lastTransitionWasPush = depth > nav.lastDepth
            nav.lastDepth = depth
        }
        var transT = 1.0
        let transitionDuration = 0.32
        let elapsed = Runtime.shared.animationTime - nav.transitionStart
        if nav.transitionStart >= 0, elapsed < transitionDuration {
            let u = 1 - elapsed / transitionDuration
            transT = 1 - u * u * u // ease-out cubic
            Runtime.shared.navTransitionActive = true
        }

        // Content: top of the stack, or the root. Reset the toolbar items and
        // title mode first so they only stick if the visible screen declares
        // them.
        nav.trailingTitle = nil
        nav.trailingAction = nil
        nav.leadingItems = []
        nav.trailingItems = []
        nav.principalIndex = nil
        nav.principalContent = nil
        nav.bottomBarItems = []
        nav.titleDisplayMode = .automatic
        nav.backButtonHidden = false
        nav.barVisibility = .automatic
        nav.bottomBarVisibility = .automatic
        nav.barBackground = .automatic
        nav.resetRootTitle()
        var sub = ctx.descend(nav.levelPlace(nav.stack.count))
        sub.navigation = nav
        sub.navigationLevel = nav.stack.count
        // A column may supply its own stack, replacing the split wrapper.
        // Let that stack inherit the button, but stop at its children.
        if !splitWrapper {
            sub.sidebarToggle = nil
            sub.regularSplitDetail = false
        }
        sub.env.opacity *= transT
        var contentNode: RenderNode
        if let top = nav.stack.last {
            contentNode = buildNode(view: top.makeView(), ctx: &sub)
        } else {
            contentNode = buildNode(view: content, ctx: &sub)
        }
        contentNode = _withBottomBar(contentNode, nav: nav, ctx: &sub)

        // Collapsing large title: inject the title as a big
        // header at the top of the content's scroll, so it scrolls away
        // naturally; the bar shows a compact inline title only once the large
        // one collapses (crossfading by the scroll offset).
        var inlineAlpha = 1.0
        var hasLargeTitle = false
        let inlineTitle = nav.titleDisplayMode.kind == .inline
            || (nav.titleDisplayMode.kind == .automatic && Runtime.shared.splitColumnBuilding == "sidebar"
                && !Runtime.shared.compactWidth && nav.stack.isEmpty)
        // `.toolbarVisibility(.hidden, for: .navigationBar)`: no bar, and no
        // title in it or above the content.
        let barHidden = nav.barVisibility == .hidden
        // A retained scroll can still hold a title or search field from
        // the previous frame, even when the new bar is inline or hidden.
        let scroll = firstVerticalScroll(contentNode)
        let marker = ctx.path + "#largetitle"
        let oldHeader = scroll?.children.first.flatMap {
            $0.identityPath == marker && scroll?.children.count == 1 ? $0 : nil
        }
        func unwrapped(_ header: RenderNode) -> [RenderNode] {
            header.children.filter { !($0.identityPath?.hasPrefix(marker + "/") ?? false) }
        }
        // A cached view around the scroll can replay its old encoding.
        // Only a header edit needs to invalidate the path to the scroll.
        func setScrollContent(_ children: [RenderNode], on target: RenderNode) {
            if target !== contentNode {
                guard let trail = _trail(to: target, in: contentNode) else { return }
                for ancestor in trail { ancestor.contentEpoch &+= 1 }
            }
            target.children = children
            target.contentEpoch &+= 1
        }
        // An earlier scroll can appear while the previous owner is reused.
        // Remove only this stack's wrapper, leaving its page in place.
        if let previous = nav.scrollingHeader, let owner = previous.owner, owner !== scroll,
           let wrapper = previous.wrapper, wrapper.identityPath == marker,
           owner.children.count == 1, owner.children.first === wrapper {
            setScrollContent(unwrapped(wrapper), on: owner)
        }
        let usesTitleScroll = !barHidden && !inlineTitle && !nav.currentTitle.isEmpty
        let largeScroll = usesTitleScroll ? scroll : nil
        // Ordinary leading and trailing items share the app bar. Compose
        // puts the fixed headline below it. A principal item or a search
        // field has its own layout and retains the scrolling header.
        let materialHeader = Renderer.current.componentStyle == .jetpackCompose
            && largeScroll != nil && Runtime.shared.pendingSearch == nil
            && !ctx.regularSplitDetail && Runtime.shared.splitColumnBuilding == nil
            && ctx.sidebarToggle == nil && nav.principalContent == nil
            && nav.currentSubtitle.isEmpty && nav.barBackground == .automatic
            && nav.principalIndex == nil
        if materialHeader || largeScroll == nil {
            nav.scrollingHeader = nil
            if let scroll, let oldHeader {
                setScrollContent(unwrapped(oldHeader), on: scroll)
            }
        }
        if materialHeader {
            hasLargeTitle = true
            inlineAlpha = 0
        } else if let scroll = largeScroll {
            hasLargeTitle = true
            var reservesTitleRow = ctx.regularSplitDetail
            #if os(iOS)
            if #available(iOS 26, *), Runtime.shared.compactWidth, Renderer.current.componentStyle == .swiftUI {
                reservesTitleRow = true
            }
            #endif
            let search = Runtime.shared.pendingSearch
            Runtime.shared.pendingSearch = nil
            let inputs = ScrollingHeader.Inputs(
                title: nav.currentTitle, opacity: transT, detail: ctx.regularSplitDetail,
                reservesRow: reservesTitleRow, prompt: search?.prompt, query: search?.get())
            if let oldHeader, let current = nav.scrollingHeader,
               current.wrapper === oldHeader, current.inputs == inputs {
                current.setSearch = search?.set
            } else {
                let header = ScrollingHeader(inputs)
                header.setSearch = search?.set
                let titleText = RenderNode(kind: .text(nav.currentTitle))
                titleText.font = Font.system(size: 34, weight: .bold)
                titleText.color = Color.primary.opacity(transT)
                let titleBox = RenderNode.box(child: titleText)
                let margin: CGFloat = ctx.regularSplitDetail ? 20 : 16
                titleBox.padding = EdgeInsets(top: 6, leading: margin, bottom: 8, trailing: margin)
                if reservesTitleRow && !ctx.regularSplitDetail {
                    // The feature may not know the drawing screen's scale.
                    titleBox.hostHints.append(("compactLargeTitle", "1"))
                }
                titleBox.expandsWidth = true
                if reservesTitleRow { titleBox.minHeight = 62 }
                titleBox.alignment = reservesTitleRow ? .bottomLeading : .leading
                var headerChildren: [RenderNode] = [titleBox]
                // Inject the `.searchable` field as a scrolling header directly
                // below the large title (like iOS): the canonical `search`
                // host-view node — a native field (DOM <input>, Compose
                // TextField) under component systems, the drawn field via chrome
                // expansion on the self-drawing path.
                if let search, let query = inputs.query {
                    let searchID = ctx.path + "#searchfield"
                    let searchSpec = HostViewSpec(
                        id: searchID,
                        kind: "search",
                        params: ["prompt": search.prompt],
                        value: query,
                        options: [],
                        onChange: { header.setSearch?($0) }
                    )
                    let searchNode = RenderNode(kind: .hostView(searchSpec))
                    searchNode.identityPath = searchID
                    searchNode.fixedHeight = 36
                    searchNode.expandsWidth = true
                    // Inset the field from the column edges via layout (not CSS), so
                    // the host-view frame the field is positioned at is exactly the
                    // visible field rect.
                    let searchBox = RenderNode.box(child: searchNode)
                    searchBox.padding = EdgeInsets(top: 0, leading: margin, bottom: 8, trailing: margin)
                    searchBox.expandsWidth = true
                    headerChildren.append(searchBox)
                }
                titleBox.identityPath = marker + "/title"
                headerChildren.last?.identityPath = headerChildren.count > 1 ? marker + "/search" : marker + "/title"
                let children = headerChildren + (oldHeader.map(unwrapped) ?? scroll.children)
                let wrapper = header.wrap(children, marker: marker, on: scroll)
                nav.scrollingHeader = header
                setScrollContent([wrapper], on: scroll)
            }
            let offset = Runtime.shared.scrollOffsets[scroll.identityPath ?? ""] ?? 0
            inlineAlpha = DrawnNavBar.titleAlpha(offset: offset)
            nav.scrollingHeader?.inlineAlpha = inlineAlpha
        } else if !barHidden, staticTitleFallback, !inlineTitle, !nav.currentTitle.isEmpty, nav.stack.isEmpty {
            // A framework-owned split column with no scroll to inject into
            // (an informational pane): the large title still leads the
            // content, as a fixed header — matching the scroll-injected
            // header of its sibling columns. App-owned stacks are left
            // untouched so full-bleed roots (a map detail) keep the whole
            // pane.
            hasLargeTitle = true
            inlineAlpha = 0
            let titleText = RenderNode(kind: .text(nav.currentTitle))
            titleText.font = Font.system(size: 34, weight: .bold)
            titleText.color = Color.primary.opacity(transT)
            let titleBox = RenderNode.box(child: titleText)
            titleBox.padding = EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16)
            titleBox.expandsWidth = true
            titleBox.alignment = .leading
            let contentBox = RenderNode.box(child: contentNode)
            contentBox.expandsWidth = true
            contentBox.expandsHeight = true
            let wrapper = RenderNode(kind: .stack(.vertical))
            wrapper.stackSpacing = 0
            wrapper.expandsWidth = true
            wrapper.expandsHeight = true
            wrapper.stackAlignment = Alignment(horizontal: .leading, vertical: .center)
            wrapper.children = [titleBox, contentBox]
            contentNode = wrapper
        }

        // Navigation bar: a native host component (HTML bar on web, a Toolbar
        // on Android) positioned at the top of this stack's frame, so it works
        // per-column inside a NavigationSplitView. The back button reports
        // through the host-view event channel.
        // Fold the legacy single-trailing `.toolbar { Button }` form into the
        // item lists so every consumer sees ONE model.
        if let title = nav.trailingTitle, let action = nav.trailingAction {
            nav.trailingItems.append(_BarItem(title: title, action: action))
        }
        if let toggle = ctx.sidebarToggle, !Runtime.shared.sidebarToggleRemoved {
            let label = toggle.show ? "Show Sidebar" : "Hide Sidebar"
            let button = _BarItem(title: label, action: toggle.action,
                                  accessibilityLabel: label, symbolName: "sidebar.left")
            if toggle.show {
                nav.leadingItems.insert(button, at: 0)
            } else {
                nav.trailingItems.append(button)
            }
        }
        let leadingItems = nav.leadingItems
        let trailingItems = nav.trailingItems

        let barID = ctx.path + "#navbar"
        // A compact split view's column root goes back to the previous column.
        let splitBack = nav.stack.isEmpty ? Runtime.shared.compactSplitBack : nil
        var barSpec = HostViewSpec(
            id: barID,
            kind: "navbar",
            params: [
                "title": nav.currentTitle,
                "subtitle": nav.currentSubtitle,
                "back": nav.backButtonHidden ? "0" : nav.stack.isEmpty ? (splitBack == nil ? "0" : "1") : "1",
                // The title of the page Back goes to (UIKit's back button's
                // label; empty: "Back"), for drivers reading the bar.
                "backTitle": nav.backTitle,
                "dark": Runtime.shared.colorScheme == .dark ? "1" : "0",
                "scheme": _schemeParam(),
                "large": hasLargeTitle ? "1" : "0",
                "inlineAlpha": "\(inlineAlpha)",
                // Legacy single-trailing param (older hosts render only this).
                "trailing": trailingItems.first?.title ?? "",
                // Multi-item toolbar (`ToolbarItem(placement:)`): titles in
                // declaration order, newline-joined; events come back as
                // "leading:<i>" / "trailingItem:<i>".
                "leading": leadingItems.map(\.title).joined(separator: "\n"),
                "trailingItems": trailingItems.map(\.title).joined(separator: "\n"),
                // Accessibility labels per item (empty when none), same order.
                "leadingLabels": leadingItems.map { $0.accessibilityLabel ?? "" }.joined(separator: "\n"),
                "trailingLabels": trailingItems.map { $0.accessibilityLabel ?? "" }.joined(separator: "\n"),
                "leadingIds": leadingItems.map { $0.accessibilityIdentifier ?? "" }.joined(separator: "\n"),
                "trailingIds": trailingItems.map { $0.accessibilityIdentifier ?? "" }.joined(separator: "\n"),
                "leadingSymbols": leadingItems.map { $0.symbolName ?? "" }.joined(separator: "\n"),
                "trailingSymbols": trailingItems.map { $0.symbolName ?? "" }.joined(separator: "\n"),
                // Segmented toolbar items (a `.segmented` Picker in a
                // ToolbarItem): per trailing item, its segment labels joined
                // by U+001F (empty for plain buttons) + the selected index;
                // hosts report "segment:<item>:<index>".
                "segments": _segmentsParam(trailingItems),
                // Menus in the bar, per item: their actions' titles (above).
                "leadingMenus": _menusParam(leadingItems),
                "trailingMenus": _menusParam(trailingItems),
                "leadingMenuItems": _menuItemsParam(leadingItems),
                "trailingMenuItems": _menuItemsParam(trailingItems),
                // Items' Font.custom typefaces, per item (above).
                "leadingFonts": _fontsParam(leadingItems),
                "trailingFonts": _fontsParam(trailingItems),
                "segmentSelected": trailingItems.map { String($0.selected) }.joined(separator: "\n"),
                "prominent": trailingItems.map { $0.prominent ? "1" : "0" }.joined(separator: "\n"),
                // Disabled items, per item ("1"/"0"); empty when none is.
                "leadingDisabled": _disabledParam(leadingItems),
                "trailingDisabled": _disabledParam(trailingItems),
                // `.principal`: which trailing item a host with a center slot
                // should promote there (others leave it trailing).
                "principal": nav.principalIndex.map(String.init) ?? "",
                "principalContent": nav.principalContent == nil ? "" : "1",
            ],
            value: nav.currentTitle,
            options: [],
            onChange: { [weak nav] value in
                guard let nav else { return }
                if value == "back" {
                    if nav.stack.isEmpty, let splitBack { splitBack() } else { nav.pop() }
                } else if value == "trailing" {
                    nav.trailingItems.first?.action()
                } else if value.hasPrefix("leading:"), let i = Int(value.dropFirst(8)),
                          nav.leadingItems.indices.contains(i) {
                    nav.leadingItems[i].action()
                } else if value.hasPrefix("trailingMenu:") || value.hasPrefix("leadingMenu:") {
                    // A menu's action chosen in the host's own menu.
                    let leading = value.hasPrefix("leadingMenu:")
                    let parts = value.dropFirst(leading ? 12 : 13).split(separator: ":")
                    let items = leading ? nav.leadingItems : nav.trailingItems
                    if parts.count == 2, let i = Int(parts[0]), let j = Int(parts[1]), items.indices.contains(i) {
                        items[i].onSelect(j)
                    }
                } else if value.hasPrefix("segment:") {
                    let parts = value.dropFirst(8).split(separator: ":")
                    if parts.count == 2, let i = Int(parts[0]), let j = Int(parts[1]),
                       nav.trailingItems.indices.contains(i) {
                        nav.trailingItems[i].onSelect(j)
                    }
                } else if value.hasPrefix("trailingItem:"), let i = Int(value.dropFirst(13)),
                          nav.trailingItems.indices.contains(i) {
                    nav.trailingItems[i].action()
                }
            }
        )
        if Runtime.shared.splitColumnBuilding == "sidebar" && !Runtime.shared.compactWidth {
            barSpec.params["sidebar"] = "1"
        }
        if ctx.regularSplitDetail { barSpec.params["splitDetail"] = "1" }
        if materialHeader { barSpec.params["fixedHeadline"] = "1" }
        // The items' places and colours (`.offset`, padding, `.foregroundStyle`).
        barSpec.params.merge(_barItemStyleParams(leading: leadingItems, trailing: trailingItems)) { $1 }
        // At a root view the large title leads the content, so a reserved bar
        // is just an empty strip; collapse it until something is pushed — or
        // until the screen puts something IN the bar (toolbar items, or an
        // `.inline` title), which shows it at the root too (SwiftUI shows
        // root toolbar items in the navigation bar). A compact split
        // column's root has its back to the previous column there, and a
        // title with no scroll to lead (so no large title) shows inline.
        // Otherwise the canonical `navbar` host-view node: a native bar under
        // component systems, DrawnNavBar via chrome expansion on the
        // self-drawing path — the same bar on every GPU backend.
        let barHasContent = !leadingItems.isEmpty || !trailingItems.isEmpty
            || (ctx.regularSplitDetail && hasLargeTitle)
            || nav.principalContent != nil
            || (inlineTitle && !nav.currentTitle.isEmpty)
            || (!hasLargeTitle && !nav.currentTitle.isEmpty)
            || splitBack != nil
        // Compose rounds each inset separately. LineHeightStyleSpan rounds
        // the line height up before splitting the extra space.
        let scale = Runtime.shared.displayScale
        func materialDimension(_ value: CGFloat, rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> CGFloat {
            guard scale.isFinite && scale > 0 else { return value }
            return (value * scale).rounded(rounding) / scale
        }
        let bar: RenderNode
        if barHidden || (nav.stack.isEmpty && !barHasContent && nav.barVisibility != .visible) {
            bar = RenderNode(kind: .box)
            bar.fixedHeight = 0
            _ = barSpec
        } else {
            bar = RenderNode(kind: .hostView(barSpec))
            bar.identityPath = barID
            bar.fixedHeight = materialHeader ? materialDimension(64) : 44
            if let content = nav.principalContent { bar.children = [content] }
        }
        bar.expandsWidth = true

        let contentBox = RenderNode.box(child: contentNode)
        contentBox.expandsWidth = true
        contentBox.expandsHeight = true
        nav.titleContent = usesTitleScroll ? contentBox : nil
        // Slide in from the leading edge for a push, trailing edge for a pop.
        contentBox.offsetX = (1 - transT) * (nav.lastTransitionWasPush ? 40 : -40)

        let column = RenderNode(kind: .stack(.vertical))
        column.stackSpacing = 0
        column.expandsWidth = true
        column.expandsHeight = true
        if materialHeader {
            let heading = RenderNode(kind: .text(nav.currentTitle))
            // The Android host reports the resolved sp size in layout units.
            // Include it in the font so both measurement and raster caches
            // distinguish different system font scales.
            let scaled = Runtime.shared.host?.hostValue("materialHeadlineSize").flatMap(Double.init)
            let size = scaled.flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil } ?? 28
            heading.font = Font(size: size, weight: .regular, textStyle: "materialHeadlineMedium")
            heading.color = MaterialPalette.onSurface.opacity(transT)
            let title = RenderNode.box(child: heading)
            title.identityPath = marker + "/title"
            title.offsetX = contentBox.offsetX
            let top = materialDimension(bar.fixedHeight == 0 ? 28 : 8)
            let bottom = materialDimension(12)
            let inset = materialDimension(16)
            title.padding = EdgeInsets(top: top, leading: inset, bottom: bottom, trailing: inset)
            // Keep the headlineMedium line-to-type ratio at every scale.
            // A taller font or wrapped text can exceed this minimum.
            title.minHeight = top + materialDimension(size * 36 / 28, rounding: .up) + bottom
            title.expandsWidth = true
            title.alignment = ctx.env.layoutDirection == .rightToLeft ? .trailing : .leading
            column.children = [bar, title, contentBox]
        } else {
            column.children = [bar, contentBox]
        }
        column.ownsNavigation = true
        column.navigationContent = contentNode
        return column
    }
}

extension NavigationStack {
    /// The native-navigation serialization: a `navstack` host-view node
    /// carrying the screen's chrome as params (title, depth, toolbar items,
    /// search, title display mode) with the CONTENT as its only child. The
    /// host mounts a real `NavigationStack` around it — its path length
    /// mirrors `depth`, native pops come back as "back" events, toolbar
    /// items as "leading:<i>"/"trailingItem:<i>", search edits as
    /// "search:<text>".
    @MainActor
    func makeNativeNode(nav: NavigationState, ctx: inout BuildContext) -> RenderNode {
        // What the content registers (its title, toolbar, search) starts
        // afresh, here and when a view around the stack is reused.
        Runtime.shared.registerFrameEffect {
            nav.trailingTitle = nil
            nav.trailingAction = nil
            nav.leadingItems = []
            nav.trailingItems = []
            nav.principalIndex = nil
            nav.principalContent = nil
            nav.bottomBarItems = []
            nav.titleDisplayMode = .automatic
            nav.backButtonHidden = false
            nav.barVisibility = .automatic
            nav.bottomBarVisibility = .automatic
            nav.barBackground = .automatic
            nav.resetRootTitle()
        }
        var sub = ctx.descend(nav.levelPlace(nav.stack.count))
        sub.navigation = nav
        sub.navigationLevel = nav.stack.count
        var contentNode: RenderNode
        // On a host that keeps the levels under the top (NavigationLevels.swift):
        // whether what they are made from may have changed around the stack.
        let keepsLevels = Renderer.hostKeepsNavigationLevels
        let aboveChanged = keepsLevels && nav.stateAroundChanged(
            stackPath: ctx.path, pathKeys: nav.pathKeys, wholeAsked: Runtime.shared.navigationLevelsWholeAsked)
        if keepsLevels {
            contentNode = _topNavigationLevel(nav: nav, sub: &sub, aboveChanged: aboveChanged)
        } else if let top = nav.stack.last {
            contentNode = buildNode(view: top.makeView(), ctx: &sub)
        } else {
            contentNode = buildNode(view: content, ctx: &sub)
        }
        contentNode = _withBottomBar(contentNode, nav: nav, ctx: &sub)

        if let title = nav.trailingTitle, let action = nav.trailingAction {
            nav.trailingItems.append(_BarItem(title: title, action: action))
        }
        var params: [String: String] = [
            "title": nav.currentTitle,
                "subtitle": nav.currentSubtitle,
            "depth": "\(nav.stack.count)",
            // Each level's key (the path to it), the root's first, separated
            // by U+001E: what a host keys each level's saved state by.
            "levelKeys": nav.levelKeys.joined(separator: "\u{1E}"),
            // `.navigationBarBackButtonHidden`: the host's bar shows no Back.
            "backHidden": nav.backButtonHidden ? "1" : "0",
            // `.toolbarVisibility(_:for: .navigationBar)`: "hidden" (no bar,
            // no title), "visible" (a bar even at a bare root), "" (the
            // host decides, as before).
            "barVisibility": nav.barVisibility == .hidden ? "hidden" : nav.barVisibility == .visible ? "visible" : "",
            // `.toolbarBackground(.hidden, for: .navigationBar)`: the bar
            // sits on no band of its own (the host's default otherwise).
            "barBackground": nav.barBackground == .hidden ? "hidden" : "",
            // The title of the page Back goes to (UIKit's back button's
            // label; empty: "Back"), for drivers reading the stack.
            "backTitle": nav.backTitle,
            // `.preferredColorScheme` ("light"/"dark", "" = system): hosts
            // apply it to the native chrome around this level.
            "scheme": _schemeParam(),
            "leading": nav.leadingItems.map(\.title).joined(separator: "\n"),
            "trailingItems": nav.trailingItems.map(\.title).joined(separator: "\n"),
            "leadingLabels": nav.leadingItems.map { $0.accessibilityLabel ?? "" }.joined(separator: "\n"),
            "trailingLabels": nav.trailingItems.map { $0.accessibilityLabel ?? "" }.joined(separator: "\n"),
            "leadingIds": nav.leadingItems.map { $0.accessibilityIdentifier ?? "" }.joined(separator: "\n"),
            "trailingIds": nav.trailingItems.map { $0.accessibilityIdentifier ?? "" }.joined(separator: "\n"),
            "leadingSymbols": nav.leadingItems.map { $0.symbolName ?? "" }.joined(separator: "\n"),
            "trailingSymbols": nav.trailingItems.map { $0.symbolName ?? "" }.joined(separator: "\n"),
            "segments": _segmentsParam(nav.trailingItems),
            "leadingMenus": _menusParam(nav.leadingItems),
            "trailingMenus": _menusParam(nav.trailingItems),
            "leadingMenuItems": _menuItemsParam(nav.leadingItems),
            "trailingMenuItems": _menuItemsParam(nav.trailingItems),
            "leadingFonts": _fontsParam(nav.leadingItems),
            "trailingFonts": _fontsParam(nav.trailingItems),
            "segmentSelected": nav.trailingItems.map { String($0.selected) }.joined(separator: "\n"),
            "prominent": nav.trailingItems.map { $0.prominent ? "1" : "0" }.joined(separator: "\n"),
            "leadingDisabled": _disabledParam(nav.leadingItems),
            "trailingDisabled": _disabledParam(nav.trailingItems),
            "leadingPlacements": nav.leadingItems.map(\.placement).joined(separator: "\n"),
            "trailingPlacements": nav.trailingItems.map(\.placement).joined(separator: "\n"),
            "principal": nav.principalIndex.map(String.init) ?? "",
            "principalContent": nav.principalContent == nil ? "" : "1",
            // For hosts that draw their own chrome around the columns (web,
            // Compose); the Apple tree renderer ignores it — real containers
            // follow the trait environment.
            "dark": Runtime.shared.colorScheme == .dark ? "1" : "0",
        ]
        // The items' places and colours (`.offset`, padding, `.foregroundStyle`).
        params.merge(_barItemStyleParams(leading: nav.leadingItems, trailing: nav.trailingItems)) { $1 }
        switch nav.titleDisplayMode.kind {
        case .inline: params["displayMode"] = "inline"
        case .large, .inlineLarge: params["displayMode"] = "large"
        case .automatic: break
        }
        // `.searchable`: the host renders its native search field.
        let search = Runtime.shared.pendingSearch
        if let search {
            params["searchPrompt"] = search.prompt
            params["searchValue"] = search.get()
        }
        // The search field is this stack's (taken again on reuse).
        Runtime.shared.registerFrameEffect(chrome: true) { Runtime.shared.pendingSearch = nil }
        // The levels kept under the top, hidden, after the top's content and
        // principal: their number and keys (in depth order) for the host.
        var hidden: [RenderNode] = []
        if keepsLevels {
            let levels = _hiddenNavigationLevels(nav: nav, ctx: ctx, aboveChanged: aboveChanged)
            hidden = levels.nodes
            if !hidden.isEmpty {
                params["hiddenLevels"] = "\(hidden.count)"
                params["hiddenKeys"] = levels.keys.joined(separator: "\u{1E}")
            }
        }

        let spec = HostViewSpec(
            id: ctx.path + "#navstack",
            kind: "navstack",
            params: params,
            value: nav.currentTitle,
            options: [],
            onChange: { [weak nav] value in
                guard let nav else { return }
                if value == "back" {
                    nav.pop()
                } else if value.hasPrefix("leading:"), let i = Int(value.dropFirst(8)),
                          nav.leadingItems.indices.contains(i) {
                    nav.leadingItems[i].action()
                } else if value.hasPrefix("trailingMenu:") || value.hasPrefix("leadingMenu:") {
                    // A menu's action chosen in the host's own menu.
                    let leading = value.hasPrefix("leadingMenu:")
                    let parts = value.dropFirst(leading ? 12 : 13).split(separator: ":")
                    let items = leading ? nav.leadingItems : nav.trailingItems
                    if parts.count == 2, let i = Int(parts[0]), let j = Int(parts[1]), items.indices.contains(i) {
                        items[i].onSelect(j)
                    }
                } else if value.hasPrefix("segment:") {
                    let parts = value.dropFirst(8).split(separator: ":")
                    if parts.count == 2, let i = Int(parts[0]), let j = Int(parts[1]),
                       nav.trailingItems.indices.contains(i) {
                        nav.trailingItems[i].onSelect(j)
                    }
                } else if value.hasPrefix("trailingItem:"), let i = Int(value.dropFirst(13)),
                          nav.trailingItems.indices.contains(i) {
                    nav.trailingItems[i].action()
                } else if value.hasPrefix("search:") {
                    search?.set(String(value.dropFirst(7)))
                }
            }
        )
        let node = RenderNode(kind: .hostView(spec))
        node.identityPath = spec.id
        // The content, then a `.principal` item's own view when it has one.
        node.children = [contentNode] + (nav.principalContent.map { [$0] } ?? []) + hidden
        node.expandsWidth = true
        node.expandsHeight = true
        node.ownsNavigation = true
        node.navigationContent = contentNode
        return node
    }
}

/// Compatibility container mirroring SwiftUI's deprecated `NavigationView`:
/// behaves as a `NavigationStack` (real SwiftUI still ships the type, so the
/// same shared source compiles everywhere).
public struct NavigationView<Content: View> {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public typealias Body = Never
}

extension NavigationView: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        NavigationStack(root: { content }).makeNode(&ctx)
    }
}

/// A three-column split layout (sidebar | content | detail). The sidebar and
/// content columns are given their own navigation-bar context so their
/// `.navigationTitle` renders; the detail column is used as provided (apps wrap
/// it in a `NavigationStack` to push, e.g. to a web view). Real SwiftUI is used
/// on Apple; this is the reimplementation for wasm/Android.
extension View {
    /// Apple's column-width hints. The fixed form and `ideal` set the column's
    /// width on hosts that size columns themselves (the drawn path, web,
    /// Android); `min`/`max` are accepted for source compatibility.
    nonisolated public func navigationSplitViewColumnWidth(_ width: CGFloat) -> some View {
        _ColumnWidthView(child: self, width: Double(width), min: nil, max: nil)
    }

    nonisolated public func navigationSplitViewColumnWidth(
        min: CGFloat? = nil, ideal: CGFloat, max: CGFloat? = nil
    ) -> some View {
        _ColumnWidthView(child: self, width: Double(ideal), min: min.map { Double($0) }, max: max.map { Double($0) })
    }
}

struct _ColumnWidthView<Child: View> {
    let child: Child
    let width: Double
    /// The bounds a resizable column keeps to (hosts with resizable
    /// columns: params `<column>WidthMin` / `<column>WidthMax`).
    let min: Double?
    let max: Double?
    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ColumnWidthView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let width = width, bounds = (min, max)
        Runtime.shared.registerFrameEffect(chrome: true) {
            Runtime.shared.columnWidthHint = width
            Runtime.shared.columnWidthBounds = bounds
        }
        var sub = ctx.descend("colwidth")
        // Also where the app put it (params colWidth, colWidthMin,
        // colWidthMax), for hosts whose split view reads it from there.
        let inner = buildNode(view: child, ctx: &sub)
        let box = RenderNode.box(child: inner)
        box.expandsWidth = inner.expandsWidth
        box.expandsHeight = inner.expandsHeight
        box.columnWidth = (width, min, max)
        return box
    }
}

/// Which column a collapsed (compact-width) split view shows — Apple's shape.
public struct NavigationSplitViewColumn: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case sidebar, content, detail }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    public static var sidebar: NavigationSplitViewColumn { NavigationSplitViewColumn(.sidebar) }
    public static var content: NavigationSplitViewColumn { NavigationSplitViewColumn(.content) }
    public static var detail: NavigationSplitViewColumn { NavigationSplitViewColumn(.detail) }

    var wireName: String {
        switch kind {
        case .sidebar: return "sidebar"
        case .content: return "content"
        case .detail: return "detail"
        }
    }

    /// The column a wire name names (the sidebar for any other).
    static func named(_ name: String) -> NavigationSplitViewColumn {
        name == "detail" ? .detail : name == "content" ? .content : .sidebar
    }
}

/// `columnVisibility` — Apple's shape. Regular width: `.all` shows every
/// column (and pins the sidebar open on hosts with a collapse control),
/// `.doubleColumn` hides the sidebar of a three-column split,
/// `.detailOnly` shows the detail alone; compact width still collapses.
public struct NavigationSplitViewVisibility: Equatable, Codable, Sendable {
    enum Kind: String, Hashable, Sendable { case automatic, all, doubleColumn, detailOnly }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    public static var automatic: NavigationSplitViewVisibility { NavigationSplitViewVisibility(.automatic) }
    public static var all: NavigationSplitViewVisibility { NavigationSplitViewVisibility(.all) }
    public static var doubleColumn: NavigationSplitViewVisibility { NavigationSplitViewVisibility(.doubleColumn) }
    public static var detailOnly: NavigationSplitViewVisibility { NavigationSplitViewVisibility(.detailOnly) }

    public init(from decoder: any Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        kind = Kind(rawValue: name) ?? .automatic
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(kind.rawValue)
    }

    var wireName: String {
        switch kind {
        case .automatic: return "automatic"
        case .all: return "all"
        case .doubleColumn: return "doubleColumn"
        case .detailOnly: return "detailOnly"
        }
    }
}

/// `.navigationSplitViewStyle`: rides the split to hosts with native split
/// views (param "style"); the others keep their column layout.
@MainActor @preconcurrency
public protocol NavigationSplitViewStyle {
    associatedtype Body: View
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    typealias Configuration = NavigationSplitViewStyleConfiguration
}

/// A split view, as a style sees it (the hosts lay its columns out).
public struct NavigationSplitViewStyleConfiguration {}

public struct AutomaticNavigationSplitViewStyle: NavigationSplitViewStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "automatic" }
    nonisolated public func makeBody(configuration: Configuration) -> some View { EmptyView() }
}

public struct BalancedNavigationSplitViewStyle: NavigationSplitViewStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "balanced" }
    nonisolated public func makeBody(configuration: Configuration) -> some View { EmptyView() }
}

public struct ProminentDetailNavigationSplitViewStyle: NavigationSplitViewStyle, NamedStyle {
    nonisolated public init() {}
    var styleName: String { "prominentDetail" }
    nonisolated public func makeBody(configuration: Configuration) -> some View { EmptyView() }
}

extension NavigationSplitViewStyle where Self == AutomaticNavigationSplitViewStyle {
    nonisolated public static var automatic: AutomaticNavigationSplitViewStyle { AutomaticNavigationSplitViewStyle() }
}

extension NavigationSplitViewStyle where Self == BalancedNavigationSplitViewStyle {
    nonisolated public static var balanced: BalancedNavigationSplitViewStyle { BalancedNavigationSplitViewStyle() }
}

extension NavigationSplitViewStyle where Self == ProminentDetailNavigationSplitViewStyle {
    nonisolated public static var prominentDetail: ProminentDetailNavigationSplitViewStyle { ProminentDetailNavigationSplitViewStyle() }
}

/// `.toolbar(removing:)`'s default items.
public struct ToolbarDefaultItemKind: Sendable {
    enum Kind: Hashable, Sendable { case sidebarToggle, title, search }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    public static let sidebarToggle = ToolbarDefaultItemKind(.sidebarToggle)
    public static let title = ToolbarDefaultItemKind(.title)
    public static let search = ToolbarDefaultItemKind(.search)
}

public struct NavigationSplitView<Sidebar: View, Content: View, Detail: View> {
    let sidebar: Sidebar
    let content: Content
    let detail: Detail
    /// Which column a compact presentation starts on (and, on hosts that
    /// report it, tracks). Regular-width rendering ignores it.
    let preferredCompactColumn: Binding<NavigationSplitViewColumn>?
    /// `columnVisibility`, when the app drives it.
    var columnVisibility: Binding<NavigationSplitViewVisibility>?
    /// 3 (sidebar/content/detail) or 2 (sidebar/detail — the Messages shape).
    let columnCount: Int

    public init(
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder content: () -> Content,
        @ViewBuilder detail: () -> Detail
    ) {
        self.sidebar = sidebar()
        self.content = content()
        self.detail = detail()
        self.preferredCompactColumn = nil
        self.columnCount = 3
    }

    // Apple shipped this in iOS 17 / macOS 14, so it is spelled that way
    // here too: on Apple the rules must be Apple's, whichever renderer is
    // drawing. The attribute names only Apple's platforms, so the `*` case
    // covers the ones we implement ourselves and it costs them nothing.
    #if !ISOMER_COMPILED_FEATURE
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    #endif
    public init(
        preferredCompactColumn: Binding<NavigationSplitViewColumn>,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder content: () -> Content,
        @ViewBuilder detail: () -> Detail
    ) {
        self.sidebar = sidebar()
        self.content = content()
        self.detail = detail()
        self.preferredCompactColumn = preferredCompactColumn
        self.columnCount = 3
    }

    public init(
        columnVisibility: Binding<NavigationSplitViewVisibility>,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder content: () -> Content,
        @ViewBuilder detail: () -> Detail
    ) {
        self.init(sidebar: sidebar, content: content, detail: detail)
        self.columnVisibility = columnVisibility
    }

    // Apple shipped this in iOS 17 / macOS 14, so it is spelled that way
    // here too: on Apple the rules must be Apple's, whichever renderer is
    // drawing. The attribute names only Apple's platforms, so the `*` case
    // covers the ones we implement ourselves and it costs them nothing.
    #if !ISOMER_COMPILED_FEATURE
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    #endif
    public init(
        columnVisibility: Binding<NavigationSplitViewVisibility>,
        preferredCompactColumn: Binding<NavigationSplitViewColumn>,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder content: () -> Content,
        @ViewBuilder detail: () -> Detail
    ) {
        self.init(preferredCompactColumn: preferredCompactColumn, sidebar: sidebar, content: content, detail: detail)
        self.columnVisibility = columnVisibility
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension NavigationSplitView where Content == EmptyView {
    public init(
        columnVisibility: Binding<NavigationSplitViewVisibility>,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder detail: () -> Detail
    ) {
        self.init(sidebar: sidebar, detail: detail)
        self.columnVisibility = columnVisibility
    }

    // Apple shipped this in iOS 17 / macOS 14, so it is spelled that way
    // here too: on Apple the rules must be Apple's, whichever renderer is
    // drawing. The attribute names only Apple's platforms, so the `*` case
    // covers the ones we implement ourselves and it costs them nothing.
    #if !ISOMER_COMPILED_FEATURE
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    #endif
    public init(
        columnVisibility: Binding<NavigationSplitViewVisibility>,
        preferredCompactColumn: Binding<NavigationSplitViewColumn>,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder detail: () -> Detail
    ) {
        self.init(preferredCompactColumn: preferredCompactColumn, sidebar: sidebar, detail: detail)
        self.columnVisibility = columnVisibility
    }

    /// The two-column form (sidebar + detail, no content column): regular
    /// width shows both, compact collapses to the sidebar with selection
    /// pushing the detail and back retreating.
    public init(
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder detail: () -> Detail
    ) {
        self.sidebar = sidebar()
        self.content = EmptyView()
        self.detail = detail()
        self.preferredCompactColumn = nil
        self.columnCount = 2
    }

    // Apple shipped this in iOS 17 / macOS 14, so it is spelled that way
    // here too: on Apple the rules must be Apple's, whichever renderer is
    // drawing. The attribute names only Apple's platforms, so the `*` case
    // covers the ones we implement ourselves and it costs them nothing.
    #if !ISOMER_COMPILED_FEATURE
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    #endif
    public init(
        preferredCompactColumn: Binding<NavigationSplitViewColumn>,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder detail: () -> Detail
    ) {
        self.sidebar = sidebar()
        self.content = EmptyView()
        self.detail = detail()
        self.preferredCompactColumn = preferredCompactColumn
        self.columnCount = 2
    }
}

/// Display-list navigation bar for the self-drawing renderers: back
/// affordance, inline title, and the screen's toolbar items — identical on
/// every GPU backend.
struct DrawnNavBar {
    static func titleAlpha(offset: CGFloat) -> Double {
        Double(max(0, min(1, offset / 48)))
    }

    let title: String
    let inlineAlpha: Double
    let scrollPath: String?
    let leadingSymbols: [String]
    let trailingSymbols: [String]
    var barBackground: Color = .barBackground
    var sidebar = false
    var splitDetail = false
    var showsBack: Bool = true
    var leading: [String] = []
    var trailing: [String] = []
    /// The items drawn disabled, by index.
    var leadingDisabled: Set<Int> = []
    var trailingDisabled: Set<Int> = []
    /// The items' places and colours (`_BarItemStyle`), by index.
    var leadingStyles: [_BarItemStyle] = []
    var trailingStyles: [_BarItemStyle] = []
    let onBack: () -> Void
    var onLeading: (Int) -> Void = { _ in }
    var onTrailing: (Int) -> Void = { _ in }

    /// A bar item: a tinted pill with a 44-point hit target, so glyph-only
    /// items (✎ ▶︎ ⚙︎) read as tappable and are easy to hit on a phone.
    /// A disabled item is greyed, its pill too, and takes no press. Its
    /// label's colour, padding and `.offset` (`style`) tint and move it.
    @MainActor
    @ViewBuilder private func itemLabel(_ label: String, symbol: String?) -> some View {
        if let symbol, DrawnSymbol(rawValue: symbol) != nil {
            Image(systemName: symbol)
        } else {
            Text(label)
        }
    }

    @MainActor
    private func item(_ label: String, symbol: String?, disabled: Bool, style: _BarItemStyle?, action: @escaping () -> Void) -> some View {
        let style = style ?? _BarItemStyle()
        let round = sidebar || (splitDetail && symbol == "sidebar.left")
        let color = style.color ?? (round ? .primary : .accentColor)
        let fill = sidebar ? Color.windowBackground.opacity(0.65) : color.opacity(round ? 0.05 : 0.14)
        return Button(action: action) {
            itemLabel(label, symbol: symbol)
                .font(Font.system(size: 17, weight: .medium))
                .foregroundColor(disabled ? Color.primary.opacity(0.3) : color)
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: round ? 44 : 36)
                .background(RoundedRectangle(cornerRadius: round ? 22 : 10)
                    .fill(disabled ? Color.primary.opacity(0.06) : fill))
        }
        .disabled(disabled)
        .padding(style.padding)
        .offset(x: style.offset.width, y: style.offset.height)
    }

    // Main-actor, as a view's body is: its buttons' actions are.
    @MainActor var body: some View {
        HStack(spacing: 6) {
            if showsBack {
                Button(action: onBack) {
                    Text("\u{2039}").font(Font.system(size: 30, weight: .regular))
                        .foregroundColor(.accentColor)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            ForEach(0 ..< leading.count, id: \.self) { i in
                item(leading[i], symbol: leadingSymbols.indices.contains(i) ? leadingSymbols[i] : nil,
                     disabled: leadingDisabled.contains(i), style: leadingStyles.indices.contains(i) ? leadingStyles[i] : nil) { onLeading(i) }
            }
            if (sidebar || splitDetail) && !showsBack && leading.count == trailing.count { Spacer() }
            _ModifiedView(child: Text(title).font(Font.system(size: 17, weight: .semibold)),
                          descend: "inlineTitle") { child, _ in
                let box = RenderNode.box(child: child)
                box.opacity = inlineAlpha
                box.inlineTitleScrollPath = scrollPath
                return box
            }
            Spacer()
            ForEach(0 ..< trailing.count, id: \.self) { i in
                item(trailing[i], symbol: trailingSymbols.indices.contains(i) ? trailingSymbols[i] : nil,
                     disabled: trailingDisabled.contains(i), style: trailingStyles.indices.contains(i) ? trailingStyles[i] : nil) { onTrailing(i) }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(sidebar ? Color.sidebarBackground : (splitDetail ? Color.windowBackground : barBackground))
    }
}

private extension Color {
    static let sidebarBackground = Color.dynamic(
        light: (0.90, 0.92, 0.94, 1), dark: (0.11, 0.12, 0.14, 1))
}

/// The `.searchable` field for the self-drawing renderers, drawn into the
/// display list and injected directly below the large title so it scrolls
/// with the content (iOS-style). Bound to the query from `.searchable`.
struct DrawnSearchField {
    let spec: SearchSpec
    var body: some View {
        HStack(spacing: 6) {
            // Draw the magnifier from shapes (identical on every backend;
            // Linux's DejaVu Sans has no emoji anyway).
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(0.75), lineWidth: 1.6)
                    .frame(width: 10, height: 10)
                    .offset(x: -1.5, y: -1.5)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.75))
                    .frame(width: 6, height: 1.8)
                    .rotationEffect(.degrees(45))
                    .offset(x: 4, y: 4)
            }
            .frame(width: 16, height: 16)
            TextField(spec.prompt, text: Binding(get: spec.get, set: spec.set))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(white: 0, opacity: 0.06))
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

enum SplitStyleKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

/// Which column a phone shows of a split view, kept with the view.
@MainActor
final class CompactSplit {
    struct Inputs: Equatable {
        var preferred: String?
        var sidebar: AnyHashable?
        var content: AnyHashable?
    }
    /// The selection of a List in a column, read and cleared later than the
    /// column was built (a phone may show another one). The value is nil for no
    /// selection; compared, not described: a description of an app's own type
    /// is made by reflection, and each frame of a sidebar made one.
    struct Selection {
        var current: () -> AnyHashable?
        var clear: () -> Void
    }
    var selections: [String: Selection] = [:]
    /// The column shown, and what it was decided from.
    private(set) var shown: String?
    var inputs = Inputs()
    /// Changes with the column: hosts with their own navigation move on it
    /// (not for the first column, which they start on).
    private(set) var tick = 0
    /// The column a drawn split went back to, whose selection is cleared as it
    /// is built next.
    var clearing: String?
    let key: String

    init(key: String) { self.key = key }

    func show(_ column: String) {
        if let shown, shown != column { tick += 1 }
        shown = column
    }

    static func kept(_ ctx: inout BuildContext) -> CompactSplit {
        let key = ctx.path + "#navsplit"
        Runtime.shared.noteStateOwner(ctx.path, type: ObjectIdentifier(CompactSplit.self), storage: ctx.storage)
        if let existing = ctx.storage.locations[key] as? CompactSplit { return existing }
        let made = CompactSplit(key: key)
        ctx.storage.locations[key] = made
        return made
    }
}

extension NavigationSplitView: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    /// The columns, first to last, by the names the hosts use.
    private var columnNames: [String] { columnCount == 3 ? ["sidebar", "content", "detail"] : ["sidebar", "detail"] }

    /// What decides the column a phone shows, as it is now: the app's
    /// `preferredCompactColumn`, and the selection of each list before the
    /// detail.
    @MainActor
    private func inputs(_ split: CompactSplit) -> CompactSplit.Inputs {
        .init(preferred: preferredCompactColumn?.wrappedValue.wireName,
              sidebar: split.selections["sidebar"]?.current(), content: split.selections["content"]?.current())
    }

    private func furthest(_ inputs: CompactSplit.Inputs) -> Int {
        if inputs.content != nil { return columnNames.count - 1 }
        return inputs.sidebar == nil ? preferred(inputs) : max(preferred(inputs), 1)
    }

    private func preferred(_ inputs: CompactSplit.Inputs) -> Int {
        inputs.preferred.map { columnNames.firstIndex(of: $0) ?? columnNames.count - 1 } ?? 0
    }

    /// The column a phone shows: the furthest one the app's column or a
    /// selection asks for, as SwiftUI's. So a chosen row's detail stays while
    /// the row is chosen, whatever the app writes to its column, and the
    /// choice doesn't write that column. Where the user went back to holds
    /// until one of them changes (an app may keep its selection, or its
    /// column).
    @MainActor
    private func compactColumn(_ split: CompactSplit) -> String {
        let inputs = inputs(split)
        if let shown = split.shown, split.inputs == inputs, !Runtime.shared.splitReselectRequested { return shown }
        split.inputs = inputs
        split.show(columnNames[furthest(inputs)])
        return split.shown!
    }

    /// The user moved the split to `column`. Going back clears the selections
    /// from there on, and the app's column follows, as SwiftUI's do.
    @MainActor
    private func moved(to column: String, back: Bool, _ split: CompactSplit) {
        guard let index = columnNames.firstIndex(of: column) else { return }
        split.inputs = inputs(split)
        split.show(column)
        if back ? preferred(split.inputs) > index : furthest(split.inputs) < index {
            preferredCompactColumn?.wrappedValue = .named(column)
        }
        if back { for name in columnNames[index...].reversed() { split.selections[name]?.clear() } }
        // The app may have kept all it holds: the split is built again.
        Runtime.shared.stateDidChange(key: split.key)
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let style = ctx.env[SplitStyleKey.self]
        // Native-navigation hosts mount a REAL NavigationSplitView: serialize
        // the three columns raw (each wrapped in the reimplementation's
        // NavigationStack, which itself serializes a semantic `navstack`
        // node) and let the host own column sizing, materials, and the
        // sidebar toggle.
        if Renderer.hostRendersNavigation {
            Runtime.shared.splitViewPaths.insert(ctx.path)
            var widthHints: [String: Double] = [:]
            var widthBounds: [String: (min: Double?, max: Double?)] = [:]
            let split = CompactSplit.kept(&ctx)
            @MainActor
            func rawColumn(_ view: any View, _ suffix: String, wrapInBar: Bool) -> RenderNode {
                var sub = ctx.descend(suffix)
                if style != nil { sub.env[SplitStyleKey.self] = nil }
                Runtime.shared.columnWidthHint = nil
                Runtime.shared.columnWidthBounds = nil
                Runtime.shared.splitColumnBuilding = suffix == "detail" ? nil : suffix
                Runtime.shared.splitSelection = nil
                defer { Runtime.shared.splitSelection = nil }
                var node = wrapInBar
                    ? buildNode(view: NavigationStack { AnyView(view) }, ctx: &sub)
                    : buildNode(view: view, ctx: &sub)
                // A column that brings its own NavigationStack (or a TabView
                // of them), however deep in the app's own views: that one
                // is the column's, as in SwiftUI, and the split's goes. The
                // column is built inside the split's stack either way, so
                // its state keeps its place whichever it turns out to be.
                if wrapInBar, let content = node.navigationContent, _leadsToOwnNavigation(content) {
                    node = content
                }
                if let hint = Runtime.shared.columnWidthHint { widthHints[suffix] = hint }
                if let bounds = Runtime.shared.columnWidthBounds { widthBounds[suffix] = bounds }
                Runtime.shared.columnWidthHint = nil
                Runtime.shared.columnWidthBounds = nil
                Runtime.shared.splitColumnBuilding = nil
                if suffix != "detail" { split.selections[suffix] = Runtime.shared.splitSelection }
                return node
            }
            let children = columnCount == 2
                ? [
                    rawColumn(sidebar, "sidebar", wrapInBar: true),
                    rawColumn(detail, "detail", wrapInBar: true),
                ]
                : [
                    rawColumn(sidebar, "sidebar", wrapInBar: true),
                    rawColumn(content, "content", wrapInBar: true),
                    rawColumn(detail, "detail", wrapInBar: true),
                ]
            let shown = compactColumn(split)
            Runtime.shared.splitReselectRequested = false
            var params = ["dark": Runtime.shared.colorScheme == .dark ? "1" : "0"]
            for (column, width) in widthHints {
                params[column + "Width"] = String(Int(width))
            }
            for (column, bounds) in widthBounds {
                if let min = bounds.min { params[column + "WidthMin"] = String(Int(min)) }
                if let max = bounds.max { params[column + "WidthMax"] = String(Int(max)) }
            }
            if let style { params["style"] = style }
            // Two-column splits carry no content child; hosts key off `columns`.
            if columnCount == 2 { params["columns"] = "2" }
            // `columnVisibility` (regular width): hosts show/hide columns and
            // pin the sidebar open for `.all`.
            if let visibility = columnVisibility {
                params["visibility"] = visibility.wrappedValue.wireName
            }
            // `.toolbar(removing: .sidebarToggle)` seen in the sidebar column.
            if Runtime.shared.sidebarToggleRemoved {
                params["sidebarToggle"] = "0"
                Runtime.shared.sidebarToggleRemoved = false
            }
            // Compact presentations start on this column, and move to it at a
            // new tick (which makes each request distinct).
            if preferredCompactColumn != nil || shown != "sidebar" || split.tick > 0 { params["compact"] = shown }
            if split.tick > 0 { params["compactTick"] = String(split.tick) }
            let visibilityBinding = columnVisibility
            let spec = HostViewSpec(
                id: ctx.path + "#navsplit",
                kind: "navsplit",
                params: params,
                value: "",
                options: [],
                onChange: { value in
                    // The compact presentation moved to a column
                    // ("compact:<column>", ":back" when it went back). Back
                    // to a column clears the selections after it, as
                    // SwiftUI's compact split does when it pops back.
                    let back = value.hasSuffix(":back")
                    switch back ? String(value.dropLast(5)) : value {
                    case "compact:sidebar": moved(to: "sidebar", back: back, split)
                    case "compact:content": moved(to: "content", back: back, split)
                    case "compact:detail": moved(to: "detail", back: back, split)
                    // The host's own sidebar toggle (the Mac's, the desktop
                    // web's) at regular width: the app's binding follows it.
                    case "visibility:all": visibilityBinding?.wrappedValue = .all
                    case "visibility:detailOnly": visibilityBinding?.wrappedValue = .detailOnly
                    case "visibility:doubleColumn": visibilityBinding?.wrappedValue = .doubleColumn
                    default: break
                    }
                }
            )
            let node = RenderNode(kind: .hostView(spec))
            node.identityPath = spec.id
            node.children = children
            node.expandsWidth = true
            node.expandsHeight = true
            return node
        }

        // Build the sidebar before the detail, even when collapsed. Its
        // toolbar removal applies to both bars, only within this split.
        let previousRemoval = Runtime.shared.sidebarToggleRemoved
        Runtime.shared.sidebarToggleRemoved = false
        defer { Runtime.shared.sidebarToggleRemoved = previousRemoval }
        var widthHints: [String: Double] = [:]
        let splitID = ctx.path + "#navsplit"
        let split = CompactSplit.kept(&ctx)
        let visibility = columnVisibility
        let canToggle = columnCount == 2 && !Runtime.shared.compactWidth
        let overlaysDetail = canToggle && style == "prominentDetail"
        let hidden: Bool
        if overlaysDetail {
            switch visibility?.wrappedValue {
            case .all, .doubleColumn: hidden = false
            case .detailOnly: hidden = true
            default: hidden = !Runtime.shared.openOverlaySidebars.contains(splitID)
            }
        } else {
            hidden = canToggle && (visibility.map { $0.wrappedValue == .detailOnly }
                ?? Runtime.shared.hiddenSidebars.contains(splitID))
        }
        let toggle = {
            if let visibility {
                visibility.wrappedValue = hidden ? .all : .detailOnly
            } else if overlaysDetail {
                if hidden { Runtime.shared.openOverlaySidebars.insert(splitID) }
                else { Runtime.shared.openOverlaySidebars.remove(splitID) }
            } else if hidden {
                Runtime.shared.hiddenSidebars.remove(splitID)
            } else {
                Runtime.shared.hiddenSidebars.insert(splitID)
            }
            Runtime.shared.setNeedsRender()
        }
        @MainActor
        func column(_ view: any View, _ suffix: String, wrapInBar: Bool, backTo: String? = nil) -> RenderNode {
            var sub = ctx.descend(suffix)
            if style != nil { sub.env[SplitStyleKey.self] = nil }
            sub.regularSplitDetail = suffix == "detail" && !Runtime.shared.compactWidth
            sub.inRegularDetailColumn = sub.regularSplitDetail
            sub.sidebarToggle = nil
            // Keep the underlying detail bar in place under the overlay.
            if canToggle && suffix == "detail" && (hidden || overlaysDetail) {
                sub.sidebarToggle = (true, toggle)
            } else if canToggle && suffix == "sidebar" && !hidden {
                sub.sidebarToggle = (false, toggle)
            }
            Runtime.shared.columnWidthHint = nil
            Runtime.shared.splitColumnBuilding = suffix == "detail" ? nil : suffix
            Runtime.shared.splitSelection = nil
            // Back to the column before, as the semantic hosts report theirs
            // ("compact:<column>:back").
            Runtime.shared.compactSplitBack = backTo.map { previous in
                {
                    moved(to: previous, back: true, split)
                    split.clearing = previous
                    Runtime.shared.setNeedsRender()
                }
            }
            // Every column has its own bar, as in SwiftUI: its title, its
            // toolbar, Back on a phone. The sidebar and content lead with a
            // fixed title when they don't scroll; a detail keeps a full-bleed
            // root (a map). A column that brings its own NavigationStack keeps
            // that one, as the semantic path does.
            var node = wrapInBar
                ? buildNode(view: NavigationStack(staticTitleFallback: suffix != "detail") { AnyView(view) }, ctx: &sub)
                : buildNode(view: view, ctx: &sub)
            if wrapInBar, let content = node.navigationContent, _leadsToOwnNavigation(content) {
                node = content
            }
            Runtime.shared.compactSplitBack = nil
            if let hint = Runtime.shared.columnWidthHint { widthHints[suffix] = hint }
            Runtime.shared.columnWidthHint = nil
            Runtime.shared.splitColumnBuilding = nil
            if suffix != "detail" { split.selections[suffix] = Runtime.shared.splitSelection }
            Runtime.shared.splitSelection = nil
            let box = RenderNode.box(child: node)
            box.expandsHeight = true
            return box
        }

        // Compact width (a phone): one column at a time — the sidebar until a
        // selection advances to the content/detail, whose bar goes back.
        if Runtime.shared.compactWidth {
            @MainActor
            func build(_ name: String) -> RenderNode {
                switch name {
                case "detail":
                    return column(detail, "detail", wrapInBar: true, backTo: columnCount == 3 ? "content" : "sidebar")
                case "content":
                    return column(content, "content", wrapInBar: true, backTo: "sidebar")
                default:
                    return column(sidebar, "sidebar", wrapInBar: true)
                }
            }
            // The columns before the one shown are built once as the split
            // appears: a list there says its selection, which decides the
            // column.
            let appears = split.shown == nil
            // Back to a column clears its list's selection, by the list as it
            // is now.
            if let column = split.clearing {
                split.clearing = nil
                _ = build(column)
                split.selections[column]?.clear()
            }
            var shown = compactColumn(split)
            if appears {
                for name in columnNames.prefix(while: { $0 != shown }) { _ = build(name) }
                shown = compactColumn(split)
            }
            var box = build(shown)
            // A list built for the first time, or whose selection changed as
            // it was built, may ask for a further column (the one just built
            // is discarded for it).
            for _ in columnNames.dropFirst() {
                let next = compactColumn(split)
                guard next != shown else { break }
                shown = next
                box = build(shown)
            }
            Runtime.shared.splitReselectRequested = false
            // The columns before the one shown keep their state, as a
            // compact split's do in SwiftUI (they are the stack under it);
            // those after it are popped.
            if let at = columnNames.firstIndex(of: shown), at > 0 {
                let splitPath = ctx.path
                Runtime.shared.keepState(under: columnNames[..<at].map { splitPath + "/" + $0 })
            }
            box.expandsWidth = true
            return box
        }

        // Build the sidebar at its usual path even while hidden. Its state,
        // selection and toolbar preferences survive without any hit regions.
        let sidebarBox = column(sidebar, "sidebar", wrapInBar: true)
        let regularWidth: CGFloat = Runtime.shared.narrowSidebar ? 296 : 320
        if columnCount == 2 && widthHints["sidebar"] == nil { Runtime.shared.splitViewPaths.insert(ctx.path) }
        sidebarBox.fixedWidth = widthHints["sidebar"] ?? (columnCount == 2 ? regularWidth : 240)
        sidebarBox.background = [splitFill(Color.sidebarBackground)]

        let detailBox = column(detail, "detail", wrapInBar: true)
        detailBox.expandsWidth = true
        Runtime.shared.splitReselectRequested = false

        if overlaysDetail && !hidden {
            // Leave the detail at full width. The dimmed part is a sibling
            // of the sidebar, so empty space in the sidebar never closes it.
            detailBox.hitTestingDisabled = true
            let scrim = RenderNode.box(child: splitFill(Color(white: 0, opacity: 0.2)))
            scrim.expandsWidth = true
            scrim.expandsHeight = true
            scrim.tapAction = toggle
            scrim.pressFeedback = .none
            let foreground = RenderNode(kind: .stack(.horizontal))
            foreground.stackSpacing = 0
            foreground.expandsWidth = true
            foreground.expandsHeight = true
            foreground.children = [sidebarBox, scrim]
            let stack = RenderNode(kind: .stack(.depth))
            stack.expandsWidth = true
            stack.expandsHeight = true
            stack.children = [detailBox, foreground]
            return stack
        }

        let row = RenderNode(kind: .stack(.horizontal))
        row.stackSpacing = 0
        row.expandsWidth = true
        row.expandsHeight = true
        if columnCount == 2 {
            row.children = hidden ? [detailBox] : [sidebarBox, splitDivider(), detailBox]
            return row
        }
        let contentBox = column(content, "content", wrapInBar: true)
        contentBox.fixedWidth = widthHints["content"] ?? 340
        row.children = [sidebarBox, splitDivider(), contentBox, splitDivider(), detailBox]
        return row
    }
}

private func splitFill(_ color: Color) -> RenderNode {
    let fill = RenderNode(kind: .shape(.rectangle, fill: color, stroke: nil))
    fill.ignoresSafeArea = true
    return fill
}

private func splitDivider() -> RenderNode {
    let d = RenderNode(kind: .shape(.rectangle, fill: Color.separator, stroke: nil))
    d.fixedWidth = 1
    d.ignoresSafeArea = true
    d.expandsHeight = true
    return d
}

public struct NavigationLink<Label: View> {
    let label: Label
    let makeDestination: () -> any View
    /// The value form (`init(value:)`): pushed onto the stack's path, shown
    /// by the destination for its type. `.some(nil)`: a link to nothing,
    /// which does nothing.
    var value: AnyHashable?? = nil

    /// A link that pushes `value`, shown by the stack's
    /// `navigationDestination(for:)` for its type; nil does nothing.
    public init<P: Hashable>(value: P?, @ViewBuilder label: () -> Label) {
        self.label = label()
        makeDestination = { EmptyView() }
        self.value = .some(value.map { AnyHashable($0) })
    }

    public init<Destination: View>(
        @ViewBuilder destination: @escaping () -> Destination,
        @ViewBuilder label: () -> Label
    ) {
        self.label = label()
        makeDestination = { destination() }
    }

    /// The value form real SwiftUI code writes most:
    /// `NavigationLink(destination: DetailView()) { Label }`. The autoclosure
    /// defers construction to navigation time, matching Apple's signature.
    public init<Destination: View>(
        destination: @autoclosure @escaping () -> Destination,
        @ViewBuilder label: () -> Label
    ) {
        self.label = label()
        makeDestination = { destination() }
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension NavigationLink where Label == Text {
    @_disfavoredOverload
    public init<S: StringProtocol, P: Hashable>(_ title: S, value: P?) {
        label = Text(String(title))
        makeDestination = { EmptyView() }
        self.value = .some(value.map { AnyHashable($0) })
    }

    public init<P: Hashable>(_ titleKey: LocalizedStringKey, value: P?) {
        label = Text(titleKey)
        makeDestination = { EmptyView() }
        self.value = .some(value.map { AnyHashable($0) })
    }

    @_disfavoredOverload
    public init<Destination: View, S: StringProtocol>(
        _ title: S,
        @ViewBuilder destination: @escaping () -> Destination
    ) {
        let title = String(title)
        label = Text(title)
        makeDestination = { destination() }
    }
}

extension NavigationLink: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    private func activation(in nav: NavigationState?) -> (() -> Void)? {
        guard let nav else { return nil }
        switch value {
        case .some(.some(let value)):
            return { [weak nav] in nav?.push(value: value) }
        case .some(.none):
            return nil
        case .none:
            let destination = makeDestination
            return { [weak nav] in nav?.push(destination) }
        }
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend("navlink")
        let activate = activation(in: ctx.navigation)
        if !ctx.env.formRow {
            // A standalone link takes the enclosing button style. Let the
            // same control handle tint, the press and release, and a link
            // without a value becoming disabled.
            let button = Button(action: { activate?() }) { label }
            return buildNode(view: button.disabled(activate == nil), ctx: &sub)
        }

        // In a List or Form the row owns the link. Its label keeps its
        // colours and the row adds the disclosure indicator.
        let labelNode = buildNode(view: label, ctx: &sub)
        let chevron = RenderNode(kind: .text("›"))
        chevron.font = .body
        chevron.color = Color(white: 0, opacity: 0.3)
        let row = RenderNode(kind: .stack(.horizontal))
        row.stackSpacing = 6
        row.children = [labelNode, chevron]
        let box = RenderNode.box(child: row)
        box.isRowLink = true
        if ctx.env.isEnabled {
            box.rowLinkValue = value ?? nil
            if let activate {
                box.tapAction = activate
                box.pressFeedback = .ripple
            }
        }
        return box
    }
}

/// `navigationDestination(for:)`: how the enclosing stack shows a value of
/// the type, registered as the view that declares it builds.
struct _NavigationDestinationView {
    let child: any View
    let type: ObjectIdentifier
    let make: (AnyHashable) -> any View

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _NavigationDestinationView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // A declaration reaches the stack above it. If one disappears,
        // rebuilding only the child would leave the old builder registered.
        // Hidden screens keep their own declarations until they return.
        if let nav = ctx.navigation {
            let type = type, make = make, level = ctx.navigationLevel
            Runtime.shared.registerFrameEffect(chrome: true) { [weak nav] in
                guard let nav else { return }
                if level == 0 { nav.rootDestinations[type] = make }
                else if level <= nav.stack.count { nav.stack[level - 1].destinations[type] = make }
            }
        }
        var sub = ctx.descend("navdestination")
        return buildNode(view: child, ctx: &sub)
    }
}

extension _NavigationDestinationView: View {}

/// `navigationDestination(isPresented:)` / `(item:)`: a screen the binding
/// pushes onto the enclosing stack, and takes off.
struct _PresentedDestinationView {
    let child: any View
    let item: () -> AnyHashable?
    let dismiss: () -> Void
    let make: (AnyHashable) -> any View

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _PresentedDestinationView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let presenter = ctx.path
        if let nav = ctx.navigation {
            let current = item()
            let make = make, item = item
            nav.presentedDestinations[presenter] = { current.map(make) ?? EmptyView() }
            nav.presenterActive[presenter] = item
            let dismiss = dismiss
            Runtime.shared.registerFrameEffect { nav.present(presenter, item: current, onPop: dismiss) }
        }
        var sub = ctx.descend("navpresented")
        return buildNode(view: child, ctx: &sub)
    }
}

extension _PresentedDestinationView: View {}

struct _NavigationTitleView {
    let child: any View
    let title: String

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _NavigationTitleView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let nav = ctx.navigation, title = title, level = ctx.navigationLevel
        Runtime.shared.registerFrameEffect(same: _sameEffect("title", nav.map(ObjectIdentifier.init), level, title)) {
            nav?.setTitle(title, level: level)
        }
        var sub = ctx.descend("navtitle")
        return buildNode(view: child, ctx: &sub)
    }
}

struct _NavigationSubtitleView {
    let child: any View
    let subtitle: String

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _NavigationSubtitleView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let nav = ctx.navigation, subtitle = subtitle, level = ctx.navigationLevel
        Runtime.shared.registerFrameEffect(same: _sameEffect("subtitle", nav.map(ObjectIdentifier.init), level, subtitle)) {
            nav?.setSubtitle(subtitle, level: level)
        }
        var sub = ctx.descend("navsubtitle")
        return buildNode(view: child, ctx: &sub)
    }
}

/// The screen's `.bottomBar` toolbar as iOS 26 draws it: floating over the
/// content (a bottom `.safeAreaInset`, so the content scrolls on under it),
/// its items in Liquid Glass — a button with a symbol as a round glass
/// button, the `.searchable` field (`DefaultToolbarItem(kind: .search,
/// placement: .bottomBar)`) as a glass capsule — with `ToolbarSpacer`s
/// between. Built from views, so every renderer draws it.
@MainActor
func _withBottomBar(_ content: RenderNode, nav: NavigationState, ctx: inout BuildContext) -> RenderNode {
    // `.toolbarVisibility(.hidden, for: .bottomBar)`: the screen has none,
    // and a search field placed in it is hidden with it (it doesn't move to
    // the navigation bar).
    guard !nav.bottomBarItems.isEmpty, nav.bottomBarVisibility != .hidden else {
        if nav.bottomBarItems.contains(where: { $0 is _BottomBarSearch }) { Runtime.shared.pendingSearch = nil }
        return content
    }
    var sub = ctx.descend("bottombar")
    let row = RenderNode(kind: .stack(.horizontal))
    row.stackAlignment = .center
    row.stackSpacing = 10
    row.expandsWidth = true
    // What each item is, in order, for hosts that put the items in their
    // own bottom toolbar instead of drawing this row (param "bottomBar"):
    // "search", "fixed" / "flex" (a ToolbarSpacer; a fixed one has no view
    // in the row), "button" (an icon button) or "view".
    var kinds: [String] = []
    for (i, item) in nav.bottomBarItems.enumerated() {
        var itemCtx = sub.descend("item\(i)")
        if item is _BottomBarSearch {
            // The field leaves the navigation bar for this one.
            guard let search = Runtime.shared.pendingSearch else { continue }
            Runtime.shared.pendingSearch = nil
            let field = buildNode(view: _BottomSearchField(search: search), ctx: &itemCtx)
            field.pinRebuildSite()
            field.expandsWidth = true
            row.children.append(field)
            kinds.append("search")
        } else if let spacer = item as? _BottomBarSpacer {
            if !spacer.fixed { row.children.append(buildNode(view: Spacer(), ctx: &itemCtx)) }
            kinds.append(spacer.fixed ? "fixed" : "flex")
        } else {
            let within = Runtime.shared.buildingBarItems
            Runtime.shared.buildingBarItems = true
            let built = buildNode(view: AnyView(item).labelStyle(.iconOnly).foregroundColor(.primary), ctx: &itemCtx)
            Runtime.shared.buildingBarItems = within
            // A ControlGroup's buttons are buttons of the bar's.
            for node in barGroup(built)?.children ?? [built] {
                if firstTapAction(node) != nil, firstSymbolName(node) != nil, firstText(node) == nil {
                    // A bar button: a glass circle.
                    let circle = RenderNode.box(child: node)
                    circle.fixedWidth = 44
                    circle.fixedHeight = 44
                    circle.alignment = .center
                    circle.background = [RenderNode(kind: .gradient(.circle, Material.thin.resolvePaint()))]
                    row.children.append(circle)
                    kinds.append("button")
                } else {
                    node.pinRebuildSite()
                    node.expandsWidth = true
                    row.children.append(node)
                    kinds.append("view")
                }
            }
        }
    }
    // A button alone in the bar (its search field gone under the navigation
    // bar at regular width) sits in the middle, as an iPad's does.
    if kinds.filter({ $0 != "fixed" }) == ["button"] {
        row.children = [buildNode(view: Spacer(), ctx: &sub)] + row.children + [buildNode(view: Spacer(), ctx: &sub)]
        kinds = ["flex", "button", "flex"]
    }
    let bar = RenderNode.box(child: row)
    bar.padding = EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
    bar.expandsWidth = true
    let contentBox = RenderNode.box(child: content)
    contentBox.expandsWidth = true
    contentBox.expandsHeight = true
    let column = RenderNode(kind: .stack(.vertical))
    column.stackSpacing = 0
    column.expandsWidth = true
    column.expandsHeight = true
    column.children = [contentBox, bar]
    column.safeAreaEdge = "bottom"
    column.bottomBarItems = kinds.joined(separator: "\n")
    return column
}

/// The `.searchable` field in a bottom bar: a 44pt glass capsule.
struct _BottomSearchField {
    let search: SearchSpec

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(search.prompt, text: Binding(get: search.get, set: search.set))
                .textFieldStyle(.plain)
            if !search.get().isEmpty {
                Button { search.set("") } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: Capsule())
    }
}

/// `DefaultToolbarItem(kind:placement:)`: a system item placed in the
/// toolbar — the `.searchable` field in the bottom bar (`.search`). The
/// other kinds are where the system puts them already.
public struct DefaultToolbarItem {
    let kind: ToolbarDefaultItemKind
    let placement: ToolbarItemPlacement

    public init(kind: ToolbarDefaultItemKind, placement: ToolbarItemPlacement = .automatic) {
        self.kind = kind
        self.placement = placement
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive view") }
}

extension DefaultToolbarItem: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        // At the top (`_bottomBarAtTop`) the field is left to the navigation
        // bar, as a plain `.searchable`'s is.
        if kind.kind == .search, placement.slot == .bottom, !_bottomBarAtTop(ctx) {
            let nav = ctx.navigation
            Runtime.shared.registerFrameEffect(chrome: true) { nav?.bottomBarItems.append(_BottomBarSearch()) }
        }
        return RenderNode(kind: .box)
    }
}

/// `ToolbarSpacer(_:placement:)`: room between toolbar items — a small gap
/// between glass groups (`.fixed`) or all that is left (`.flexible`).
/// A toolbar spacer's width: Apple's top-level `SpacerSizing`.
public struct SpacerSizing: Sendable {
    let isFixed: Bool
    public static let fixed = SpacerSizing(isFixed: true)
    public static let flexible = SpacerSizing(isFixed: false)
}

public struct ToolbarSpacer {
    let sizing: SpacerSizing
    let placement: ToolbarItemPlacement

    public init(_ sizing: SpacerSizing = .flexible, placement: ToolbarItemPlacement = .automatic) {
        self.sizing = sizing
        self.placement = placement
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive toolbar content") }
}

extension ToolbarSpacer: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        if placement.slot == .bottom {
            let nav = ctx.navigation, fixed = sizing.isFixed
            Runtime.shared.registerFrameEffect(chrome: true) { nav?.bottomBarItems.append(_BottomBarSpacer(fixed: fixed)) }
        }
        return RenderNode(kind: .box)
    }
}

struct _BottomBarSearch {
    var body: some View { EmptyView() }
}

/// Whether a `.bottomBar` search field goes to the top here, as an iPad has
/// it in a split view's column: at regular width, in a column of a split
/// view (its columns side by side), the field sits under the navigation bar;
/// the bar's buttons stay at the bottom (an iPad's), and a host drawing the
/// Mac's toolbar takes them into it. A phone's width keeps iOS 26's floating
/// bar. (agent_ui's list chrome asks for the bottom bar everywhere but the
/// Mac and says so: the system moves it.)
@MainActor
func _bottomBarAtTop(_ ctx: BuildContext) -> Bool {
    ctx.env.horizontalSizeClass == .regular && Runtime.shared.splitColumnBuilding != nil
}


struct _BottomBarSpacer {
    let fixed: Bool
    var body: some View { EmptyView() }
}

public enum VerticalEdge: Int8, CaseIterable, Hashable, Sendable {
    case top
    case bottom

    /// A set of vertical edges.
    public struct Set: OptionSet, Sendable {
        public typealias Element = VerticalEdge.Set
        public let rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }
        public init(_ e: VerticalEdge) { self.rawValue = 1 << e.rawValue }
        public static let top = Set(.top)
        public static let bottom = Set(.bottom)
        public static let all: Set = [.top, .bottom]
    }
}

/// `.safeAreaInset(edge:)` / `.safeAreaBar(edge:)`: pins `inset` at the
/// given edge and shrinks the content to the remaining height (the
/// reimplementation has no OS safe area to extend into, so the inset is a
/// plain edge slot).
struct _SafeAreaInsetView<Content: View, Inset: View> {
    let content: Content
    let edge: VerticalEdge
    let spacing: CGFloat?
    let inset: Inset
    var bar = false

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _SafeAreaInsetView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var sub = ctx.descend("safearea")
        let contentNode = buildNode(view: content, ctx: &sub)
        var insetCtx = ctx.descend("inset")
        let insetNode = buildNode(view: inset, ctx: &insetCtx)
        insetNode.pinRebuildSite()
        insetNode.expandsWidth = true
        let contentBox = RenderNode.box(child: contentNode)
        contentBox.expandsWidth = true
        contentBox.expandsHeight = true
        let column = RenderNode(kind: .stack(.vertical))
        column.stackSpacing = spacing ?? 0
        column.expandsWidth = true
        column.expandsHeight = true
        column.children = edge == .top ? [insetNode, contentBox] : [contentBox, insetNode]
        column.safeAreaEdge = edge == .top ? "top" : "bottom"
        column.safeAreaBar = bar
        column.safeAreaSpacing = spacing
        return column
    }
}

extension View {
    /// How a value of `data`'s type is shown when it is pushed onto the
    /// enclosing stack (by `NavigationLink(value:)` or its bound path).
    nonisolated public func navigationDestination<D: Hashable, C: View>(
        for data: D.Type, @ViewBuilder destination: @escaping (D) -> C
    ) -> some View {
        _NavigationDestinationView(child: self, type: ObjectIdentifier(D.self), make: { value in
            if let value = value.base as? D { return destination(value) }
            return EmptyView()
        })
    }

    /// Pushes `destination` onto the enclosing stack while `isPresented` is
    /// true; Back sets it false.
    nonisolated public func navigationDestination<V>(
        isPresented: Binding<Bool>, @ViewBuilder destination: () -> V
    ) -> some View where V: View {
        let made = destination()
        return _PresentedDestinationView(
            child: self,
            item: { isPresented.wrappedValue ? AnyHashable(true) : nil },
            dismiss: { isPresented.wrappedValue = false },
            make: { _ in made })
    }

    /// Pushes `destination(item)` onto the enclosing stack while `item` is
    /// non-nil (another value replaces the screen); Back sets it nil.
    nonisolated public func navigationDestination<D, C>(
        item: Binding<Optional<D>>, @ViewBuilder destination: @escaping (D) -> C
    ) -> some View where D: Hashable, C: View {
        _PresentedDestinationView(
            child: self,
            item: { item.wrappedValue.map { AnyHashable($0) } },
            dismiss: { item.wrappedValue = nil },
            make: { value in
                guard let value = value.base as? D else { return EmptyView() }
                return destination(value)
            })
    }

    @_disfavoredOverload
    nonisolated public func navigationTitle<S: StringProtocol>(_ title: S) -> some View {
        let title = String(title)
        return _NavigationTitleView(child: self, title: title)
    }

    /// Secondary line under the navigation title (macOS 11 / iOS 26 shape).
    @_disfavoredOverload
    nonisolated public func navigationSubtitle<S: StringProtocol>(_ subtitle: S) -> some View {
        let subtitle = String(subtitle)
        return _NavigationSubtitleView(child: self, subtitle: subtitle)
    }

    nonisolated public func safeAreaInset<V: View>(
        edge: VerticalEdge, alignment: HorizontalAlignment = .center,
        spacing: CGFloat? = nil, @ViewBuilder content: () -> V
    ) -> some View {
        _SafeAreaInsetView(content: self, edge: edge, spacing: spacing, inset: content())
    }

    /// iOS 26 `safeAreaBar`: the same slot as `safeAreaInset`, marked as a
    /// bar for hosts that draw the bar's edge effect.
    nonisolated public func safeAreaBar<V: View>(
        edge: VerticalEdge, alignment: HorizontalAlignment = .center,
        spacing: CGFloat? = nil, @ViewBuilder content: () -> V
    ) -> some View {
        _SafeAreaInsetView(content: self, edge: edge, spacing: spacing, inset: content(), bar: true)
    }
}

/// `.toolbar { Button("Open") { … } }` — a trailing navigation-bar item. Mirrors
/// SwiftUI's ViewBuilder `toolbar(content:)` overload (the same source compiles
/// against real SwiftUI on Apple). We pull the first button's label text and
/// tap action out of the toolbar content and hand them to the navigation bar,
/// which renders a native trailing button.
struct _ToolbarView<Content: View> {
    let child: any View
    let content: Content

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ToolbarView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        var probe = ctx.descend("toolbaritem")
        // Building the toolbar content registers any `ToolbarItem`s into the
        // navigation state as a side effect (their nodes are placeholders).
        let itemNode = buildNode(view: content, ctx: &probe)
        // Legacy bare-button form (`.toolbar { Button }`): pull the first
        // button's label + action as the single trailing item. ToolbarItems
        // return tap-free placeholders, so the probe can't double-register.
        if let action = firstTapAction(itemNode) {
            let nav = ctx.navigation, title = firstText(itemNode) ?? "Open"
            Runtime.shared.registerFrameEffect(chrome: true) {
                nav?.trailingTitle = title
                nav?.trailingAction = action
            }
        }
        var sub = ctx.descend("toolbarchild")
        return buildNode(view: child, ctx: &sub)
    }
}

extension View {
    /// Disfavored, as Apple's is: items (`ToolbarItem`, …) are toolbar
    /// content, and take the `ToolbarContent` form (ToolbarContent.swift).
    @_disfavoredOverload
    nonisolated public func toolbar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        _ToolbarView(child: self, content: content())
    }
}

/// Where a `ToolbarItem` goes in the navigation bar. Mirrors SwiftUI's
/// placements, collapsed to the two slots the reimplementation's bar has:
/// leading (`.navigation` / `.topBarLeading` / `.cancellationAction`) and
/// trailing (everything else, matching SwiftUI's defaults).
public struct ToolbarItemPlacement: Sendable {
    enum Slot { case leading, trailing, principal, bottom }
    let slot: Slot
    /// Its own name ("confirmationAction", …), for hosts with every
    /// placement (params "leadingPlacements" / "trailingPlacements"): a
    /// confirmation is bold there, a cancellation where the system puts it.
    var name = "automatic"

    public static let automatic = ToolbarItemPlacement(slot: .trailing)
    public static let primaryAction = ToolbarItemPlacement(slot: .trailing, name: "primaryAction")
    public static let confirmationAction = ToolbarItemPlacement(slot: .trailing, name: "confirmationAction")
    public static let topBarTrailing = ToolbarItemPlacement(slot: .trailing, name: "topBarTrailing")
    public static let navigation = ToolbarItemPlacement(slot: .leading, name: "navigation")
    public static let cancellationAction = ToolbarItemPlacement(slot: .leading, name: "cancellationAction")
    public static let topBarLeading = ToolbarItemPlacement(slot: .leading, name: "topBarLeading")
    /// A centered bar item. Hosts that render a center slot (web) show it
    /// there; others fall back to the trailing cluster — it rides the
    /// trailing list on the wire with its index in the `principal` param.
    public static let principal = ToolbarItemPlacement(slot: .principal)
    /// A bar under the content holding the item's VIEW (a composer's
    /// TextField + button row, not just a title) — see `_withBottomBar`.
    public static let bottomBar = ToolbarItemPlacement(slot: .bottom)
    public static let keyboard = ToolbarItemPlacement(slot: .bottom)
}

/// One navigation-bar item inside `.toolbar { … }`. The content's first
/// button label (text or an `Image(systemName:)` glyph) and tap action become
/// a native bar button in the placement's slot; items keep declaration order.
public struct ToolbarItem<Content: View> {
    let placement: ToolbarItemPlacement
    let content: Content

    public init(placement: ToolbarItemPlacement = .automatic, @ViewBuilder content: () -> Content) {
        self.placement = placement
        self.content = content()
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive toolbar content") }
}

extension ToolbarItem: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        if placement.slot == .bottom {
            let nav = ctx.navigation, content = content
            Runtime.shared.registerFrameEffect(chrome: true) { nav?.bottomBarItems.append(content) }
            return RenderNode(kind: .box)
        }
        var probe = ctx.descend("item")
        let node = buildToolbarContent(content, ctx: &probe)
        // A ControlGroup: its buttons are items beside each other.
        if barGroup(node) != nil {
            placeBarItems(of: node, placement: placement, ctx: &ctx)
            return RenderNode(kind: .box)
        }
        var item: _BarItem?
        if let picker = firstHostView(node, kind: "picker") {
            // A Picker in the bar becomes a segmented control (hosts with a
            // bar segment slot; others show its title as an inert item).
            item = _BarItem(
                title: picker.params["title"] ?? "", action: {},
                segments: picker.options, selected: Int(picker.value) ?? 0,
                onSelect: { picker.onChange?(String($0)) })
        } else if let menu = firstHostView(node, kind: "menu") {
            item = _menuBarItem(menu, in: node, path: ctx.path)
        } else if let action = firstTapAction(node) {
            // An icon item's accessible name is its title (`Button("Settings",
            // systemImage:)`) unless `.accessibilityLabel` says otherwise.
            let symbol = firstSymbolName(node)
            let words = firstText(node)
            // A worded label (a title, a name pill) shows its words; the
            // symbol stands in only for an icon-only label, and then the
            // words of a `Button("Settings", systemImage:)` name it.
            item = _BarItem(title: words ?? symbolGlyphIn(node) ?? "•", action: action,
                            accessibilityLabel: firstAccessibilityLabel(node) ?? (words == nil ? nil : (symbol != nil ? words : nil)),
                            accessibilityIdentifier: firstAccessibilityIdentifier(node),
                            symbolName: words == nil ? symbol : nil,
                            prominent: firstButtonRole(node) == .confirm,
                            disabled: firstButtonDisabled(node))
            if words != nil { item?.font = firstTextFont(node) }
        }
        // A `.principal` item with nothing to tap (a styled title, a logo,
        // an avatar) is the bar's principal view, shown in place of the
        // title, as on Apple's platforms.
        if item == nil, placement.slot == .principal, let nav = ctx.navigation, !isEmptyBox(node) {
            Runtime.shared.registerFrameEffect(chrome: true) { nav.principalContent = node }
            return RenderNode(kind: .box)
        }
        if item == nil { _reportDroppedBarItem(node, path: ctx.path) }
        if let menuItem = item, menuItem.menuItems != nil { _presentBarMenu(menuItem, path: ctx.path, ctx: &ctx) }
        if let nav = ctx.navigation, var item {
            item.placement = placement.name
            if item.segments == nil { _placeBarItem(&item, from: node) }
            let slot = placement.slot, registered = item
            let principal = isPlainBarLabel(node) ? nil : node
            Runtime.shared.registerFrameEffect(chrome: true) {
                switch slot {
                case .leading: nav.leadingItems.append(registered)
                case .trailing: nav.trailingItems.append(registered)
                case .principal:
                    nav.principalIndex = nav.trailingItems.count
                    if let principal { nav.principalContent = principal }
                    nav.trailingItems.append(registered)
                case .bottom:
                    break
                }
            }
        }
        // A tap-free placeholder: the item renders in the BAR, not inline
        // (and the enclosing toolbar's legacy probe must not re-extract it).
        return RenderNode(kind: .box)
    }
}

/// `ToolbarItemGroup(placement:) { Button; Button; … }`: every button in the
/// group becomes its own bar item in the placement's slot, in declaration
/// order (Shaker's on iOS, its pencil / play cluster).
public struct ToolbarItemGroup<Content: View> {
    let placement: ToolbarItemPlacement
    let content: Content

    public init(placement: ToolbarItemPlacement = .automatic, @ViewBuilder content: () -> Content) {
        self.placement = placement
        self.content = content()
    }

    public typealias Body = Never
    public var body: Never { fatalError("primitive toolbar content") }
}

extension ToolbarItemGroup: _PrimitiveView {
    /// Built as a primitive, statically, through its own `_makeView`
    /// (View.swift): the requirement every view has, Apple's included.
    @MainActor public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ViewOutputs(node: buildPrimitive(view.value, ctx: &inputs.context.pointee))
    }

    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        if placement.slot == .bottom {
            let nav = ctx.navigation, content = content
            Runtime.shared.registerFrameEffect(chrome: true) { nav?.bottomBarItems.append(content) }
            return RenderNode(kind: .box)
        }
        var probe = ctx.descend("group")
        placeBarItems(of: buildToolbarContent(content, ctx: &probe), placement: placement, ctx: &ctx)
        return RenderNode(kind: .box)
    }
}

/// The `ControlGroup` that is a bar item's content, whatever modifiers there
/// are around it.
private func barGroup(_ node: RenderNode) -> RenderNode? {
    if node.isBarGroup { return node }
    return node.children.count == 1 ? barGroup(node.children[0]) : nil
}

/// Every button and menu in `node` as an item of the bar, in the placement's
/// slot, in order.
@MainActor
private func placeBarItems(of node: RenderNode, placement: ToolbarItemPlacement, ctx: inout BuildContext) {
    for (index, (button, label)) in barTargets(node).enumerated() {
        var item: _BarItem
        if case .hostView(let menu) = button.kind, menu.kind == "menu" {
            let path = ctx.path + "#\(index)"
            item = _menuBarItem(menu, in: button, path: path)
            _presentBarMenu(item, path: path, ctx: &ctx)
        } else {
            guard let action = button.tapAction else { continue }
            let symbol = firstSymbolName(button)
            let words = firstText(button)
            item = _BarItem(title: words ?? symbolGlyphIn(button) ?? "•", action: action,
                            accessibilityLabel: label ?? firstAccessibilityLabel(button) ?? (symbol != nil ? words : nil),
                            symbolName: words == nil ? symbol : nil,
                            prominent: firstButtonRole(button) == .confirm,
                            disabled: button.buttonDisabled)
            if words != nil { item.font = firstTextFont(button) }
        }
        _placeBarItem(&item, from: button)
        let nav = ctx.navigation, slot = placement.slot, placed = item
        Runtime.shared.registerFrameEffect(chrome: true) {
            switch slot {
            case .leading: nav?.leadingItems.append(placed)
            case .principal:
                nav?.principalIndex = nav?.trailingItems.count ?? 0
                nav?.trailingItems.append(placed)
            default: nav?.trailingItems.append(placed)
            }
        }
    }
}

/// `tapTargets`, with the toolbar's menus among them in order: what a
/// `ToolbarItemGroup` makes bar items of.
func barTargets(_ node: RenderNode, inheritedLabel: String? = nil) -> [(node: RenderNode, label: String?)] {
    let label = node.accessibilityLabel ?? inheritedLabel
    if node.tapAction != nil { return [(node, label)] }
    if case .hostView(let spec) = node.kind, spec.kind == "menu" { return [(node, label)] }
    return node.children.flatMap { barTargets($0, inheritedLabel: label) }
}

/// The outermost tappable nodes of a subtree, in order (each button once —
/// nested taps inside a button are its label, not more buttons), each with
/// the accessibility label of its nearest wrapping modifier (`.accessibilityLabel`
/// on a Button wraps the button's node, so it sits ABOVE the tap).
func tapTargets(_ node: RenderNode, inheritedLabel: String? = nil) -> [(node: RenderNode, label: String?)] {
    let label = node.accessibilityLabel ?? inheritedLabel
    if node.tapAction != nil { return [(node, label)] }
    return node.children.flatMap { tapTargets($0, inheritedLabel: label) }
}

/// `NavigationBarItem.TitleDisplayMode` (iOS's `.navigationBarTitleDisplayMode`).
public struct NavigationBarItem {
    public enum TitleDisplayMode: Sendable {
        case automatic
        case inline
        case large
    }
}

extension View {
    /// iOS's `.navigationBarTitleDisplayMode(_:)`, the same knob as
    /// `.toolbarTitleDisplayMode`.
    nonisolated public func navigationBarTitleDisplayMode(_ mode: NavigationBarItem.TitleDisplayMode) -> some View {
        let mapped: ToolbarTitleDisplayMode
        switch mode {
        case .automatic: mapped = .automatic
        case .inline: mapped = .inline
        case .large: mapped = .large
        }
        return _ToolbarTitleDisplayModeView(child: self, mode: mapped)
    }
}

/// How the navigation title renders. `.inline` keeps the compact bar title
/// only (no injected large-title header) — the cross-platform
/// `.toolbarTitleDisplayMode` API (iOS 17 / macOS 14).
public struct ToolbarTitleDisplayMode: Sendable {
    enum Kind: Hashable, Sendable { case automatic, inline, inlineLarge, large }
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
    public static let automatic = ToolbarTitleDisplayMode(.automatic)
    public static let inline = ToolbarTitleDisplayMode(.inline)
    public static let inlineLarge = ToolbarTitleDisplayMode(.inlineLarge)
    public static let large = ToolbarTitleDisplayMode(.large)
}

extension View {
    /// `.navigationBarBackButtonHidden`: the screen's bar has no Back (a
    /// flow the app moves through itself); each renderer's bar leaves it
    /// out, the title and items stay.
    nonisolated public func navigationBarBackButtonHidden(_ hidesBackButton: Bool = true) -> some View {
        _BackButtonHiddenView(child: self, hidden: hidesBackButton)
    }
}

struct _BackButtonHiddenView {
    let child: any View
    let hidden: Bool

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _BackButtonHiddenView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let nav = ctx.navigation, hidden = hidden
        Runtime.shared.registerFrameEffect(chrome: true, same: _sameEffect("backhidden", nav.map(ObjectIdentifier.init), hidden)) {
            if hidden { nav?.backButtonHidden = true }
        }
        var sub = ctx.descend("backhidden")
        return buildNode(view: child, ctx: &sub)
    }
}

extension View {
    /// Bars shown or hidden while this screen is the one shown:
    /// `.navigationBar` (also `.automatic`) with its title, `.bottomBar` (the
    /// screen's `.bottomBar` items) and `.tabBar` (the enclosing TabView's).
    /// A screen pushed over it, or another tab, has its bars as it says.
    /// `.visible` shows a navigation bar where it would have none.
    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    nonisolated public func toolbarVisibility(_ visibility: Visibility, for bars: ToolbarPlacement...) -> some View {
        _ToolbarVisibilityView(child: self, visibility: visibility, bars: bars)
    }

    /// As `toolbarVisibility(_:for:)`, its older name.
    @available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
    nonisolated public func toolbar(_ visibility: Visibility, for bars: ToolbarPlacement...) -> some View {
        _ToolbarVisibilityView(child: self, visibility: visibility, bars: bars)
    }

    /// Whether the navigation bar (`.navigationBar`, `.automatic`) draws a
    /// background of its own while this screen is shown: `.hidden` leaves it
    /// on nothing, so a background behind the stack shows through it. Other
    /// bars' backgrounds are the host's.
    @available(iOS 18.0, macOS 15.0, tvOS 18.0, watchOS 11.0, *)
    nonisolated public func toolbarBackgroundVisibility(_ visibility: Visibility, for bars: ToolbarPlacement...) -> some View {
        _ToolbarBackgroundView(child: self, visibility: visibility, bars: bars)
    }

    /// As `toolbarBackgroundVisibility(_:for:)`, its older name.
    @available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
    nonisolated public func toolbarBackground(_ visibility: Visibility, for bars: ToolbarPlacement...) -> some View {
        _ToolbarBackgroundView(child: self, visibility: visibility, bars: bars)
    }
}

struct _ToolbarBackgroundView {
    let child: any View
    let visibility: Visibility
    let bars: [ToolbarPlacement]

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ToolbarBackgroundView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let nav = ctx.navigation, visibility = visibility
        if bars.contains(.navigationBar) || bars.contains(.automatic) {
            let navID = nav.map(ObjectIdentifier.init)
            Runtime.shared.registerFrameEffect(chrome: true, same: _sameEffect("barbackground", navID, visibility)) {
                nav?.barBackground = visibility
            }
        }
        var sub = ctx.descend("barbackground")
        return buildNode(view: child, ctx: &sub)
    }
}

struct _ToolbarVisibilityView {
    let child: any View
    let visibility: Visibility
    let bars: [ToolbarPlacement]

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ToolbarVisibilityView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let nav = ctx.navigation, tabBar = ctx.tabBar, visibility = visibility
        // Each the same registration as last time when the bar and the
        // visibility are, so the view can be built again alone.
        let navID = nav.map(ObjectIdentifier.init), tabBarID = tabBar.map(ObjectIdentifier.init)
        if bars.contains(.navigationBar) || bars.contains(.automatic) {
            Runtime.shared.registerFrameEffect(chrome: true, same: _sameEffect("barvisibility", navID, visibility)) {
                nav?.barVisibility = visibility
            }
        }
        if bars.contains(.bottomBar) {
            Runtime.shared.registerFrameEffect(chrome: true, same: _sameEffect("bottombarvisibility", navID, visibility)) {
                nav?.bottomBarVisibility = visibility
            }
        }
        if bars.contains(.tabBar) {
            Runtime.shared.registerFrameEffect(chrome: true, same: _sameEffect("tabbarvisibility", tabBarID, visibility)) {
                tabBar?.visibility = visibility
            }
        }
        var sub = ctx.descend("barvisibility")
        return buildNode(view: child, ctx: &sub)
    }
}

struct _ToolbarTitleDisplayModeView {
    let child: any View
    let mode: ToolbarTitleDisplayMode

    typealias Body = Never
    var body: Never { fatalError("primitive view") }
}

extension _ToolbarTitleDisplayModeView: _InternalPrimitiveView {
    @MainActor
    func makeNode(_ ctx: inout BuildContext) -> RenderNode {
        let nav = ctx.navigation, mode = mode
        Runtime.shared.registerFrameEffect(chrome: true) { nav?.titleDisplayMode = mode }
        var sub = ctx.descend("titlemode")
        return buildNode(view: child, ctx: &sub)
    }
}

extension View {
    // Apple shipped this in iOS 17 / macOS 14, so it is spelled that way
    // here too: on Apple the rules must be Apple's, whichever renderer is
    // drawing. The attribute names only Apple's platforms, so the `*` case
    // covers the ones we implement ourselves and it costs them nothing.
    #if !ISOMER_COMPILED_FEATURE
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    #endif
    nonisolated public func toolbarTitleDisplayMode(_ mode: ToolbarTitleDisplayMode) -> some View {
        _ToolbarTitleDisplayModeView(child: self, mode: mode)
    }
}

/// First text string in a subtree (e.g. a toolbar button's label).
/// One navigation-bar item: a titled button, or (with `segments`) a
/// segmented control whose selection reports through `onSelect`.
struct _BarItem {
    var title: String
    var action: () -> Void
    /// `.accessibilityLabel` on the item's button (icon-only items).
    var accessibilityLabel: String? = nil
    /// `.accessibilityIdentifier` on the item's button: what a driver finds
    /// it by (params "leadingIds" / "trailingIds").
    var accessibilityIdentifier: String? = nil
    /// The SF Symbol name when the item's label is an `Image(systemName:)`
    /// (its `title` is the stand-in glyph).
    var symbolName: String? = nil
    var segments: [String]? = nil
    var selected = 0
    var onSelect: (Int) -> Void = { _ in }
    /// A `.confirm`-role button: hosts render it bold/prominent.
    var prominent = false
    /// Its button is disabled (`.disabled(true)`): hosts draw it greyed and
    /// take no press (the action is already a no-op).
    var disabled = false
    /// The placement it was given, by name.
    var placement = "automatic"
    /// A `Menu` in the bar: its actions' titles (`onSelect` takes the
    /// index). Hosts with a menu in their bar draw one and report
    /// "leadingMenu:<item>:<index>" / "trailingMenu:<item>:<index>"; others
    /// show the item as a button, whose `action` shows the actions as a
    /// confirmation dialog.
    var menuItems: [String]? = nil
    /// The same with their symbols, roles and layout.
    var menu: MenuContents? = nil
    /// The label's typeface, when its words are in a `Font.custom` one (an
    /// icon font's glyph, a brand's face): hosts that draw the item's title
    /// draw it in that family at that size.
    var font: _BarFont? = nil
    /// The `.offset`s on its content, summed from the item down through its
    /// button to what its label draws: hosts move the item by it, as Apple's
    /// bar does, without moving the items beside it.
    var offset = CGSize.zero
    /// The padding around its label on that way down, summed per edge: it
    /// widens (or, negative, narrows) the item's slot on that side, so the
    /// label sits where it does on Apple's platforms.
    var padding = EdgeInsets()
    /// Its label's colour (`.foregroundStyle` on its words or symbol), nil
    /// when automatic: hosts draw the item in the bar's colour then.
    var color: Color? = nil
}

/// A bar item's `Font.custom` family and size.
struct _BarFont {
    var family: String
    var size: Double
}

/// The `Font.custom` family and size of a subtree's first text (the text
/// `firstText` finds), nil when it is in the system's.
func firstTextFont(_ node: RenderNode) -> _BarFont? {
    if case .text = node.kind, node.symbolName == nil {
        return node.font.family.map { _BarFont(family: $0, size: Double(node.font.size)) }
    }
    for child in node.children where firstText(child) != nil {
        return firstTextFont(child)
    }
    return nil
}

/// The bar's fonts param ("leadingFonts" / "trailingFonts"): per item,
/// "<family>\t<size>", empty for an item in the system's typeface.
func _fontsParam(_ items: [_BarItem]) -> String {
    items.map { $0.font.map { "\($0.family)\t\($0.size)" } ?? "" }.joined(separator: "\n")
}

/// The menus' actions per item, U+001F-joined, newline-joined across items
/// (empty for an item that isn't a menu).
func _menusParam(_ items: [_BarItem]) -> String {
    items.map { ($0.menuItems ?? []).joined(separator: "\u{1F}") }.joined(separator: "\n")
}

/// The menus' rows whole, newline-joined across items ("" when no item is a
/// menu): each as a context menu's items are encoded, then, after a group
/// separator, their layout if they have one.
func _menuItemsParam(_ items: [_BarItem]) -> String {
    guard items.contains(where: { $0.menu != nil }) else { return "" }
    return items.map { item in
        guard let menu = item.menu else { return "" }
        let rows = encodeRowActions(menu.items, keepSystemTint: true) + (menu.layout.map { "\u{1D}" + MenuContents.encoded($0) } ?? "")
        return rows.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: " ")
    }.joined(separator: "\n")
}

/// The nodes from a bar item's content down to what its label draws (its
/// words, else its symbol, else its button): where the `.offset`s, padding
/// and colour that place and tint the item are.
func _barLabelPath(_ node: RenderNode) -> [RenderNode] {
    let words = firstText(node) != nil
    func path(_ n: RenderNode, to target: (RenderNode) -> Bool) -> [RenderNode]? {
        if target(n) { return [n] }
        for child in n.children {
            if let rest = path(child, to: target) { return [n] + rest }
        }
        return nil
    }
    let label = path(node) { n in
        if case .text = n.kind { return (n.symbolName == nil) == words }
        return false
    }
    return label ?? path(node) { $0.tapAction != nil } ?? [node]
}

/// A bar item's place and colour from its content (`_BarItem.offset`,
/// `padding`, `color`).
func _placeBarItem(_ item: inout _BarItem, from node: RenderNode) {
    let path = _barLabelPath(node)
    item.offset = path.reduce(CGSize.zero) { CGSize(width: $0.width + $1.offsetX, height: $0.height + $1.offsetY) }
    // A bordered button's own padding is its look, which the host's bar
    // button has already; the app's `.padding` is a box of its own.
    item.padding = path.filter { $0.buttonStyleName == nil }.reduce(EdgeInsets()) {
        EdgeInsets(top: $0.top + $1.padding.top, leading: $0.leading + $1.padding.leading,
                   bottom: $0.bottom + $1.padding.bottom, trailing: $0.trailing + $1.padding.trailing)
    }
    if let label = path.last, case .text = label.kind, !label.colorAuto { item.color = label.color }
}

/// A number in a bar param: whole numbers without a fraction ("3", "-2.5").
private func _barNumber<N: BinaryFloatingPoint>(_ value: N) -> String {
    let double = Double(value)
    return double == double.rounded() && abs(double) < 1e9 ? String(Int(double)) : String(double)
}

/// Per item, `entry` or "" for an item without one, newline-joined; ""
/// when no item has one (the common case adds nothing to the tree).
private func _barStyleParam(_ items: [_BarItem], _ entry: (_BarItem) -> [Double]?) -> String {
    let entries = items.map(entry)
    guard entries.contains(where: { $0 != nil }) else { return "" }
    return entries.map { $0.map { $0.map(_barNumber).joined(separator: ",") } ?? "" }.joined(separator: "\n")
}

/// The bar items' places and colours, as the stack's params, for both
/// sides (hosts that draw the bar read them per item, by index):
/// - "leadingOffsets" / "trailingOffsets": "x,y", the item's `.offset`s;
/// - "leadingPaddings" / "trailingPaddings": "top,leading,bottom,trailing",
///   the padding around its label (SwiftUI's `EdgeInsets` order);
/// - "leadingColors" / "trailingColors": "r,g,b,a" (0...1), its label's
///   colour.
/// An item without one has "" in its place; a side where none has one has
/// no param.
func _barItemStyleParams(leading: [_BarItem], trailing: [_BarItem]) -> [String: String] {
    func offsets(_ items: [_BarItem]) -> String {
        _barStyleParam(items) { $0.offset == .zero ? nil : [Double($0.offset.width), Double($0.offset.height)] }
    }
    func paddings(_ items: [_BarItem]) -> String {
        _barStyleParam(items) {
            let p = $0.padding
            return p == EdgeInsets() ? nil : [Double(p.top), Double(p.leading), Double(p.bottom), Double(p.trailing)]
        }
    }
    func colors(_ items: [_BarItem]) -> String {
        _barStyleParam(items) { $0.color.map { [$0.red, $0.green, $0.blue, $0.alpha] } }
    }
    let params = [
        "leadingOffsets": offsets(leading), "trailingOffsets": offsets(trailing),
        "leadingPaddings": paddings(leading), "trailingPaddings": paddings(trailing),
        "leadingColors": colors(leading), "trailingColors": colors(trailing),
    ]
    // Left out where empty: most bars place and tint nothing.
    return params.filter { !$0.value.isEmpty }
}

/// One side's places and colours back from the stack's params, per item
/// (for a bar the core draws itself).
package struct _BarItemStyle {
    package var offset = CGSize.zero
    package var padding = EdgeInsets()
    package var color: Color?

    package static func parse(_ params: [String: String], side: String, count: Int) -> [_BarItemStyle] {
        func entries(_ key: String) -> [[Double]] {
            let lines = (params[side + key] ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            return (0 ..< count).map { i in
                i < lines.count ? lines[i].split(separator: ",").compactMap { Double($0) } : []
            }
        }
        let offsets = entries("Offsets"), paddings = entries("Paddings"), colors = entries("Colors")
        return (0 ..< count).map { i in
            var style = _BarItemStyle()
            if offsets[i].count == 2 { style.offset = CGSize(width: offsets[i][0], height: offsets[i][1]) }
            if paddings[i].count == 4 {
                style.padding = EdgeInsets(top: paddings[i][0], leading: paddings[i][1], bottom: paddings[i][2], trailing: paddings[i][3])
            }
            if colors[i].count == 4 {
                style.color = Color(red: colors[i][0], green: colors[i][1], blue: colors[i][2], opacity: colors[i][3])
            }
            return style
        }
    }
}

/// A toolbar Menu as a bar item: its label's words or symbol, its actions
/// by title, and an action that shows them as a confirmation dialog where
/// the host has no menu in its bar.
@MainActor
func _menuBarItem(_ menu: HostViewSpec, in node: RenderNode, path: String) -> _BarItem {
    let actions = Array(menu.options.dropFirst())
    let symbol = firstSymbolName(node)
    let name = menu.options.first.flatMap { $0.isEmpty ? nil : $0 }
    // A label that is a symbol alone shows it, and has the menu's name to
    // be read by.
    let words = firstText(node) ?? (symbol == nil ? name : nil)
    return _BarItem(
        title: words ?? symbolGlyphIn(node) ?? "•",
        action: { _setBarMenuOpen(true, path: path) },
        accessibilityLabel: firstAccessibilityLabel(node) ?? (symbol != nil ? words ?? name : nil),
        accessibilityIdentifier: firstAccessibilityIdentifier(node),
        symbolName: words == nil ? symbol : nil,
        onSelect: { menu.onChange?(String($0 + 1)) },
        menuItems: actions,
        menu: menu.menu,
        font: firstText(node) != nil ? firstTextFont(node) : nil)
}

/// Opens or closes a toolbar Menu's fallback, and has its item built again
/// as a `@State` of its own would: a frame builds only what changed.
@MainActor
private func _setBarMenuOpen(_ open: Bool, path: String) {
    Runtime.shared.barMenuOpen[path] = open
    Runtime.shared.stateDidChange(key: path + "#barmenu")
    Runtime.shared.requestFrame()
}

/// While a toolbar Menu's fallback is open (`Runtime.barMenuOpen`): its
/// actions as a confirmation dialog, each closing it and doing its action.
@MainActor
func _presentBarMenu(_ item: _BarItem, path: String, ctx: inout BuildContext) {
    guard Runtime.shared.barMenuOpen[path] == true, let actions = item.menuItems else { return }
    let close = { _setBarMenuOpen(false, path: path) }
    var sub = ctx.descend("barmenu")
    let content = buildNode(view: _BarMenuActions(titles: actions, select: { index in
        close()
        item.onSelect(index)
    }, cancel: close), ctx: &sub)
    Runtime.shared.pendingPresentations.append(PendingPresentation(
        id: path + "#barmenu",
        style: .alert(title: "", message: ""),
        content: content,
        dismiss: close
    ))
}

/// A bar Menu's actions as a dialog's buttons, one under another as a menu's
/// rows are (it may have many), each a finger's height, and a way out.
struct _BarMenuActions: View {
    let titles: [String]
    let select: (Int) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { entry in
                Button { select(entry.offset) } label: { row(entry.element) }
            }
            Button(role: .cancel, action: cancel) { row("Cancel") }
        }
    }

    private func row(_ title: String) -> some View {
        Text(title).frame(minWidth: 240, minHeight: 44)
    }
}

/// An empty box: no content.
func isEmptyBox(_ node: RenderNode) -> Bool {
    if case .box = node.kind { return node.children.isEmpty }
    return false
}

/// A toolbar item that makes no bar item (no button, picker or menu in it),
/// said once: hosts show nothing for it.
@MainActor
func _reportDroppedBarItem(_ node: RenderNode, path: String) {
    // An empty box is no content: nothing was dropped.
    if isEmptyBox(node) { return }
    guard Runtime.shared.droppedBarItemsReported.insert(path).inserted else { return }
    Runtime.shared.host?.log("[toolbar] an item at \(path) has no button, picker or menu: it isn't shown")
}

/// Whether the first button in a subtree (the node `firstTapAction` finds)
/// is disabled.
func firstButtonDisabled(_ node: RenderNode) -> Bool {
    if node.tapAction != nil { return node.buttonDisabled }
    for child in node.children {
        if firstTapAction(child) != nil { return firstButtonDisabled(child) }
    }
    return false
}

/// First Button role in a subtree.
func firstButtonRole(_ node: RenderNode) -> ButtonRole? {
    if let role = node.buttonRole { return role }
    for child in node.children {
        if let role = firstButtonRole(child) { return role }
    }
    return nil
}

/// Per item, "1" when disabled, "0" when not, newline-joined; "" when no
/// item is (the common case adds nothing to the tree).
func _disabledParam(_ items: [_BarItem]) -> String {
    items.contains(where: \.disabled) ? items.map { $0.disabled ? "1" : "0" }.joined(separator: "\n") : ""
}

func _segmentsParam(_ items: [_BarItem]) -> String {
    items.map { ($0.segments ?? []).joined(separator: "\u{1F}") }.joined(separator: "\n")
}

/// First host-view spec of `kind` in a subtree.
func firstHostView(_ node: RenderNode, kind: String) -> HostViewSpec? {
    if case .hostView(let spec) = node.kind, spec.kind == kind { return spec }
    for child in node.children {
        if let spec = firstHostView(child, kind: kind) { return spec }
    }
    return nil
}

func _schemeParam() -> String {
    switch Runtime.shared.preferredColorScheme {
    case .light?: return "light"
    case .dark?: return "dark"
    default: return ""
    }
}

/// First `Image(systemName:)` in a subtree (a bar item's icon).
func firstSymbolName(_ node: RenderNode) -> String? {
    if let symbol = node.symbolName { return symbol }
    for child in node.children {
        if let symbol = firstSymbolName(child) { return symbol }
    }
    return nil
}

/// First `.accessibilityLabel` in a subtree (a bar item's icon-only button).
func firstAccessibilityIdentifier(_ node: RenderNode) -> String? {
    if let identifier = node.accessibilityIdentifier { return identifier }
    for child in node.children {
        if let identifier = firstAccessibilityIdentifier(child) { return identifier }
    }
    return nil
}

func firstAccessibilityLabel(_ node: RenderNode) -> String? {
    if let label = node.accessibilityLabel { return label }
    for child in node.children {
        if let label = firstAccessibilityLabel(child) { return label }
    }
    return nil
}

/// The first text in a subtree, skipping symbol glyphs (a Label's icon is
/// Whether a bar item's label is only words and symbols (what a bar can
/// draw as an item); anything else (a shape, an image, a background) is
/// the app's own view and is drawn as such.
func isPlainBarLabel(_ node: RenderNode) -> Bool {
    switch node.kind {
    case .text, .spacer, .stack: break
    case .box: if !node.background.isEmpty || !node.overlay.isEmpty || !node.mask.isEmpty { return false }
    case .image: if node.symbolName == nil { return false }
    default: return false
    }
    return node.children.allSatisfy(isPlainBarLabel)
}

/// A toolbar item's content: Labels in a toolbar are icon-only unless the
/// app set a label style (Apple's default on every platform).
@MainActor
func buildToolbarContent<V: View>(_ content: V, ctx: inout BuildContext) -> RenderNode {
    let pushed = Runtime.shared.labelStyleStack.isEmpty
    if pushed { Runtime.shared.labelStyleStack.append(.iconOnly) }
    defer { if pushed { Runtime.shared.labelStyleStack.removeLast() } }
    let within = Runtime.shared.buildingBarItems
    Runtime.shared.buildingBarItems = true
    defer { Runtime.shared.buildingBarItems = within }
    return buildNode(view: content, ctx: &ctx)
}

/// a text node too): a bar item's title is its words.
func firstText(_ node: RenderNode) -> String? {
    if case .text(let s) = node.kind, node.symbolName == nil { return s }
    for child in node.children {
        if let s = firstText(child) { return s }
    }
    return nil
}

/// The stand-in glyph of the first symbol in a subtree (an icon-only item's
/// title on hosts that show glyphs).
func symbolGlyphIn(_ node: RenderNode) -> String? {
    if case .text(let s) = node.kind, node.symbolName != nil { return s }
    for child in node.children {
        if let s = symbolGlyphIn(child) { return s }
    }
    return nil
}

/// First tap action in a subtree (a list cell's row action, e.g. a
/// NavigationLink), so a native list cell can fire it on tap.
func firstTapAction(_ node: RenderNode) -> (() -> Void)? {
    if let action = node.tapAction { return action }
    for child in node.children {
        if let action = firstTapAction(child) { return action }
    }
    return nil
}

/// First vertical scroll node in a subtree (where a large title is injected).
package func firstVerticalScroll(_ node: RenderNode) -> RenderNode? {
    firstVerticalScroll(node, stoppingAt: nil)
}

private func firstVerticalScroll(_ node: RenderNode, stoppingAt site: RenderNode?) -> RenderNode? {
    if node === site { return node }
    // A reader builds its content after the column has placed the title.
    // Neither a previous layout's child nor the child built by TreeEncoder
    // can own that title. TreeDecoder represents a reader as a reporting box.
    if case .geometryReader = node.kind { return nil }
    if case .box = node.kind, node.layoutReport != nil { return nil }

    if case .scroll(let axis) = node.kind, axis == .vertical {
        return node
    }
    for child in node.children {
        if let found = firstVerticalScroll(child, stoppingAt: site) {
            return found
        }
    }
    return nil
}


// The view conformances, in extensions: declared on the type itself they
// would make the whole type main-actor isolated (see `View`).
extension NavigationStack: View {}
extension NavigationView: View {}
extension _ColumnWidthView: View {}
extension NavigationSplitView: View {}
extension DrawnNavBar: View {}
extension DrawnSearchField: View {}
extension NavigationLink: View {}
extension _NavigationTitleView: View {}
extension _NavigationSubtitleView: View {}
extension _BottomSearchField: View {}
extension _BottomBarSearch: View {}
extension _BottomBarSpacer: View {}
extension _SafeAreaInsetView: View {}
extension _ToolbarView: View {}
extension _ToolbarTitleDisplayModeView: View {}
extension _BackButtonHiddenView: View {}
extension _ToolbarVisibilityView: View {}
extension _ToolbarBackgroundView: View {}
