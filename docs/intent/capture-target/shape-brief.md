---
title: "Capture target picker: shape"
slug: capture-target
phase: shape
status: current
last_updated: "2026-12-10"
---

# Capture target picker: shape

**Outcome:** a recording shows only the area you picked: a display, a window's bounds, a browser viewport or a dragged region.
**Primary flow:** click Record → the picker covers every display → hover shows a highlight → click or drag → an outline marks the area → recording starts.

## Feature scope

```text
Capture target
├── PLANNED ADDITIONS
│   ├── Target picker (after Record and after ⌃⌥R)
│   │   ├── Covers every display with a light, clear overlay; Esc cancels and nothing records
│   │   ├── Hover a window: highlight its frame, with its app name
│   │   ├── Hover Chrome: highlight the viewport, labelled "Chrome viewport"
│   │   ├── Drag: a region, kept inside the display where the drag started
│   │   └── A small bar on each display: "Record this display" and a one-line hint
│   ├── Recording
│   │   ├── The picked area of one display, as sharp as today, up to 1920 px wide
│   │   ├── Fixed area: it does not follow a window that moves or resizes
│   │   ├── A thin coloured outline just outside the area until Stop; not in the video
│   │   └── session.json records the display and the area
│   └── Marks and region shots
│       ├── Pointer and region coordinates in global screen points, so browser context works on any display
│       └── ⌃⌥S opens the region selector on the recorded display
└── LATER POSSIBILITIES
    ├── Enter in the picker repeats the last target
    └── Hold ⌥ over Chrome to take the whole window instead of the viewport
```

## Behavior

| Situation | Result |
| --- | --- |
| Chrome is open but the extension has not connected | Chrome shows its window frame, as any app does |
| DevTools is docked to the side | The viewport highlight may be off. You see this before you click, and you can drag a region instead |
| You move the browser while recording | The area stays where it was. The video shows whatever is there now |
| A `<select>` menu or dialog opens over the page | It is in the video, because this is screen capture of an area |
| A window spans two displays | Its highlight is cut to the display under the pointer |

## Decisions and boundaries

**Appetite:** small, about two PRs.

**Key decision:** a viewport is not a separate kind of capture. It is a region whose rectangle the extension supplies. That keeps one recording path (`SCContentFilter(display:)` plus `sourceRect`), keeps popups in the video, and makes every target a fixed area, which matches the intent.

**Viewport detection:** a new bridge request, `viewports`, asks each Chrome window's active tab for its window and viewport sizes. The app turns those into screen rectangles with the formula `page.js` already uses (browser chrome sits above the viewport). If no answer comes back in 300 ms, Chrome falls back to its window frame.

**First proof:** **Try:** drag a region on the second display, record 15 s with one mark and one region shot on a web page, and stop. **Observe:** the video size, whether the outline is in the video, and which element each mark names. **Decide:** if the video matches the region, has no outline, and both marks name the right element, build the hints. Otherwise fix the crop and coordinates first.

**Boundary:** single-window capture, following windows, multiple areas, changing the target mid-recording, Safari or Arc viewports.
