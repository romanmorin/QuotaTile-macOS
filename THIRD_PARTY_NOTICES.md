# Reference attribution

The two system-modal Touch Bar presentation selectors and placement used by
`Sources/TouchBarBridge/TouchBarBridge.m` were adapted from Codex Usage Bar:
https://github.com/yizhigou/codex-usage-bar at commit
`ddb750c431a9d23d5f261185f129758d2555ecd0`.
The surrounding signature checks, failure handling and lifecycle are local code.
No upstream assets, account reader or localization tables were copied.

## Codex Usage Bar — MIT License

Copyright (c) 2026 Codex Usage Bar contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Apple SF Symbols

The approved menu choices use Apple system symbols through native AppKit/SwiftUI:
M1 `diamond`, M2 `gauge.medium`, M3 `chart.bar`, M4 `hourglass`, M5 `circle.dotted`.
They are rendered from the operating system, not copied into the application icon.
See https://developer.apple.com/sf-symbols/ and the applicable Apple SDK terms.
The Twin horizon application artwork derives from this project's user-approved
image-generated concepts, with explicitly authorized transparency cleanup.

## QuotaTile project-owned material — MIT

Copyright (c) 2026 Roman Morin

Original QuotaTile source, tooling, tests, documentation and project-owned
artwork are covered by the standard MIT License in the root `LICENSE` file.
This includes the complete Twin Horizon family: Midnight, Frost (formerly
Light frosted), Boreal, Graphite and the shared outline. No separate restrictive
artwork terms apply. The grant covers rights the owner controls; it does not
assert exclusive statutory copyright in generated material.
The exact upstream MIT notice above remains applicable to the adapted mechanism.
Twin Horizon was created for QuotaTile using OpenAI generation tools from
original reference designs created by Roman Morin. The owner confirms that no
third-party visual reference material was used. Factual provenance remains in
`Resources/AppIcons/README.md`. Apple system assets and third-party trademarks
remain subject to their respective terms; this notice does not relicense them.
