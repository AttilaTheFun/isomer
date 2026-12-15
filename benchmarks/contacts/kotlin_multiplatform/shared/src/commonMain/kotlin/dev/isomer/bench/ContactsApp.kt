// The contacts app, Kotlin Multiplatform's (Compose Multiplatform): 1000
// contacts from the canned database, in a list with a search field that
// filters it and suggests up to five names as you type; a row opens the
// contact's details. The same in every framework's app
// (benchmarks/README.md); it tells the native bench host when its first
// content is up, when a search's results are, and when a screen opened or
// closed is.

package dev.isomer.bench

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController

@Composable
fun ContactsApp(store: ContactsStore, bench: Bench) {
    MaterialTheme {
        val navigation = rememberNavController()
        // How many times the list has been shown: after the first, it
        // showing again is a contact closed.
        var listShown by remember { mutableIntStateOf(0) }
        NavHost(navigation, startDestination = "list") {
            composable("list") {
                ContactsList(store, bench, navigation)
                LaunchedEffect(Unit) {
                    if (listShown == 0) bench.contentReady() else bench.changed("back")
                    listShown += 1
                }
            }
            composable("detail/{id}") { entry ->
                val id = entry.savedStateHandle.get<String>("id")?.toLong() ?: 0L
                val card = remember(id) { store.detail(id) }
                ContactDetail(card, navigation)
                LaunchedEffect(Unit) { bench.changed("open") }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ContactsList(store: ContactsStore, bench: Bench, navigation: NavHostController) {
    var query by remember { mutableStateOf("") }
    var results by remember { mutableStateOf(store.contacts("")) }
    var suggestions by remember { mutableStateOf(emptyList<String>()) }

    fun search(text: String) {
        if (text == query) return
        bench.begin("search")
        query = text
        results = store.contacts(text)
        suggestions = if (suggestions.firstOrNull() == text) emptyList() else store.suggestions(text)
        bench.changed("search")
    }

    Scaffold(topBar = { TopAppBar(title = { Text("Contacts") }) }) { padding ->
        Column(Modifier.padding(padding).fillMaxSize()) {
            OutlinedTextField(
                value = query,
                onValueChange = ::search,
                placeholder = { Text("Search") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).testTag("search"),
            )
            suggestions.forEachIndexed { index, name ->
                Text(
                    name,
                    Modifier.fillMaxWidth().clickable { search(name) }
                        .padding(horizontal = 20.dp, vertical = 6.dp).testTag("suggestion-$index"),
                )
            }
            LazyColumn(Modifier.fillMaxSize().testTag("list")) {
                items(results, key = { it.id }) { contact ->
                    Column(
                        Modifier.fillMaxWidth().clickable { navigation.navigate("detail/${contact.id}") }
                            .padding(horizontal = 16.dp, vertical = 10.dp).testTag("row-${contact.id}"),
                    ) {
                        Text(contact.name, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                        Text(contact.company, fontSize = 14.sp, color = Color.Gray)
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ContactDetail(card: Card, navigation: NavHostController) {
    Scaffold(
        topBar = {
            TopAppBar(title = {}, navigationIcon = { TextButton(onClick = { navigation.popBackStack() }) { Text("Back") } })
        },
    ) { padding ->
        Column(Modifier.padding(padding).padding(20.dp)) {
            Text(card.name, fontSize = 28.sp, fontWeight = FontWeight.Bold, modifier = Modifier.testTag("detail-name"))
            Spacer(Modifier.height(12.dp))
            Text(card.phone)
            Text(card.email)
            Text(card.company, color = Color.Gray)
            Text(card.city, color = Color.Gray)
        }
    }
}
