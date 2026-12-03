# Twin Horizon application artwork

## License and provenance

The project-owned artwork uses the standard [MIT License](../../LICENSE),
Copyright (c) 2026 Roman Morin. The grant covers rights the owner controls;
third-party trademarks and Apple system assets retain their own terms. It does
not guarantee exclusive statutory copyright in AI-generated material.

Twin Horizon was created for QuotaTile with OpenAI generation tools from Roman
Morin's original reference designs. The owner attests that no third-party visual
reference material was used. That factual provenance statement is separate from
the MIT grant and does not assert universal legal clearance.

The artwork includes the PNG/ICNS pairs for Midnight, Frost, Boreal and
Graphite, plus `TwinHorizonOutline.png`. Frost is the display name for the
`light-frosted` / `TwinHorizonLightFrosted` resource identity.

## Legacy four-icon packaging

This maintained source uses the original ICNS-based packaging. Each ICNS contains ten
representations, covering 16/32/128/256/512 pt at 1×/2×. All variants carry the
same four PNG previews, ICNS assets and signed account-free helper.

`./build-app.sh --icon midnight|light-frosted|boreal|graphite` selects the staged
Info.plist icon before signing. Without an explicit choice, a recognized prior
packaged icon is retained; first builds use Midnight. Runtime validation pins
the approved ICNS digests in `Sources/IconSwitching/IconTypes.swift`.

Inactive signed payloads remain beside the application and are never separately
registered apps. Settings keeps pending selection separate from installed signed
metadata until explicit Apply and Restart. No runtime resource edits, signing,
custom Finder metadata, cache resets or appearance/icon coupling are permitted.
The selector's keyboard/VoiceOver verification limits are stated in the root
[README](../../README.md#touch-bar-and-other-limits).
