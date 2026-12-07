# HandBitingPrototype

Milestone 1 feasibility prototype for the hand-biting detection app.

## What this prototype does
- opens the front camera
- shows a live preview window
- runs Vision face + hand pose detection
- draws a debug overlay for:
  - face bounding box
  - mouth landmarks
  - hand landmarks
- shows simple feasibility metrics in the UI

## Goal of Milestone 1
Validate:
- whether the built-in MacBook camera angle is good enough
- whether mouth + hand landmarks are stable enough
- whether a simple hand-to-mouth proximity signal is promising

## Run

If you have full Xcode installed, open the package in Xcode and run the executable target.

Or try from Terminal:

```bash
swift run
```

You will need to grant camera permission.

## Notes
- this is a prototype, not the final menu bar app
- no video is stored
- all processing is on-device
- current scoring is intentionally simple and meant only for feasibility testing
