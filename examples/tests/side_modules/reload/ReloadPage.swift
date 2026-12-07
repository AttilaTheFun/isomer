// A page built twice, as two versions of one side module (a hot reload's
// old and new): the same module, type and protocol names, only greet()'s
// answer differs (RELOAD_V2). Each version reports, as its one line of
// text, what the Swift runtime gives it for its own type when the other is
// loaded too: a lookup by mangled name, a cast to its protocol, a cast to
// SwiftUI's View, and the type's printed name.
import SwiftUI

protocol ReloadGreeting {
    func greet() -> String
}

struct ReloadPage: View, ReloadGreeting {
    func greet() -> String {
        #if RELOAD_V2
        "v2"
        #else
        "v1"
        #endif
    }

    var body: some View { Text(reloadReport()) }
}

@main
struct ReloadApp: App {
    var body: some Scene { WindowGroup { ReloadPage() } }
}

func reloadReport() -> String {
    let mine = ReloadPage.self
    let name = _mangledTypeName(mine) ?? "?"
    let byName: Any.Type? = name == "?" ? nil : _typeByName(name)
    let nameFindsMine = byName.map { ObjectIdentifier($0) == ObjectIdentifier(mine) } ?? false
    let greeting = (ReloadPage() as Any as? ReloadGreeting)?.greet() ?? "none"
    let isView = (ReloadPage() as Any) is any View
    return "report \(ReloadPage().greet()) name-finds-mine:\(nameFindsMine) cast:\(greeting) view:\(isView) printed:\(String(describing: mine)) end"
}
