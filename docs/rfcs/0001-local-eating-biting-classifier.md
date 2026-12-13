# RFC 0001: Local Image/Action Classifier for Hand-Biting vs. Eating Detection

- **Status:** Draft
- **Date:** 2026-12-12
- **Target Platform:** macOS 14+ (Apple Silicon, Swift 6.0)
- **Related Files:** `Sources/HandBitingPrototype/VisionProcessor.swift`, `Sources/HandBitingPrototype/BehaviorEngine.swift`

---

## 1. Problem & Current State

Byte Me Not currently runs a two-part on-device pipeline using Apple's **Vision** framework:

1. **Hand-to-mouth proximity (`VisionProcessor.swift`, `BehaviorEngine.swift`):** Detects face/lip landmarks (`VNDetectFaceRectanglesRequest`, `VNDetectFaceLandmarksRequest`) and hand joints (`VNDetectHumanHandPoseRequest`), then computes a face-normalized `handNearMouthScore` with temporal smoothing and hysteresis (`idle → nearMouth → likelyContact`).
2. **Eating exclusion (`VisionProcessor.swift`):** When `handNearMouthScore >= 0.35`, crops a mouth+hand ROI and runs `VNClassifyImageRequest` against a hardcoded allowlist of ~95 food/drink/utensil labels (`eatingIdentifiers`, threshold `>= 0.25`). A match suppresses biting alerts for 30 seconds (`eatingCooldownSeconds`).

### Why this falls short
`VNClassifyImageRequest` is a generic single-frame object tagger. In practice it:
- Misses bare-hand finger foods, small snacks, and partially occluded items.
- Cannot distinguish *actions* when no obvious utensil/cup is visible (e.g., **nail-biting** vs. **eating a snack** vs. **resting chin on hand** vs. **scratching/adjusting glasses**).

---

## 2. Goals, Non-Goals & Constraints

### Goals
- Reduce false-positive biting alerts during eating, drinking, and neutral hand-near-face poses (e.g., chin-resting).
- Preserve high recall on actual hand/nail biting.
- Keep **idle monitoring cost at zero** by gating the classifier behind the existing Vision hand-near-mouth trigger.

### Non-Goals
- Replacing Apple Vision for always-on face/hand tracking.
- Cloud inference or storing/uploading camera frames.

### Hard Constraints
- **100% on-device** (privacy-first; works offline).
- **Idle overhead:** 0 MB extra active compute when no hand is near the mouth.
- **Trigger latency:** `< 400 ms` per check on Apple Silicon (runs at ~1–2 Hz only while `handNearMouthScore >= 0.35`).
- **Memory & bundle budget:** Prefer `< 500 MB` RAM for embedded CoreML models, or optional/on-demand download for larger VLMs so the Sparkle `.app` bundle stays lightweight.

---

## 3. Candidate Options

| Option | Runtime | Training Data Needed? | Typical Latency (Apple Silicon) | Footprint (Disk / RAM) | Best Strength | Main Tradeoff |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **A. MobileCLIP / SigLIP** | CoreML (`VNCoreMLRequest`) | None (zero-shot text prompts) | ~10–30 ms (ANE) | ~50–150 MB | Tiny, native CoreML, fast ANE execution | Less nuanced on subtle poses than a VLM |
| **B. Small Local VLM** *(FastVLM 0.5B/1.5B, SmolVLM2, Qwen2.5-VL 3B)* | MLX-Swift or local Ollama/llama.cpp | None (zero-shot prompt) | ~150–450 ms | ~0.4–2.5 GB | Best contextual understanding of biting vs. eating vs. chin-resting | Larger download & RAM while loaded |
| **C. Custom CoreML Classifier** *(Create ML / FastViT)* | CoreML (`VNCoreMLRequest`) | Yes (~200–500 labeled snapshots) | ~3–10 ms (ANE) | ~5–20 MB | Fastest, lowest battery, smallest bundle | Requires collecting & labeling personal examples |
| **D. V-JEPA / I-JEPA** | PyTorch → CoreML/MLX | Yes (labeled clips + linear probe) | Medium–High | ~1–3 GB | Strong temporal/motion embeddings (V-JEPA) | Not zero-shot; heaviest pipeline to train and ship |

---

## 4. Recommended Direction: Two-Stage Gated Pipeline

Keep the existing Vision hand-near-mouth detector as **Stage 1**, and swap `VNClassifyImageRequest` in **Stage 2** behind a clean `MouthActionClassifier` protocol returning structured labels:

```swift
enum MouthAction: String, Sendable {
    case biting
    case eatingOrDrinking
    case neutralPose // resting chin, scratching, glasses
    case unknown
}
```

### Suggested Rollout Strategy
1. **Spike Option A (MobileCLIP via CoreML)** and **Option B (Apple FastVLM 0.5B/1.5B via MLX)** side-by-side before committing to either in the app bundle.
2. Keep **Option C (Create ML)** as the fallback if zero-shot accuracy isn't high enough or if bundle/RAM constraints rule out a VLM.
3. Skip **Option D (V-JEPA)** for v1 unless we later decide to build a dedicated labeled video dataset.

---

## 5. Evaluation & Spike Plan (Acceptance Criteria)

Before integrating into `ByteMeNot`, run a small offline benchmark on **40–60 real webcam ROI crops** (never committed to git) balanced across 4 classes:
- 15 × hand/nail biting
- 15 × eating finger food / utensils / drinking
- 15 × resting chin / scratching face / adjusting glasses
- 15 × ambiguous / low-light frames

### Pass Criteria for Picking a Winner
- **Eating / neutral suppression accuracy:** `>= 90%` (fewer than 10% false biting alerts).
- **Hand-biting recall:** `>= 85%` (does not misclassify actual biting as eating/neutral).
- **p95 inference latency:** `< 400 ms` on Apple Silicon laptop on battery.
- **Peak memory delta:** `< 1 GB` (ideally `< 300 MB` if bundled directly).

### Exit Step
Once the spike numbers are in, record the winning choice in `docs/adr/0001-mouth-action-classifier.md` and mark this RFC `Accepted`.
