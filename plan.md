# Hand-Biting Detection App Plan

## Product Summary
A native macOS menu bar app that monitors the user with the built-in camera, detects likely hand-biting behavior, and plays a looping alert sound until the hand is removed from the mouth/face area.

Core goals:
- native macOS implementation
- battery-conscious architecture
- on-device processing only
- no video recording by default
- prioritize false positive reduction over maximum detection coverage

---

## Key Product Decisions

### Platform
- macOS native app
- Swift
- SwiftUI for settings/UI
- AppKit/menu bar app behavior

### Core Frameworks
- AVFoundation for camera capture
- Vision for face and hand landmark detection
- UserNotifications optional for future notification support
- AVAudioEngine / AVFoundation audio playback for looping alert
- ServiceManagement for launch at login
- OSLog + Instruments for profiling and energy measurement

### Privacy
- process frames in memory only
- do not store video by default
- event log stores metadata only
- all detection runs on-device

### Detection Philosophy
- prioritize precision over recall
- fewer false positives is more important than catching every event
- v1 uses Vision landmarks + heuristics + temporal smoothing
- custom ML model is deferred unless needed later

---

## Monitoring Policy

### Default Cycle
- camera ON for 5 minutes
- camera OFF for 10 minutes
- repeat continuously while monitoring is enabled

### ON Window Behavior
While ON:
- run low-resolution camera capture
- run low-power inference pipeline
- detect face and mouth region
- detect hands and relevant landmarks
- compute hand-near-mouth / likely-biting risk score

### Early Stop Rule
Stop the ON window early if:
- no face is visible for a sustained period
- user is clearly away from the laptop
- camera becomes unavailable

Suggested initial threshold:
- stop early after 30-60 seconds of no face detected

### Suspicion Extension Rule
If the ON window is about to end and the app sees suspicious hand-near-mouth behavior:
- extend monitoring by 1-2 minutes
- do not cut off in the middle of a potentially important event

### Alert Override Rule
If an alert is active:
- keep the camera active even if the ON window would otherwise end
- continue monitoring until the hand is clearly removed
- then allow a short recovery/cooldown period before stopping

### Optional Battery Safeguards
Pause or reduce monitoring when:
- battery is below a user-defined threshold
- Low Power Mode is enabled
- thermal pressure is high
- Mac is asleep / locked / lid closed
- another app needs the camera

---

## Alert Behavior

### Primary Alert
- play a looping sound when likely hand-biting is detected
- keep the sound active until the hand is removed

### Trigger Rule
Do not trigger on a single frame.
Trigger only when:
- face is confidently detected
- mouth region is confidently estimated
- hand is confidently detected
- hand is near mouth/contact zone
- condition persists long enough to be reliable

Suggested initial trigger duration:
- 0.5 to 1.0 seconds of sustained high-confidence evidence

### Stop Rule
Do not stop on a single clear frame.
Stop only when:
- hand is clearly away from the mouth region
- clear state persists for a short duration

Suggested initial clear duration:
- 0.75 to 1.5 seconds of sustained clear evidence

### UX Notes
- sound should be noticeable but not excessively harsh
- add volume selection in settings
- add temporary mute/snooze option later if needed

---

## Detection Strategy

### V1 Approach
Use Apple Vision APIs and a rule-based behavior engine.

Inputs:
- face bounding box
- face landmarks, especially mouth region
- hand pose landmarks
- fingertip / knuckle / wrist positions

Derived signals:
- distance from hand landmarks to mouth region
- whether hand enters a mouth-adjacent zone
- duration of proximity/contact
- motion trend toward face
- whether posture resembles sustained contact instead of a brief pass-by

### State Machine
1. Idle
2. Hand Approaching Face
3. Hand Near Mouth
4. Likely Contact
5. Alerting
6. Clear Recovery

### False Positive Reduction Rules
The system should avoid alerting for:
- scratching face
- resting chin on hand
- brief lip touch
- eating/drinking
- covering mouth while talking
- quick transient passes near the face

Strategies:
- require sustained evidence
- require multiple corroborating landmarks/signals
- use temporal smoothing
- use cooldown / hysteresis between states

---

## Battery / Performance Strategy

### Capture Settings
Start with:
- low resolution, e.g. 640x480
- low frame rate baseline
- no preview window in normal operation

### Processing Strategy
- analyze only the latest frame
- discard late frames
- use a serial processing queue
- keep one inference pipeline in flight at a time
- avoid unnecessary pixel conversions/copies

### Adaptive Workload
Baseline during ON window:
- low-power monitoring mode

