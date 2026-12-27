# Keep ONNX Runtime JNI classes & native callbacks (prevents R8 crash in release APK!)
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**

# Keep Nara Offline Burmese TTS Kotlin engine
-keep class dev.amkyaw.nara.** { *; }
-dontwarn dev.amkyaw.nara.**

# Keep FFmpegKit native bridge
-keep class com.arthenica.** { *; }
-dontwarn com.arthenica.**
