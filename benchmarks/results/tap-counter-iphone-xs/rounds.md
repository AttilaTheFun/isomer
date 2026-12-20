iPhone XS, iOS 18.7.10 (22H374), 375.0 × 812.0 pt at 3.0×

| Pair | Round | App | Start (UTC) | Startup (ms) | Latency (ms) | CPU (ms) | Idle (ms/s) |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: |
| swiftui | a1 | isomer | 2026-12-20T10:29:43Z | 205.61 | 26.76 | 36.85 | 22.84 |
| swiftui | b1 | metalrenderer | 2026-12-20T10:31:27Z | 244.11 | 25.76 | 17.51 | 22.05 |
| swiftui | b2 | metalrenderer | 2026-12-20T10:33:20Z | 219.83 | 23.72 | 17.88 | 21.60 |
| swiftui | a2 | isomer | 2026-12-20T10:34:30Z | 207.22 | 23.39 | 35.06 | 22.30 |
| swiftui | b3 | metalrenderer | 2026-12-20T10:35:45Z | 216.01 | 26.64 | 16.00 | 22.05 |
| swiftui | a3 | isomer | 2026-12-20T10:36:57Z | 205.35 | 24.63 | 34.85 | 22.68 |
| swiftui | a4 | isomer | 2026-12-20T10:38:08Z | 201.59 | 22.50 | 33.64 | 23.62 |
| swiftui | b4 | metalrenderer | 2026-12-20T10:39:19Z | 222.30 | 24.80 | 15.72 | 23.46 |
| direct | a1 | directmetal | 2026-12-20T10:40:31Z | 222.53 | 24.95 | 12.83 | 22.49 |
| direct | b1 | metalrenderer | 2026-12-20T10:41:43Z | 214.08 | 27.42 | 19.49 | 21.48 |
| direct | b2 | metalrenderer | 2026-12-20T10:42:57Z | 220.72 | 25.44 | 18.35 | 21.61 |
| direct | a2 | directmetal | 2026-12-20T10:44:08Z | 212.92 | 24.81 | 13.88 | 22.04 |
| direct | b3 | metalrenderer | 2026-12-20T10:45:20Z | 227.95 | 21.12 | 17.29 | 22.45 |
| direct | a3 | directmetal | 2026-12-20T10:46:31Z | 227.78 | 23.84 | 14.38 | 21.35 |
| direct | a4 | directmetal | 2026-12-20T10:47:43Z | 216.06 | 22.68 | 14.00 | 21.61 |
| direct | b4 | metalrenderer | 2026-12-20T10:48:56Z | 216.90 | 21.82 | 16.21 | 22.92 |

| Pair | App | Starts | Taps | Startup (ms) | Latency (ms) | CPU (ms) | Idle (ms/s) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| swiftui | isomer | 12 | 40 | 205.51 | 24.53 | 34.79 | 22.87 |
| swiftui | metalrenderer | 12 | 40 | 220.46 | 24.75 | 16.48 | 22.28 |
| direct | directmetal | 12 | 40 | 217.85 | 23.79 | 13.60 | 21.72 |
| direct | metalrenderer | 12 | 40 | 218.63 | 24.33 | 17.73 | 22.37 |

Differences between pooled medians. Positive values mean the later group measured higher.

| Comparison | App | Startup (ms) | Latency (ms) | CPU (ms) | Idle (ms/s) |
| --- | --- | ---: | ---: | ---: | ---: |
| swiftui, second minus first | isomer | 0.77 | -1.26 | 0.45 | -0.85 |
| swiftui, second minus first | metalrenderer | 4.23 | 1.01 | -0.89 | 0.76 |
| direct, second minus first | directmetal | -3.67 | 0.97 | 0.84 | -0.11 |
| direct, second minus first | metalrenderer | -8.84 | 1.14 | -0.86 | 0.72 |
| Direct pair minus SwiftUI pair | metalrenderer | -1.84 | -0.42 | 1.24 | 0.10 |