Escalate temporarily when suspicious behavior is detected:
- increase analysis frequency
- run stronger confirmation logic

Reduce or pause work when:
- no face is visible
- thermal pressure rises
- battery policy demands it

### Profiling Requirement
Before calling the MVP acceptable, measure with:
- Instruments Energy Log
- Time Profiler
- Activity Monitor

---

## Proposed Architecture

### 1. AppController
Coordinates app lifecycle and top-level state.

Responsibilities:
- startup/shutdown
- launch at login
- monitoring enabled/disabled state
- menu bar integration

### 2. MonitoringScheduler
Controls interval-based camera activation.

Responsibilities:
- 5 min ON / 10 min OFF cycle
- early stop logic
- suspicion extension
- alert override behavior

### 3. CaptureManager
Handles camera session lifecycle.

Responsibilities:
- request camera permission
- configure AVFoundation session
- start/stop camera cleanly
- manage frame delivery
- handle interruptions/errors

### 4. VisionPipeline
Runs Vision requests on frames.

Responsibilities:
- face detection
- mouth region extraction/estimation
- hand pose detection
- normalized landmark output

### 5. BehaviorEngine
Core detection logic.

Responsibilities:
- combine landmarks/signals
- compute risk/confidence score
- temporal smoothing
- state machine transitions
- trigger/clear alert conditions

### 6. AlertManager
Controls sound playback.

Responsibilities:
- start looping sound
- stop sound only after clear condition
- prevent audio glitches/flapping
- manage optional cooldown behavior

### 7. PowerManager
Optional but recommended abstraction.

Responsibilities:
- low power mode handling
- battery threshold checks
- thermal state adaptation
- sleep/lock awareness

### 8. EventLogger
Stores metadata only.

Responsibilities:
- timestamped event records
- confidence and duration
- settings/audit information
- no video storage by default

### 9. SettingsStore
Persists user preferences.

Responsibilities:
- monitoring enabled
- sound choice/volume
- battery rules
- sensitivity tuning
- launch at login

---

## MVP Scope

### In Scope
- menu bar app
- launch at login
- 5 min ON / 10 min OFF scheduler
- built-in camera capture
- face + mouth detection
- hand detection
- risk scoring for likely hand-biting
- looping sound alert until hand removed
- no video persistence
- metadata event log
- settings for sensitivity and sound

### Out of Scope for V1
- cloud sync
- remote processing
- model training pipeline
- saved video clips by default
- multi-user/multi-person support
- polished analytics dashboard
- iPhone/Continuity Camera support unless needed later

---

## Milestones

### Milestone 1: Feasibility Prototype
Goal: prove the camera angle and Vision pipeline are good enough.

Build:
- simple macOS app
- camera capture
- face/mouth detection
- hand landmark detection
- debug overlay
- rough proximity scoring

Success criteria:
- hands and mouth are detectable from typical laptop posture
- prototype runs acceptably on-device

### Milestone 2: Detection Engine
Goal: reduce false positives and create reliable alert logic.

Build:
- behavior state machine
- smoothing and hysteresis
- trigger and clear thresholds
- initial test tuning

Success criteria:
- alerts trigger only on strong likely-biting events
- obvious false positives are reduced

### Milestone 3: Background Productization
Goal: make it usable day-to-day.

Build:
- menu bar app structure
- monitoring scheduler
- looping alert sound
- settings window
- launch at login

Success criteria:
- app runs reliably in background
- interval cycle works correctly
- alert behavior feels stable

### Milestone 4: Battery Optimization
Goal: make it sustainable for long sessions.

Build:
- early stop rule
- suspicion extension rule
- power/thermal/battery handling
- profiling pass

Success criteria:
- energy use is reasonable for daily use
- no unnecessary camera activity

### Milestone 5: Calibration / Feedback
Goal: improve tuning for real-world use.

Build:
- lightweight event review metadata
- confidence tuning controls
- optional user feedback on alerts

Success criteria:
- thresholds can be adjusted to user behavior
- precision improves over time

---

## Open Questions
- Is the built-in MacBook camera angle sufficient for your typical posture?
- Do we need to support external webcams later?
- Should monitoring pause during meetings/video calls automatically?
- What exact sound should be used for the looping alert?
- Should there be a manual pause shortcut from the menu bar?
- Should there be a daily schedule in addition to the 5/10 interval cycle?

---

## Recommended Next Step
Start with Milestone 1:
- build a small native prototype
- validate hand + mouth visibility
- confirm battery/performance characteristics
- tune the first detection heuristics before building the full product shell
