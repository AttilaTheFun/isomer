// The contacts app's Android activity: the bench host watches its input, the
// canned database is copied from the APK's assets once (as the other
// frameworks' apps do), and the shared app shows.

package dev.isomer.bench.contacts.kotlinmultiplatform

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import dev.isomer.bench.Bench
import dev.isomer.bench.BenchHost
import dev.isomer.bench.ContactsApp
import dev.isomer.bench.ContactsStore

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        BenchHost.install(this)
        val database = getDatabasePath("contacts.sqlite")
        if (!database.exists()) {
            database.parentFile?.mkdirs()
            assets.open("contacts.sqlite").use { input -> database.outputStream().use { input.copyTo(it) } }
        }
        val store = ContactsStore.open(database.path)
        setContent { ContactsApp(store, AndroidBench) }
    }
}

/** The shared app's calls, to the bench host. */
object AndroidBench : Bench {
    override fun contentReady() = BenchHost.contentReady()
    override fun begin(kind: String) = BenchHost.begin(kind)
    override fun changed(kind: String) = BenchHost.changed(kind)
}
