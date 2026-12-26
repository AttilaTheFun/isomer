import Foundation
import Isomer
import SwiftUI

struct QuickStart: View {
    let site: SiteAddress

    private func step(_ number: Int, _ title: String) -> some View {
        Heading("\(number). " + title).padding(.top, 18)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Heading("Quick Start", .page)
            Paragraph("An Isomer app is an ordinary SwiftUI app. Bazel builds it for each platform.")

            step(1, "Try it in your browser")
            Paragraph("The Playground is an editor for Swift apps built on Isomer. It compiles and runs what you write, "
                + "in the page, with nothing to install.")
            Onward("Open the Playground", Site.playground)

            step(2, "Run the examples")
            Paragraph("Install Bazelisk. For the iPhone and the Mac you also need a Mac with Xcode. Everything else, "
                + "the Swift toolchains and Android’s SDK included, is downloaded by the first build: several GB.")
            Code("""
                git clone https://github.com/AttilaTheFun/isomer.git
                cd isomer/examples
                bazel run //isomer/web/storybook_web_application
                bazel run //isomer/android/storybook_android_application
                bazel run //isomer/apple/storybook_ios_application
                """, plain: true)
            Paragraph("The browser opens by itself, and so do the emulator and the simulator.")

            step(3, "Write an app")
            Code("""
                import SwiftUI

                @main
                struct CounterApp: App {
                    var body: some Scene {
                        WindowGroup { Counter() }
                    }
                }

                struct Counter: View {
                    @State private var count = 0

                    var body: some View {
                        VStack(spacing: 16) {
                            Text("\\(count)").font(.largeTitle)
                            Button("Add one") { count += 1 }
                        }
                    }
                }
                """)
            Paragraph("One target names the platforms. Each gets an app of its own: counter_ios, counter_macos, "
                + "counter_android and counter_web.")
            Code("""
                load("@rules_swift//swift:swift.bzl", "swift_library")
                load("@isomer//tools/application:defs.bzl", "WEB", "isomer_application")
                load("@isomer_android//:defs.bzl", "ANDROID")
                load("@isomer_apple//:defs.bzl", "IOS", "MACOS")

                swift_library(
                    name = "counter_lib",
                    srcs = ["Counter.swift"],
                    alwayslink = True,
                    copts = ["-parse-as-library"],
                    module_name = "Counter",
                    tags = ["manual"],
                    deps = ["@isomer//:swift_ui"],
                )

                isomer_application(
                    name = "counter",
                    bundle_id = "com.example.Counter",
                    display_name = "Counter",
                    package = "com.example.counter",
                    platforms = [IOS, MACOS, ANDROID, WEB],
                    swift_library = ":counter_lib",
                )
                """)

            step(4, "Add Isomer to a project")
            Paragraph("Isomer’s releases are in a Bazel registry of its own. List it first in .bazelrc:")
            Code("""
                common --registry=https://raw.githubusercontent.com/AttilaTheFun/bazel_registry/main
                common --registry=https://bcr.bazel.build
                """, plain: true)
            Paragraph("Then depend on Isomer in MODULE.bazel, with the module of each platform you build for:")
            Code("""
                bazel_dep(name = "isomer", version = "\(site.version)")
                bazel_dep(name = "isomer_android", version = "\(site.version)")
                bazel_dep(name = "isomer_apple", version = "\(site.version)")
                """)
            Paragraph("A project also lists Isomer in its Package.swift and registers the Swift SDKs of its platforms. "
                + "The README has those lines.")
            Onward("Everything a project needs", Site.repository + "#consuming-isomer")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
