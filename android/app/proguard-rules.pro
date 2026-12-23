# Keep ONNX Runtime JNI / Java classes for release R8 shrinking
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**
