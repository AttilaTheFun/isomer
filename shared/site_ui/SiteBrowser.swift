import Foundation
import SwiftUI

struct SiteBrowser<Guide: View, Example: View>: View {
    let site: SiteAddress
    let width: CGFloat
    let ink, accent: Color
    let modules: [SiteEntry]
    let guides, examples: [SiteEntry]
    let guide: (String, CGFloat) -> Guide
    let example: (String, CGFloat) -> Example
    let assets: String
    @Environment(\.colorScheme) private var scheme
    @State var reference: [Reference] = []
    @State var failed = false
    @State var limit = 60
    @State var query = ""
    @State var choice: String?
    /// The menu, opened or closed since the page opened.
    @State var expanded: Bool?

    private var showsMenu: Bool { expanded ?? site.menu }

    private var docs: Bool { site.page == .documentation }
    private var compact: Bool { width < 750 }
    private var current: SiteEntry? {
        docs ? modules.first { $0.id == site.section } : nil
    }
    private var module: String { current?.id ?? "" }
    private var selection: String {
        if let choice { return choice }
        if current != nil { return site.selection.removingPercentEncoding ?? site.selection }
        if !site.section.isEmpty { return site.section }
        return (docs ? guides : examples).first?.id ?? ""
    }
    private var permalink: String {
        if current != nil { return "documentation/" + module + "/#" + selection }
        return site.page.rawValue + "/" + selection + "/"
    }

    private var typeName: String { String(selection.prefix { $0 != "." }) }
    private var filter: String { query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }

    private func select(_ value: String) {
        choice = value
        expanded = false
    }

    private func title(_ label: String) -> some View {
        let size: CGFloat = compact ? 28 : 38
        return Text(label).font(.system(size: size, weight: .bold)).tracking(-size * 0.035)
            .accessibilityAddTraits(.isHeader).accessibilityHeading(.h1)
    }

    private func caption(_ label: String) -> some View {
        Text(label.uppercased()).font(.system(size: 12, weight: .bold)).tracking(1.2).accessibilityAddTraits(.isHeader)
            .foregroundColor(ink.opacity(0.7)).padding(.vertical, 8)
    }

