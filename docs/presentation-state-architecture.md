# Presentation State Architecture

Status Trio maps live system data into immutable values before drawing. Producers and controllers own collection, policy, and actions; presentation mappers own decisions about what the user sees; views and renderers consume those decisions without repeating domain rules.

For the three icon regions, concrete Swift API contracts, update timing, examples, and future plugin boundaries, see [三图形展示与更新 API](api/icon-presentation.md).

## Data flow

```text
SystemStatusStore ──► IconPresentationInputs ─┐
SettingsStore ──────► IconPresentationConfiguration ─┤
                                                     ▼
                                          IconPresentationViewModel
                                          lifecycle / publication
                                                     │
                                                     ▼
                                               IconSceneMapper
                                  default: IconPresentationMapper.scene
                                                     │
                                                     ▼
                                               IconSceneState
                                           ┌─────────┴─────────┐
                                           ▼                   ▼
                                  StatusBarController   AppIconController
                    │                         │
                    ▼                         ▼
            Menu Bar renderer          static Dock renderer/cache

SystemStatusStore / SettingsStore / controllers / Localization
                    │
                    ▼
           StatusPanelViewModel ──► panel and detail mappers
                    │                         │
                    ▼                         ▼
       six panel regions/details      immutable region states
                    │                         │
                    └── StatusPanelActions ───► views and user actions
```

`IconPresentationMapper` is a pure transformation from `IconPresentationInputs` and `IconPresentationConfiguration` to `IconSceneState`. It selects the ring, center, and footer, including priority and visible styling. `IconPresentationResourceResolver` is the boundary for filesystem and image availability: it checks whether a device image can be used and returns a value-only symbol choice. System APIs and `NSImage` checks stay in this adapter; the mapper and scene do not import AppKit, SwiftUI, or CoreGraphics. SSIDs and other spoken metadata do not enter the icon scene.

`IconPresentationViewModel` owns publication, lifecycle, and snapshot debounce. Its MainActor `IconSceneMapper` closure maps resolved inputs and configuration into the scene; production defaults to `IconPresentationMapper.scene`. Alternate closures support composition, testing, and future host integration. This is not a plugin API: there is no dynamic registration, public SDK, or external scene publication path.

`PanelPresentationMapper`, `PanelDetailMapper`, `BluetoothPanelMapper`, and `AudioPanelMapper` turn domain values into section-specific immutable states. `StatusPanelViewModel` owns subscriptions, refresh coalescing, section values, and the panel lifecycle. It does not draw or decide icon precedence. `StatusPanelActions` routes intents to existing controller operations; it does not own presentation state or settings reorder policy. Settings reorder controls continue to call `SettingsStore` directly.

The Bluetooth mapper combines eligible nearby BLE battery readings with paired rows before applying saved order and visible-row limits. Matching mobile devices reuse their paired row and battery report; a model-only mobile device becomes a read-only row led within its connection group, while other BLE devices remain in the nearby section. `PanelBluetoothDeviceRow.isActionable` controls whether the view exposes a button, and the action coordinator checks the live domain device again before performing an operation. Closing the summary releases its scan claim with cached results retained; turning the preference off clears the retained cache, including when the summary is closed. The controller's popover claim remains the gate that stops the scanner when the popover closes.

`AccessibilityPresentation` keeps status-item spoken identity separate from icon raster identity. Its Wi-Fi name and exact volume value are derived from the current snapshot and language. The panel mappers provide reusable localized battery and Wi-Fi text without moving SSIDs into `IconSceneState` or changing localized strings.

## Publisher and lifecycle rules

When a publisher carries the state needed for a presentation update, map the value delivered by that subscription. Do not receive a notification and then silently substitute a potentially newer unrelated property read. The icon owner synchronizes its initial snapshot and settings deliveries before publishing, debounces domain snapshot bursts by 500 ms, and publishes preference changes immediately. Its scheduler is cancelled on stop and when an immediate preference update supersedes a pending snapshot update.

The panel owner starts once while its panel is presented and stops with the panel lifecycle. Detail collectors and device claims remain paired with the corresponding view appearance/disappearance callbacks. Panel controller notifications are coalesced into a union of dirty regions; generation checks prevent a scheduled update from a stopped lifecycle from publishing. Equal mapped region values are not republished. Hidden panel regions retain their existing lifecycle rules rather than starting new producers.

## Identity and cache inputs

`IconSceneState` equality contains visible semantic drawing choices: ring segment/accessory/stroke values, center glyph and color role, and footer values. It excludes animation frame phase, menu-bar point size, Dock pixel length, resolved dynamic appearance colors, and spoken metadata. Size-dependent symbol scales remain in the scene because they change geometry. Renderers resolve the foreground role for the active appearance and receive the surface size separately.

Menu Bar animation receives its current phase at render time. Dock artwork is static: `DockIconRenderKey` retains the canonical scene for the renderer but normalizes the animation-only ring effect out of equality and hashing because Dock drawing always uses a nil phase. Ring geometry, accessory, center, footer, background style, and pixel length remain cache inputs. The Dock image cache and preview cache use the same key semantics. A changed static visual invalidates the cache; toggling heartbeat/effect intent alone does not rerasterize the Dock.

