// The shared app as the iPhone app's root view controller (iosApp/iOSApp.swift
// gives it the bench host).

package dev.isomer.bench

import androidx.compose.ui.window.ComposeUIViewController
import platform.UIKit.UIViewController

@Suppress("FunctionName", "unused")
fun MainViewController(bench: Bench): UIViewController = ComposeUIViewController { TapCounterApp(bench) }
