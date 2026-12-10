---
title: "Capture target picker: implementation plan"
slug: capture-target
phase: plan
status: current
last_updated: "2026-12-10"
---

# Capture target picker: implementation plan

## Plan at a glance

1. **M1 — Record a picked area on any display.** Picker with drag and "Record this display", cropped recording, outline, global coordinates.
2. **M2 — Window and Chrome viewport hints.** Hover highlights, plus the `viewports` bridge request.

M1 comes first because every target ends up as "an area of one display". Once that records correctly on a second display, with marks still right, the hints in M2 only choose a rectangle. M2 changes nothing in the recorder.

## Implementation strategy

- **One seam:** `CaptureTarget { displayID, rect? }`, with `rect` in display points and a top-left origin. `Recorder.start(target:)` builds `SCContentFilter(display:)` for that display and sets `sourceRect` when `rect` is set.
- **Pure geometry:** a small `CaptureGeometry.swift` holds the math: global ↔ display points, clamping a drag to one display, even video size under 1920 px, and viewport rect from page metrics. Unit tests in `Tests/` cover it with real numbers taken from Byron's two displays.
- **Local loop:** `scripts/test.sh` for geometry, then `scripts/build-app.sh` and a 15 s recording. `--capture-check` reports whether Screen Recording permission is available. Without it, only the geometry tests run.
- **Real dependencies:** ScreenCaptureKit (already used), the Chrome extension (M2 only, already bridged). Each milestone adds no new dependency.
- **Rollback:** each milestone is one PR. Reverting M2 leaves M1's drag-and-display picker working.

## Milestone 1: Record a picked area on any display

**Changes**

- `RegionSelector` → `TargetPicker`: one overlay window per `NSScreen`, not only `NSScreen.main`. A drag returns a `CaptureTarget` for the display where it started. A per-display bar offers "Record this display". Esc cancels. Keep the single-screen mode for ⌃⌥S region shots, opened on the recorded display.
- `RecorderController.start()`: show the picker first. Start `Session` and the recorder only after a pick. Cancel returns to idle with nothing written.
- `Recorder`: store the `SCDisplay` from the target, not `CGMainDisplayID()`. Size the video from the rect × the display scale, capped at 1920 px wide and even.
- `RecordingOutline`: a click-through, borderless window per recording, drawing a 2 px border just outside the rect. It is excluded from capture as an own-app window, like the HUD.
- `Session`: write `capture: { display, rect, scale }` in global top-left points to `session.json`.
- `RecorderController.pointerPayload` / `regionPayload` / `displayRect`: convert with the recorded display's frame and output global top-left points, the same space as `screenX`/`screenY` in `page.js`.

**Verification**

- `scripts/test.sh`: geometry tests for both displays, including a display placed left of and above the main one (negative global coordinates).
- Manual on two displays: region on the second display → video size matches; outline visible on screen and absent from the video; one mark and one ⌃⌥S shot on a page inside the region name the right element.
- Full-display recording on the main display still matches today's output.

### Desired end state

- Clicking Record lets you drag an area or take a display on any monitor, and that area is all the video shows.
- Marks and region shots name the right element on either display.

## Milestone 2: Window and Chrome viewport hints

**Changes**

- `TargetPicker`: on open, read on-screen layer-0 windows from `SCShareableContent`, excluding our own. Highlight the frontmost window under the pointer, with the app name. A click takes its frame, cut to that display.
- Bridge: a new `viewports` request. `background.js` reads `chrome.windows.getAll({ populate: true })` and asks each window's active tab for `screenX, screenY, outerWidth, outerHeight, innerWidth, innerHeight, devicePixelRatio`. `page.js` answers from a small handler beside its `snapshot` code. Bump the extension version, so the app installs the new files.
- The app matches each answer to an `SCWindow` by frame, and computes the viewport rect with the existing window-geometry formula, using the scale of that window's display. Request this when the picker opens, with a 300 ms timeout. Late answers update the highlight.

**Verification**

- Geometry test: viewport rect from recorded metrics at page zoom 100% and 125%, on a 2× and a 1× display.
- Manual: hover Chrome on each display → the highlight hugs the page; record → the first frame has no tab strip; extension off → Chrome shows its window frame.

### Desired end state

- Hover Chrome, click, and the recording is the page alone.
- Without the extension, Chrome still offers its window frame.

## Retire this initiative

After milestone 2 lands, the same agent retires this initiative in a final layer:

- Move the lasting facts (capture targets, the `capture` field in `session.json`, the `viewports` bridge request) into `README.md` and the `BrowserBridge.swift` header.
- Remove `docs/intent/capture-target/`.

## Below the cut line

- Single-window capture and following moved windows.
- Enter for the last target. ⌥ for the whole Chrome window.
- Safari and Arc viewports (these would need the Accessibility API).
- Recordings that span displays.

## Open decisions and spikes

- **Side-docked DevTools:** check how far off the viewport rect is. If it is off, use `chrome.windows` bounds plus the pointer pair already in `viewportOrigin`. Otherwise accept it: the highlight shows the error before the click.
