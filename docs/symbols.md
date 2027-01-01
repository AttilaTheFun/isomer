# SF Symbols off Apple's platforms

`Image(systemName:)` takes SF Symbols' names on every platform. On Apple's
the system draws them. The web, Android, Linux and Windows draw them from one
table of outlines, made from [Lucide](https://lucide.dev)'s icons by
`tools/symbols/generate.py`, which also says how to add a name. A name that
isn't in it shows a character that stands for it, or the mark of a missing
one (�): use an image of your own for those.

Lucide has no drawing for some names, so a near one stands in. These are the
ones that say something else, or less, than Apple's:

| Name | Drawn as |
| --- | --- |
| `hand.draw` | the pointing hand of `hand.tap` |
| `hand.raised`, `hand.wave` | the same open hand |
| `figure.walk`, `figure.run` | footprints |
| `figure.snowboarding` | a snowflake |
| `person.3`, `person.2.wave.2` | the two people of `person.2` |
| `person.crop.circle.badge.questionmark` | the person in a circle, without its badge |
| `externaldrive.badge.exclamationmark` | the drive, without its badge |
| `keyboard.chevron.compact.down` | the keyboard, without its arrow |
| `wifi.exclamationmark` | `wifi.slash` |
| `globe.americas`, `globe.europe.africa`, `globe.asia.australia` | the plain globe |
| `safari` | a compass |
| `swift` | a bird |
| `screwdriver` | a wrench |
| `tuningfork` | a waveform |
| `personalhotspot` | a link |
| `capsule` | a rectangle |
| `cloud.bolt.rain` | `cloud.bolt` |
| `tag.circle`, `line.3.horizontal.decrease.circle` | without the circle |
| `backward`, `forward` | `backward.end`, `forward.end` |
| `gauge.with.dots.needle.33percent`, `gauge.with.dots.needle.50percent` | the same gauge |
