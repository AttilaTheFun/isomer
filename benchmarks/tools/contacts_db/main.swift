// Writes the contacts benchmark's canned SQLite database: 1000 contacts made
// from fixed name lists by a seeded generator, so every run writes the same
// rows (and the file is checked in). Every framework's contacts app opens
// this one file read-only: the list is `contacts` by last then first name,
// and search and autocomplete are prefix matches on `first_name`,
// `last_name` and `full_name` through their indexes.

import CSwiftSQL
import Foundation
import SwiftSQL

/// A 64-bit linear congruential generator (Knuth's MMIX constants): the
/// same numbers on every platform and Swift version, unlike the standard
/// library's generators.
struct Seeded {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 11
    }

    mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
}

let firstNames = [
    "Aaron", "Abigail", "Adam", "Adrian", "Aiden", "Alexander", "Alice", "Amelia", "Ana", "Andrew",
    "Anna", "Anthony", "Aria", "Ava", "Benjamin", "Brandon", "Brooklyn", "Caleb", "Camila", "Carlos",
    "Charlotte", "Chloe", "Christopher", "Claire", "Daniel", "David", "Dylan", "Eleanor", "Elena", "Eli",
    "Elijah", "Ella", "Emily", "Emma", "Ethan", "Evelyn", "Gabriel", "Grace", "Hannah", "Harper",
    "Henry", "Isaac", "Isabella", "Jack", "Jacob", "James", "Jayden", "John", "Jonathan", "Joseph",
    "Joshua", "Julia", "Julian", "Leah", "Leo", "Liam", "Lily", "Logan", "Lucas", "Luke",
    "Madison", "Maria", "Mason", "Matthew", "Maya", "Mia", "Michael", "Mila", "Natalie", "Nathan",
    "Noah", "Nora", "Oliver", "Olivia", "Owen", "Penelope", "Riley", "Ryan", "Samuel", "Sarah",
    "Scarlett", "Sebastian", "Sofia", "Sophia", "Stella", "Thomas", "Victoria", "Violet", "William", "Wyatt",
    "Xavier", "Yara", "Zachary", "Zoe", "Hugo", "Ines", "Kenji", "Lena", "Mateo", "Priya",
]

let lastNames = [
    "Adams", "Alvarez", "Anderson", "Bailey", "Baker", "Bennett", "Brooks", "Brown", "Bryant", "Campbell",
    "Carter", "Castillo", "Chen", "Clark", "Collins", "Cook", "Cooper", "Cruz", "Davis", "Diaz",
    "Edwards", "Evans", "Fischer", "Flores", "Foster", "Garcia", "Gomez", "Gonzalez", "Gray", "Green",
    "Gupta", "Hall", "Harris", "Hayes", "Hernandez", "Hill", "Howard", "Hughes", "Ito", "Jackson",
    "James", "Jenkins", "Johnson", "Jones", "Kelly", "Khan", "Kim", "King", "Kowalski", "Lee",
    "Lewis", "Lopez", "Martin", "Martinez", "Meyer", "Miller", "Mitchell", "Moore", "Morales", "Morgan",
    "Morris", "Murphy", "Nakamura", "Nelson", "Nguyen", "Novak", "Ortiz", "Parker", "Patel", "Perez",
    "Peterson", "Phillips", "Powell", "Price", "Ramirez", "Reed", "Reyes", "Richardson", "Rivera", "Roberts",
    "Robinson", "Rodriguez", "Rogers", "Ross", "Russell", "Sanchez", "Sanders", "Schmidt", "Scott", "Silva",
    "Singh", "Smith", "Stewart", "Sullivan", "Tanaka", "Taylor", "Thomas", "Torres", "Walker", "Wright",
]

let companies = [
    "Acme", "Bluefin", "Cobalt Labs", "Driftwood", "Evergreen", "Fieldstone", "Granite", "Harbor", "Ironwood", "Juniper",
    "Keystone", "Lighthouse", "Meridian", "Northwind", "Orchard", "Pinecrest", "Quarry", "Redwood", "Summit", "Tidewater",
]

let cities = [
    "Amsterdam", "Austin", "Berlin", "Boston", "Chicago", "Denver", "Dublin", "Lisbon", "London", "Madrid",
    "Melbourne", "Montreal", "Oslo", "Paris", "Portland", "Seattle", "Seoul", "Tokyo", "Toronto", "Vienna",
]

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: contacts_db <out.sqlite>\n".utf8))
    exit(2)
}
let path = arguments[1]
try? FileManager.default.removeItem(atPath: path)

do {
    let database = try Database(path: path)
    try database.withConnection { connection in
        try connection.execute("""
            PRAGMA journal_mode = DELETE;
            PRAGMA page_size = 4096;
            CREATE TABLE contacts (
                id INTEGER PRIMARY KEY,
                first_name TEXT NOT NULL,
                last_name TEXT NOT NULL,
                full_name TEXT NOT NULL,
                phone TEXT NOT NULL,
                email TEXT NOT NULL,
                company TEXT NOT NULL,
                city TEXT NOT NULL
            );
            """)
        var random = Seeded(state: 2026)
        try connection.transaction { connection in
            for id in 1...1000 {
                let first = random.pick(firstNames)
                let last = random.pick(lastNames)
                let company = random.pick(companies)
                let phone = String(format: "+1 555-%03d-%04d", Int(random.next() % 1000), Int(random.next() % 10000))
                let domain = company.lowercased().replacingOccurrences(of: " ", with: "") + ".example"
                let email = "\(first.lowercased()).\(last.lowercased())\(id)@\(domain)"
                _ = try connection.run(
                    "INSERT INTO contacts VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    id, first, last, "\(first) \(last)", phone, email, company, random.pick(cities))
            }
        }
        try connection.execute("""
            CREATE INDEX contacts_by_name ON contacts (last_name COLLATE NOCASE, first_name COLLATE NOCASE);
            CREATE INDEX contacts_by_first ON contacts (first_name COLLATE NOCASE);
            CREATE INDEX contacts_by_full ON contacts (full_name COLLATE NOCASE);
            VACUUM;
            """)
    }
    database.close()
    print("wrote 1000 contacts to \(path)")
} catch {
    FileHandle.standardError.write(Data("contacts_db: \(error)\n".utf8))
    exit(1)
}
