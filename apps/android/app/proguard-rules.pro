# kotlinx.serialization keeps its generated serializers through its own consumer rules.

# The core's door (crates/android): Rust calls Native.onEvent and throws CoreException(String)
# by name, and exports Native's native methods under their Java names.
-keep class dev.local.hifi.core.Native { *; }
-keep class dev.local.hifi.core.CoreException { <init>(java.lang.String); }
# Classes the core reaches over JNI (android_media.rs, crates/engine/src/android_out.rs):
#   PlaybackService.update/cover/progress/clear (media notification), mayPlay, staysPaused, nativeCommand, nativeSetVolume;
#   MainActivity.pickFolder, nativeFolderPicked, nativeStorageGranted;
#   Updater.allowed/install (builds with the updater); HiddenSheets.granted/copy;
#   UsbAudio list/requestPermission/open/descriptors/streaming/hardwareVolume/close, nativeUsbChanged;
#   core.Secrets get/set/delete (secrets.rs).
# Without them a release build drops what only Rust calls (no media notification, no USB DAC)
# and renames the native callbacks Rust exports as Java_dev_local_hifi_*.
-keep class dev.local.hifi.PlaybackService { *; }
-keep class dev.local.hifi.PlaybackService$Companion { *; }
-keep class dev.local.hifi.Updater { *; }
-keep class dev.local.hifi.MainActivity { *; }
-keep class dev.local.hifi.MainActivity$Companion { *; }
-keep class dev.local.hifi.UsbAudio { *; }
-keep class dev.local.hifi.HiddenSheets { *; }
-keep class dev.local.hifi.core.Secrets { *; }
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}
# Line numbers in error reports (App.kt): a report is of little use without them.
-keepattributes SourceFile,LineNumberTable
