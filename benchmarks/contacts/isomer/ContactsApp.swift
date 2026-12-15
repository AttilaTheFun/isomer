// The contacts app, Isomer's: 1000 contacts from the canned database, in a
// list with a search field that filters it and suggests up to five names as
// you type; a row opens the contact's details. The same in every
// framework's app (benchmarks/README.md); it tells the bench host when its
// first content is up, when a search's results are, and when a screen
// opened or closed is.

import Foundation
import SwiftSQL
import SwiftUI

@main
struct ContactsApp: App {
    init() { installPlatformBenchSignals() }

    var body: some Scene {
        WindowGroup { ContactsList(store: ContactsStore.shared) }
    }
}

struct Contact: Identifiable, Hashable {
    let id: Int
    let name: String
    let company: String
}

struct ContactDetail {
    let name: String
    let phone: String
    let email: String
    let company: String
    let city: String
}

/// The canned database, copied from the app's resources into Application
/// Support on first launch (SQLite opens a file) and opened read-only.
final class ContactsStore: @unchecked Sendable {
    static let shared = ContactsStore()

    private let database: Database?

    private init() {
        let folder = URL.applicationSupportDirectory
        let file = folder.appendingPathComponent("contacts.sqlite")
        if !FileManager.default.fileExists(atPath: file.path),
           let bundled = Bundle.main.url(forResource: "contacts", withExtension: "sqlite"),
           let data = try? Data(contentsOf: bundled) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file)
        }
        database = try? Database(path: file.path, options: [.readOnly])
    }

    /// Every contact whose first, last or full name starts with `prefix`,
    /// by last then first name (all of them for "").
    func contacts(matching prefix: String) -> [Contact] {
        let sql = """
            SELECT id, full_name, company FROM contacts
            WHERE ?1 = '' OR first_name LIKE ?1 || '%' OR last_name LIKE ?1 || '%' OR full_name LIKE ?1 || '%'
            ORDER BY last_name COLLATE NOCASE, first_name COLLATE NOCASE
            """
        return (try? database?.withConnection { connection in
            try connection.query(sql, prefix) { row in
                Contact(id: row.int(0), name: row.text(1) ?? "", company: row.text(2) ?? "")
            }
        }) ?? []
    }

    /// Up to five full names starting with `prefix`: the autocomplete.
    func suggestions(for prefix: String) -> [String] {
        guard !prefix.isEmpty else { return [] }
        let sql = """
            SELECT DISTINCT full_name FROM contacts WHERE full_name LIKE ?1 || '%'
            ORDER BY full_name COLLATE NOCASE LIMIT 5
            """
        return (try? database?.withConnection { connection in
            try connection.query(sql, prefix) { row in row.text(0) ?? "" }
        }) ?? []
    }

    func detail(_ id: Int) -> ContactDetail? {
        let sql = "SELECT full_name, phone, email, company, city FROM contacts WHERE id = ?1"
        return (try? database?.withConnection { connection in
            try connection.query(sql, id) { row in
                ContactDetail(
                    name: row.text(0) ?? "", phone: row.text(1) ?? "", email: row.text(2) ?? "",
                    company: row.text(3) ?? "", city: row.text(4) ?? "")
            }
        })?.first
    }
}

struct ContactsList: View {
    let store: ContactsStore
    @State private var query = ""
    @State private var results: [Contact] = []
    @State private var suggestions: [String] = []
    @State private var path: [Int] = []
    @State private var loaded = false

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                TextField("Search", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("search")
                ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
                    Button(suggestion) { query = suggestion }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 6)
                        .accessibilityIdentifier("suggestion-\(index)")
                }
                List(results) { contact in
                    NavigationLink(value: contact.id) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(contact.name).font(.system(size: 17, weight: .semibold))
                            Text(contact.company).font(.system(size: 14)).foregroundColor(.gray)
                        }
                    }
                    .accessibilityIdentifier("row-\(contact.id)")
                }
                .listStyle(.plain)
                .accessibilityIdentifier("list")
            }
            .navigationTitle("Contacts")
            .navigationDestination(for: Int.self) { id in
                ContactDetailView(detail: store.detail(id))
            }
            .onAppear {
                if !loaded {
                    loaded = true
                    results = store.contacts(matching: "")
                    Bench.contentReady()
                } else {
                    Bench.changed("back")
                }
            }
            .onChange(of: query) { _, _ in
                Bench.begin("search")
                results = store.contacts(matching: query)
                suggestions = query == suggestions.first ? [] : store.suggestions(for: query)
                Bench.changed("search")
            }
        }
    }
}

struct ContactDetailView: View {
    let detail: ContactDetail?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(detail?.name ?? "").font(.system(size: 28, weight: .bold)).accessibilityIdentifier("detail-name")
            Text(detail?.phone ?? "")
            Text(detail?.email ?? "")
            Text(detail?.company ?? "").foregroundColor(.gray)
            Text(detail?.city ?? "").foregroundColor(.gray)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .onAppear { Bench.changed("open") }
    }
}
