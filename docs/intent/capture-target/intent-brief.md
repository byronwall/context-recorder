---
title: "Capture target picker"
slug: capture-target
phase: shape
status: current
last_updated: "2026-12-10"
---

# Capture target picker

## My read

Byron wants to choose what a recording shows, the way most capture tools let you pick a display, a window or a region.
Today every recording is the whole main display. A walkthrough of a web page then also shows the tab strip, the address bar and the bookmarks.
The most useful case is the browser viewport alone: the page, with no browser chrome.

He nearly always starts a recording by clicking Record, not with the hotkey. So the choice belongs in a step that appears right after the click.
He often works with more than one monitor, so the choice must work on every display.

## What matters most

- The picker hints at what you can record. Hover a window and see its bounds, then click to take it, like Zoom's share picker.
- For the browser, the hint is the viewport, found without extra steps.
- After the click, the recording is a fixed area of the screen. It does not follow a window that moves or resizes.
- A thin outline marks the recorded area for the whole recording, so you know what is in and out.

## Boundaries

### Must be true

- Works on any connected display, not only the main one.
- Marks, region shots and browser context stay correct inside a cropped recording.
- One target for each recording. It does not change until you stop.

### Must be avoided

- True single-window capture. Byron does not need it for other apps, and a fixed area is easier to understand.
- Dimming the screen outside the area while recording. It confuses more than it helps.
- Tracking window moves or size changes.

## What seems settled

- The picker comes after Record, on every display, with hover hints and drag.
- The recorded area is fixed and outlined. Nothing changes until you stop.
- No window capture for other apps.

## Next step after confirmation

Build milestone 1 of `implementation-plan.md`: record a picked area on any display.
