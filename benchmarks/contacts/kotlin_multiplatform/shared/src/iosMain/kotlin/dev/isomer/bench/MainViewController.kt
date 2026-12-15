// The shared app as the iPhone app's root view controller (iosApp/iOSApp.swift
// gives it the bench host and the bundled database's path).

package dev.isomer.bench

import androidx.compose.runtime.remember
import androidx.compose.ui.window.ComposeUIViewController
import platform.UIKit.UIViewController

@Suppress("FunctionName", "unused")
fun MainViewController(bench: Bench, databasePath: String): UIViewController =
    ComposeUIViewController { ContactsApp(remember { ContactsStore.open(databasePath) }, bench) }
