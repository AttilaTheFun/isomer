// The Valdi apps' native module on Android (src/BenchNative.d.ts): the
// canned database's queries, the same SQL as every framework's contacts app
// (benchmarks/README.md), on Android's own SQLite, and the bench host's
// calls.

package dev.isomer.bench.valdi

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import com.snap.valdi.modules.RegisterValdiModule
import dev.isomer.bench.BenchHost
import java.io.File

/** The canned database, copied out of the app's assets once and opened read-only. */
object BenchDatabase {
    var context: Context? = null

    val database: SQLiteDatabase by lazy {
        val context = context ?: error("BenchInit has not run")
        val file = context.getDatabasePath("contacts.sqlite")
        if (!file.exists()) {
            file.parentFile?.mkdirs()
            val name = context.assets.list("")?.firstOrNull { it == "contacts.sqlite" } ?: "data/contacts.sqlite"
            context.assets.open(name).use { input -> File(file.path).outputStream().use { input.copyTo(it) } }
        }
        SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY)
    }
}

@RegisterValdiModule
class BenchNativeModuleFactoryImpl : BenchNativeModuleFactory() {
    override fun onLoadModule(): BenchNativeModule = object : BenchNativeModule {
        override fun contacts(prefix: String): List<ContactRow> {
            val rows = mutableListOf<ContactRow>()
            BenchDatabase.database.rawQuery(
                """SELECT id, full_name AS name, company FROM contacts
                   WHERE ?1 = '' OR first_name LIKE ?1 || '%' OR last_name LIKE ?1 || '%' OR full_name LIKE ?1 || '%'
                   ORDER BY last_name COLLATE NOCASE, first_name COLLATE NOCASE""",
                arrayOf(prefix),
            ).use { cursor ->
                while (cursor.moveToNext()) {
                    rows += ContactRow(cursor.getLong(0).toDouble(), cursor.getString(1), cursor.getString(2))
                }
            }
            return rows
        }

        override fun suggestions(prefix: String): List<String> {
            if (prefix.isEmpty()) return emptyList()
            val names = mutableListOf<String>()
            BenchDatabase.database.rawQuery(
                """SELECT DISTINCT full_name FROM contacts WHERE full_name LIKE ?1 || '%'
                   ORDER BY full_name COLLATE NOCASE LIMIT 5""",
                arrayOf(prefix),
            ).use { cursor -> while (cursor.moveToNext()) names += cursor.getString(0) }
            return names
        }

        override fun detail(id: Double): ContactCard =
            BenchDatabase.database.rawQuery(
                "SELECT full_name, phone, email, company, city FROM contacts WHERE id = ?1",
                arrayOf(id.toLong().toString()),
            ).use { cursor ->
                cursor.moveToFirst()
                ContactCard(cursor.getString(0), cursor.getString(1), cursor.getString(2), cursor.getString(3), cursor.getString(4))
            }

        override fun contentReady() = BenchHost.contentReady()

        override fun begin(kind: String) = BenchHost.begin(kind)

        override fun changed(kind: String) = BenchHost.changed(kind)
    }
}