## Adding or changing an icon setting

For each new icon option or changed rendering rule, update all applicable parts together:

1. Add the setting value and derive its effective option in `SettingsStore`.
2. Include it in `IconPresentationConfiguration` and map its visible effect in `IconPresentationMapper`.
3. Preserve the option through the Menu Bar and Dock owners, including `AppIconController` and `StatusBarController`; do not create a surface-only rendering path unless the product specification explicitly declares it menu-bar-only.
4. Add mapper tests for priority and normalized scene identity, renderer tests for the affected geometry, and integration/cache tests for both surfaces. Animation-only controls must also assert that static Dock output is unchanged.
5. Update the behavior matrix and this document when the responsibility or cache identity changes.

Tests should compare pure scene/state values for branch and identity behavior, then use focused renderer tests for the drawing rule. Pixel snapshots are appropriate only for established raster conventions; they are not a substitute for mapper priority or cache identity tests.

## Extension boundary

Future status producers must provide values to a mapper or owner; they must not draw directly from domain models. Ring and center remain value-based drawing primitives. Split-ring presentation and remote status inputs are examples for future design work, not implemented features or extension points in this architecture. No dynamic registration, remote transport, or user-configurable presentation slots are part of the current system.

## App status groups

The primary status item remains the Settings entry. The legacy menu bar icon switch governs additional rings, while text instances retain their own switch. Primary icon demand stays active when either switch is off. The saved Dock visibility switch and optional aggregate target are independent.

`SettingsStore.setAppStatusGroups` validates the complete versioned configuration before publishing it. App IDs are globally unique. A shared position is a flat group in stable member order. A nil position keeps a member in the list without consuming a dot. A displaced position can be reclaimed when free. Missing applications retain their configuration. Icons with no matching installed members leave the menu bar and the Dock falls back to the primary scene.

`AppEnvironment` starts and stops a single `AppStatusRuntime`. The runtime reduces evidence before publishing presentations. `IconPresentationMapper.aggregate` maps a presentation into `IconSceneState.aggregate`. The menu bar handle and Settings preview both call `StatusIconRenderer.aggregateMenuBarImage`. The Dock preserves the aggregate in its static render key and draws the same 120-unit canvas with a separately positioned badge. An aggregate Dock selection suspends the primary charging animation. A textual change can update the tooltip, accessibility label and panel without replacing a menu bar image. Group summaries preserve every row, including unknown states, when one member wins the shared position.

For each matched app, AppStatusArtworkSource looks for a transparent menu bar template in local bundle resources. The renderer tints the template itself with the resolved condition color, including any member override. Without a reliable template it uses the original app icon with a colored rim. Template slots participate in scene equality and Dock caching. AppStatusRuntime cancels stale loads and retains artwork only for current members. The center and each outer slot store their own scale. The menu bar size follows the main icon or uses a 16–36 pt override. Selecting no bottom source distributes points around the full circle. Activity, battery and volume reserve an arc even when the value is zero or unavailable.

| Source | Evidence and scope | When it stops |
| --- | --- | --- |
| Discovery | Local application directories and workspace launches. The local index compares bundle, manifest and executable modification dates. Public metadata supplies the bundle ID, version and publisher when present. A URL scheme alone proves no business capability. | Workspace observers, directory sources and pending scans are canceled on environment shutdown. Incomplete or ambiguous installations are omitted. |
| Running | A selected app matches an installed entry and its bundle URL appears in the workspace running list. A stopped process cannot prove a task succeeded. | Removing the position or member removes its status projection. |
| Clash Verge | The connection option checks the installed identity and the existing local Mihomo client every five seconds while selected and running. Only an enabled device matching an active tunnel produces the TUN state. Missing evidence is unknown. Generic system proxy settings and reachability do not identify a provider. | Losing demand or the app cancels the task and invalidates its generation. No external network requests or writes. |
| System activity | Optional macOS 27.3+ snapshot every 15 seconds. The decoder validates the boot session and filters idle clients individually. An empty valid list means zero. History and targets are excluded. A missing or malformed snapshot is unavailable. A sampled list can miss transitions between reads. | Removing the last eligible activity binding or stopping the environment cancels the shared reader. The system indicator remains visible. |
| Battery and volume | The runtime subscribes to the existing system snapshot for selected metrics. An initial placeholder cannot establish a full battery. Muted volume reads zero. | The subscription ends when the last eligible metric source goes away or the runtime stops. |
| Messages | A member with a position and explicit opt-in may contribute its Dock label. Accessibility permission is required. Only exact selected application URLs are queried for a label. A Dock count may differ from actual unread chats. No chat text or notification history is read. | The shared reader samples every 15 seconds while needed. Removing the final source or shutting down cancels sampling. A permission error invalidates the sample independently of process status. |
| Tasks | Deduplication and acknowledgment use injected events. No production producer is connected. | Shutdown cancels expiration timers. |

See [app status group verification](verification/app-status-signal-audit.md) for supported fallbacks and the limits of local evidence.
