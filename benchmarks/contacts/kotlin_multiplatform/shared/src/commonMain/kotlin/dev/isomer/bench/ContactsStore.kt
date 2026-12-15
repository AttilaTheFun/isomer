// The canned database (benchmarks/contacts/data/contacts.sqlite), opened
// read-only through androidx.sqlite's bundled SQLite: the same SQL as every
// framework's contacts app.

package dev.isomer.bench

import androidx.sqlite.SQLiteConnection
import androidx.sqlite.SQLiteStatement
import androidx.sqlite.driver.bundled.BundledSQLiteDriver
import androidx.sqlite.driver.bundled.SQLITE_OPEN_READONLY

class Contact(val id: Long, val name: String, val company: String)

class Card(val name: String, val phone: String, val email: String, val company: String, val city: String)

class ContactsStore(private val connection: SQLiteConnection) {
    /** Every contact whose first, last or full name starts with `prefix`, by last then first name. */
    fun contacts(prefix: String): List<Contact> = query(
        """SELECT id, full_name, company FROM contacts
           WHERE ?1 = '' OR first_name LIKE ?1 || '%' OR last_name LIKE ?1 || '%' OR full_name LIKE ?1 || '%'
           ORDER BY last_name COLLATE NOCASE, first_name COLLATE NOCASE""",
        prefix,
    ) { Contact(it.getLong(0), it.getText(1), it.getText(2)) }

    /** Up to five full names starting with `prefix`: the autocomplete. */
    fun suggestions(prefix: String): List<String> =
        if (prefix.isEmpty()) emptyList()
        else query(
            """SELECT DISTINCT full_name FROM contacts WHERE full_name LIKE ?1 || '%'
               ORDER BY full_name COLLATE NOCASE LIMIT 5""",
            prefix,
        ) { it.getText(0) }

    fun detail(id: Long): Card = query(
        "SELECT full_name, phone, email, company, city FROM contacts WHERE id = ?1",
        id.toString(),
    ) { Card(it.getText(0), it.getText(1), it.getText(2), it.getText(3), it.getText(4)) }.first()

    private fun <T> query(sql: String, argument: String, row: (SQLiteStatement) -> T): List<T> =
        connection.prepare(sql).use { statement ->
            statement.bindText(1, argument)
            buildList { while (statement.step()) add(row(statement)) }
        }

    companion object {
        fun open(path: String) = ContactsStore(BundledSQLiteDriver().open(path, SQLITE_OPEN_READONLY))
    }
}
