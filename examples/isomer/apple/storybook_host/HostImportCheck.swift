import Storybook
import SwiftUI

#if ISOMER_SWIFTUI
#error("The compiled feature exported its SwiftUI condition to the native host")
#endif

// A view compiled against the native catalog must satisfy Apple's View.
struct HostImportCheck: View {
    var body: some View { StorybookView() }
}