    private func navigation(_ entry: SiteEntry) -> some View {
        let active = site.section == entry.id || (site.section.isEmpty && selection == entry.id)
        return Link(destination: site.url(site.page.rawValue + "/" + entry.id + "/")) {
            Text(entry.title).font(.system(size: 15, weight: active ? .semibold : .regular))
                .foregroundColor(active ? accent : ink).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: compact ? 44 : 37, alignment: .leading)
        }.buttonStyle(.plain)
    }

    // Offer line breaks at word boundaries without changing the symbol or its URL.
    private func wrapped(_ identifier: String) -> String {
        var label = ""
        for letter in identifier {
            if letter.isUppercase, label.last?.isLowercase == true { label += "\u{200B}" }
            label.append(letter)
        }
        return label
    }

    private func row(_ label: String, id: String) -> some View {
        let active = selection == id
        return Button { select(id) } label: {
            Text(wrapped(label)).font(.system(size: 15, weight: active ? .semibold : .regular))
                .foregroundColor(active ? accent : ink)
                .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: compact ? 44 : 37, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(accent.opacity(active ? 0.11 : 0)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var matches: [Reference] {
        let filter = self.filter
        if filter.isEmpty { return reference }
        return reference.filter { item in
            item.name.lowercased().contains(filter) ||
                item.members.contains { (item.name + "." + $0.name).lowercased().contains(filter) }
        }
    }

    private func symbolRows(_ type: Reference) -> some View {
        let filter = self.filter
        let members = type.members.filter {
            filter.isEmpty ? typeName == type.name : (type.name + "." + $0.name).lowercased().contains(filter)
        }
        return VStack(alignment: .leading, spacing: 1) {
            row(type.name, id: type.name)
            ForEach(Array(Set(members.map(\.baseName))).sorted(), id: \.self) { name in
                row(name, id: type.name + "." + name).padding(.leading, 16)
            }
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if docs {
                    if current != nil {
                        TextField("Find a type or member", text: $query)
                            .textFieldStyle(.roundedBorder).padding(.bottom, 14)
                    }
                    if current == nil || filter.isEmpty {
                        caption("Guides").padding(.leading, 10)
                        ForEach(guides, id: \.id) { navigation($0) }
                        caption("API reference").padding(.top, 16).padding(.leading, 10)
                        ForEach(modules, id: \.id) { navigation($0) }
                    }
                    if let current {
                        if filter.isEmpty { caption(current.title).padding(.top, 16).padding(.leading, 10) }
                        if reference.isEmpty {
                            Text(failed ? "Couldn’t load the reference." : "Loading symbols…").padding(.horizontal, 10)
                        } else {
                            let results = matches
                            if results.isEmpty { Text("No matching symbols").padding(.horizontal, 10) }
                            ForEach(Array(results.prefix(limit)), id: \.name) { symbolRows($0) }
                            if results.count > limit {
                                Button("Show more symbols") { limit += 60 }.padding(10)
                            }
                        }
                    }
                } else {
                    caption("Examples").padding(.leading, 10)
                    ForEach(examples, id: \.id) { navigation($0) }
                }
            }
            .font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 20)
        }
    }

    private func link(_ label: String, _ path: String) -> some View {
        Link(destination: site.url(path)) {
            Text(label).font(.system(size: 15, weight: .semibold)).foregroundColor(accent)
        }.buttonStyle(.plain)
    }

    private func declaration(_ symbol: Reference.Declaration) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let base = symbol.inheritedFrom { Text("Inherited from " + base).font(.system(size: 14)) }
            if symbol.module != module { Text("import " + symbol.module).font(.system(size: 14, design: .monospaced)) }
            SwiftHighlighter.text(symbol.signature, dark: scheme == .dark)
                .font(.system(size: 14, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(15).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.13)))
            if let comment = symbol.documentation { Text(comment).textSelection(.enabled) }
        }
    }

    private func member(_ item: Reference) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Button("← " + item.name) { select(item.name) }.buttonStyle(.plain).foregroundColor(accent)
            let entries = item.members.filter { item.name + "." + $0.baseName == selection }
            if let first = entries.first {
                title(first.baseName)
                caption(first.kind)
                ForEach(entries, id: \.signature) { declaration($0) }
            }
        }
    }

    private func symbol(_ item: Reference) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            title(item.name)
            caption(item.definition.module + " · " + item.definition.kind)
            declaration(item.definition)
            if let parent = item.parent {
                if reference.contains(where: { $0.name == parent }) {
                    Button("Inherits from " + parent + " →") { select(parent) }.buttonStyle(.plain).foregroundColor(accent)
                } else { Text("Inherits from " + parent) }
            }
            ForEach(item.sections, id: \.name) { section in
                if !section.name.isEmpty {
                    Text(item.name + "." + section.name).font(.system(size: 22, weight: .bold))
                        .accessibilityAddTraits(.isHeader).padding(.top, 18)
                }
                ForEach(section.kinds, id: \.self) { kind in
                    caption(kind).padding(.top, 10)
                    ForEach(section.members.filter { $0.kind == kind }, id: \.signature) { declaration($0) }
                }
            }
        }
    }

    private func article(_ width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if docs, current == nil, let section = guides.first(where: { $0.id == selection }) {
                    guide(section.id, width - 20)
                } else if let current, selection.isEmpty {
                    title(current.title)
                    Text(current.description)
                    if failed {
                        Text("Couldn’t load the reference.")
                    } else if !reference.isEmpty {
                        caption("Symbols")
                        ForEach(Array(reference.prefix(24)), id: \.name) { item in
                            Button(item.name) { select(item.name) }.buttonStyle(.plain).foregroundColor(accent)
                        }
                        if reference.count > 24 {
                            Text(compact ? "Use Browse to search all symbols." : "Search all symbols in the sidebar.")
                        }
                    }
                } else if docs, let item = reference.first(where: { $0.name == typeName }) {
                    if item.name == selection { symbol(item) }
                    else if item.members.contains(where: { item.name + "." + $0.baseName == selection }) {
                        member(item)
                    } else { Text("Unknown member of " + item.name) }
                } else if !docs, let entry = examples.first(where: { $0.id == selection }) {
                    example(entry.id, width - 20)
                } else if current != nil && reference.isEmpty {
                    Text(failed ? "Couldn’t load the API reference." : "Loading symbols…")
                } else {
                    Text("Page unavailable. Choose another entry from the menu.")
                }
                if !selection.isEmpty { link("Permalink ↗", permalink) }
            }
            .font(.system(size: 17)).lineSpacing(5)
            .frame(width: width - 20, alignment: .leading)
            .padding(.top, compact ? 15 : 30).padding(.bottom, 45)
            // Leave space for a desktop scrollbar on either side of the centered content.
            .padding(.horizontal, 5)
        }.id(permalink)
    }

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 0) {
                    // A page of its own until the app runs, which then opens it here.
                    Link(destination: site.url(site.page.rawValue + (showsMenu ? "/" : "/browse/"))) {
                        HStack {
                            Text(docs ? "Guides & symbols" : "Examples")
                            Spacer()
                            Text(showsMenu ? "Close −" : "Browse +")
                        }.foregroundColor(accent).font(.system(size: 15, weight: .semibold))
                            .frame(height: 46).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .environment(\.openURL, OpenURLAction { _ in
                            expanded = !showsMenu
                            return .handled
                        })
                    if showsMenu { sidebar } else { article(width) }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    sidebar.frame(width: 234).padding(.trailing, 20)
                    Rectangle().fill(ink.opacity(0.16)).frame(width: 1)
                    article(width - 289).padding(.leading, 34)
                }
            }
        }.onChange(of: query) { _, _ in
            limit = 60
        }.task(id: module) {
            guard docs, !module.isEmpty else { return }
            reference = []
            failed = false
            limit = 60
            do {
                let url = site.url(assets + module + ".json?v=" + site.version)
                let (data, _) = try await URLSession.shared.data(from: url)
                try Task.checkCancellation()
                reference = try JSONDecoder().decode([Reference].self, from: data)
                failed = reference.isEmpty
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
