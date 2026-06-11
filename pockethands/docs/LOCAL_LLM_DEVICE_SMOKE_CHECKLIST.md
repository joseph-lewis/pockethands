# Local LLM On-Device Smoke Test Checklist

**PRD Reference:** Local-LLM Chat Wiring + Offline Continuation PRD §4 D1.2  
**Date Created:** 2026-06-11  
**Status:** Ready for operator execution

## Purpose

This checklist verifies that `LlamaCppInferenceEngine` (the native llama.cpp / fcllama binding) can load a real GGUF model file and produce coherent completions on **actual iOS/Android hardware**. The host-side gate logic is already unit-tested and green (`test/features/local_models/llama_cpp_inference_engine_test.dart` passes), but the native FFI can only be exercised on a real arm64 device.

## Prerequisites

- [ ] A physical iOS or Android device (arm64 architecture)
- [ ] Flutter development environment configured for the target platform
- [ ] A small GGUF model file available for download (e.g. `gemma-2-2b-it-Q4_K_M.gguf`, ~1.5GB)
- [ ] Sufficient device storage for the model (~2GB free recommended)

## Smoke Test Steps

### 1. Deploy the app to device

```bash
cd pockethands
# For iOS:
flutter run -d <ios-device-id> --release

# For Android:
flutter run -d <android-device-id> --release
```

**Expected:** App launches successfully. No crashes related to fcllama plugin load.

### 2. Download a model via Model Manager screen

- [ ] Tap Settings → Model Manager
- [ ] Select a small model from the catalog (e.g. Gemma 2B or Qwen 2.5 Coder 1.5B)
- [ ] Tap "Download" and wait for completion
- [ ] Verify download completes with green checkmark and "Downloaded" status

**Expected:** Download progresses, SHA-256 verification passes, model shows as "Downloaded".

### 3. Verify `localModelEnabledProvider` resolves true

Add a temporary debug widget to `lib/features/local_models/model_manager_screen.dart` that watches `localModelEnabledProvider` and displays its value:

```dart
Consumer(
  builder: (context, ref, _) {
    final enabled = ref.watch(localModelEnabledProvider);
    return enabled.when(
      data: (isEnabled) => Text('Local model enabled: $isEnabled'),
      loading: () => Text('Checking...'),
      error: (e, _) => Text('Error: $e'),
    );
  },
)
```

**Expected:** The widget shows "Local model enabled: true" after download completes.

### 4. Trigger a single-token smoke via `loadAndSampleOne`

Add a temporary test button to the Model Manager screen that calls:

```dart
final engine = LlamaCppInferenceEngine(
  modelPath: '/path/to/downloaded/model.gguf', // Use actual path from app docs dir
  localModelEnabled: true,
);

final token = await engine.loadAndSampleOne(modelPath);
print('Single token: $token');
```

**Expected:**
- No crash or FFI linkage error
- The engine returns a non-empty string (the sampled token)
- Console shows: `Single token: <some text>`

### 5. Run a short completion via `generateReply`

With the same engine from step 4:

```dart
final reply = await engine.generateReply(
  [const AskMessage.user('Hello, what is 2+2?')],
  tools: [],
);
print('Reply: ${reply.content}');
```

**Expected:**
- The engine produces a coherent answer (e.g. "4" or "The sum of 2 and 2 is 4.")
- No crash during generation
- Console shows the full reply text

### 6. Verify disposal is clean

```dart
await engine.dispose();
```

**Expected:** No crash, no native memory leak warnings in device logs.

### 7. Repeat on both platforms

- [ ] iOS device smoke: all steps green
- [ ] Android device smoke: all steps green

## Acceptance Criteria

- [x] Host-side tests pass (`flutter test test/features/local_models/llama_cpp_inference_engine_test.dart`)
- [ ] On-device smoke (operator-run): at least one platform (iOS or Android) completes all 6 steps without crash
- [ ] The engine produces coherent text output (not random garbage or an error)
- [ ] Disposal is clean (no native resource leaks)

## Notes

- **Why this is separate from automated tests:** Flutter's test framework runs on the macOS/Linux host VM and cannot load native iOS/Android plugins. The fcllama binding is a classic Flutter plugin with platform-specific native code (iOS framework + Android .so), so the FFI is only accessible on real hardware.
- **When to run:** This checklist should be executed by a human operator (or a future device-farm CI step) after D1.2 lands. It is NOT part of the automated `flutter test` gate.
- **Failure modes:** If step 4 crashes with a dlopen/linkage error, the fcllama plugin's native library didn't bundle correctly. If step 5 produces random tokens or errors, the GGUF chat-template rendering may be broken. Both are valid findings to escalate.

## Sign-Off

- [ ] Operator name: _______________
- [ ] Date executed: _______________
- [ ] Platform(s) tested: _______________
- [ ] Outcome: PASS / FAIL / BLOCKED (explain): _______________
