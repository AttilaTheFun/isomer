# What Isomer implements of Apple's frameworks

On Apple platforms an Isomer app uses Apple's frameworks. Elsewhere `import SwiftUI`, `Foundation`, `CoreGraphics`, `Metal`, `CoreTransferable`, `UniformTypeIdentifiers`, `PhotosUI`, `ImageIO`, `Combine`, `Observation` and `Synchronization` are Isomer's (or, for Observation and Synchronization, the Swift toolchain's own), with Apple's names and as much of Apple's interface as can be written in Swift. Each page says what is implemented, what is not, why, and whether it is planned, and lists what the module has that Apple's does not: declarations, other signatures or conformances. Each interface is meant to be a strict subset of Apple's: superset.md counts what is still beyond it, module by module, and `tools/parity/parity.py --check --strict` fails while there is any but ImageIO's, a known gap.

Against Apple's iOS 27.2 SDK. Regenerate with `tools/parity/parity.py`.

missing/<Module>.md lists each module's missing declarations one by one, with Apple's signatures, by area and type (and the conformances, Sendable and overloads its types lack): what to choose the next work from. [superset.md](superset.md) is the other direction: what Isomer has beyond Apple's interfaces, checked or not, and what its own modules add.

| Module | Counted | Implemented | Excluded | Not yet | Unclassified | Missing, listed |
|---|---|---|---|---|---|---|
| [CoreGraphics](CoreGraphics.md) | 1357 | 425 (31%) | 627 | 303 | 2 | [missing/CoreGraphics.md](missing/CoreGraphics.md) |
| [Foundation](Foundation.md) | 12079 | 5228 (43%) | 3553 | 3298 | 0 | [missing/Foundation.md](missing/Foundation.md) |
| [SwiftUI](SwiftUI.md) | 7939 | 2450 (31%) | 511 | 4978 | 0 | [missing/SwiftUI.md](missing/SwiftUI.md) |
| [Metal](Metal.md) | 3580 | 939 (26%) | 1152 | 1488 | 1 | [missing/Metal.md](missing/Metal.md) |
| [CoreTransferable](CoreTransferable.md) | 83 | 41 (49%) | 2 | 40 | 0 | [missing/CoreTransferable.md](missing/CoreTransferable.md) |
| [Combine](Combine.md) | 1249 | 1249 (100%) | 0 | 0 | 0 | none |
| [UniformTypeIdentifiers](UniformTypeIdentifiers.md) | 229 | 33 (14%) | 8 | 188 | 0 | [missing/UniformTypeIdentifiers.md](missing/UniformTypeIdentifiers.md) |
| [MapKit](MapKit.md) | 935 | 10 (1%) | 0 | 0 | 925 | [missing/MapKit.md](missing/MapKit.md) |
| [_MapKit_SwiftUI](_MapKit_SwiftUI.md) | 288 | 36 (12%) | 0 | 0 | 252 | [missing/_MapKit_SwiftUI.md](missing/_MapKit_SwiftUI.md) |
| [PhotosUI](PhotosUI.md) | 246 | 26 (11%) | 126 | 94 | 0 | [missing/PhotosUI.md](missing/PhotosUI.md) |
| [ImageIO](ImageIO.md) | 869 | 15 (2%) | 0 | 854 | 0 | [missing/ImageIO.md](missing/ImageIO.md) |
| [Observation](Observation.md) | 60 | 55 (92%) | 0 | 5 | 0 | [missing/Observation.md](missing/Observation.md) |
| [Synchronization](Synchronization.md) | 325 | 316 (97%) | 0 | 9 | 0 | [missing/Synchronization.md](missing/Synchronization.md) |
