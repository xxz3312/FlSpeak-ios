# iOS DeepFilterNet3 Core ML backend

AI noise suppression remains optional through the existing settings switch. On iOS the audio slot now first attempts the streaming Core ML graph with `MLComputeUnits.cpuAndNeuralEngine`; Core ML determines placement of individual operations (it is not an ANE-only guarantee). No MLX or ONNX Runtime framework is needed. The existing Rust Tract backend and embedded ONNX weights remain available on non-iOS platforms only; the iOS Cargo target graph excludes both.

- 48 kHz mono, 480 samples / 10 ms, 30 ms algorithmic delay including overlap-add.
- Rust reuses the existing STFT, ERB normalization, deep filtering, overlap-add, warmup and crossfade. The Core ML graph emits mask, complex coefficients and LSNR, plus explicit recurrent state.
- Core ML automatically schedules unsupported ANE operations on CPU. If accelerated initialization/prediction fails or exceeds the realtime budget, retry the same graph with .cpuOnly asynchronously. If CPU-only also fails or the model is missing, pass through microphone audio without AI suppression. The same compiled graph is reused; no second inference framework or weights.
- The model is pinned to [iky1e/DeepFilterNet3-Streaming-CoreML](https://huggingface.co/iky1e/DeepFilterNet3-Streaming-CoreML/tree/dfc12319b3a62d09e9d51aace480c981067b9d7b) (DeepFilterNet-mlx conversion, MIT/Apache-2.0); the graph is about 4.4 MB uncompressed, licenses bundled. The fetch script verifies SHA-256 for every file.
- Linux does not run coremlcompiler; the packaged .mlpackage is compiled on the device's background model loader. The Swift wrapper can also load a precompiled .mlmodelc.
- For diagnostics, device logs report Core ML model loading and CPU fallback. The selected compute-unit policy is not proof of actual ANE utilization. Measure inference latency, energy and quality on a real device before claiming a performance improvement.

## Validation

The pinned graph's input/output names and shapes and file hashes were inspected. To test the implementation, run the existing Linux IPA workflow manually, install on a physical iPhone, enable AI noise suppression and join a voice channel. Check logs and compare noisy speech against the existing CPU build. Test mute/unmute, disable/enable and app restart, and verify CPU-only retry for accelerator failures, and safe passthrough with a missing model. The code change itself is not a substitute for a compiled or device-tested result.


## Size and icon

The Linux and native build scripts check the target-specific Cargo dependency tree, enable final dead-code elimination and strip local/debug symbols from the unsigned app executable before packaging. Keep the desktop Tract model and the remaining audio codecs, networking, TLS and image support intact. The 1024×1024 app icon includes opaque light, transparent dark and grayscale tinted variants. iOS applies its own mask. Both packaging paths use the same checked-in asset catalog; Linux compiles it using a pinned open-source actool implementation and merges the emitted icon metadata. Device testing is required to confirm OS appearance switching. Editable artwork is in `ios/Art/`.

