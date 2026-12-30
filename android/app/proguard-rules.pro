# ModSync release R8 / resource-shrinking keep rules.
#
# The Dart side (including supabase_flutter, which is pure Dart over HTTP /
# WebSocket) is AOT-compiled by Flutter and is NOT touched by R8. These rules
# only protect the Android/Java/Kotlin layer: the Flutter embedding, the
# plugins registered by GeneratedPluginRegistrant, and any reflection-based
# serialization those might pull in.

# ---------------------------------------------------------------------------
# Flutter embedding + plugin registrant
# ---------------------------------------------------------------------------
-keep class io.flutter.app.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-keep class io.flutter.plugins.GeneratedPluginRegistrant { *; }
-dontwarn io.flutter.**

# Keep annotations / generic signatures used by plugins and callbacks.
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod

# ---------------------------------------------------------------------------
# Android SAF plugin (persistent folder grants, list/read/write/rename/delete)
# ---------------------------------------------------------------------------
-keep class com.jvoltci.saf.** { *; }
-keep interface com.jvoltci.saf.** { *; }
-dontwarn com.jvoltci.saf.**

# ---------------------------------------------------------------------------
# url_launcher (opens release download links in the external browser)
# ---------------------------------------------------------------------------
-keep class io.flutter.plugins.urllauncher.** { *; }
-dontwarn io.flutter.plugins.urllauncher.**

# ---------------------------------------------------------------------------
# package_info_plus (installed app version for the update checker)
# ---------------------------------------------------------------------------
-keep class dev.fluttercommunity.plus.packageinfo.** { *; }
-dontwarn dev.fluttercommunity.plus.packageinfo.**

# ---------------------------------------------------------------------------
# device_info_plus (supported ABIs for the update checker)
# ---------------------------------------------------------------------------
-keep class dev.fluttercommunity.plus.device_info.** { *; }
-dontwarn dev.fluttercommunity.plus.device_info.**

# ---------------------------------------------------------------------------
# Other Flutter plugins used by the app
# ---------------------------------------------------------------------------
-keep class io.flutter.plugins.sharedpreferences.** { *; }
-dontwarn io.flutter.plugins.sharedpreferences.**
-keep class dev.flutter.packages.file_selector_android.** { *; }
-dontwarn dev.flutter.packages.file_selector_android.**
-keep class one.mixin.desktop.drop.** { *; }
-dontwarn one.mixin.desktop.drop.**

# ---------------------------------------------------------------------------
# Supabase (pure Dart in supabase_flutter 2.x). No Java/Kotlin classes are
# shipped today; these rules are a harmless safety net in case a native
# helper (e.g. a future gotrue/realtime Android module) is added.
# ---------------------------------------------------------------------------
-keep class io.supabase.** { *; }
-keep class com.supabase.** { *; }
-dontwarn io.supabase.**
-dontwarn com.supabase.**

# ---------------------------------------------------------------------------
# Gson / reflective JSON serialization (not currently used by our plugins,
# but kept so any transitive Gson model survives shrinking/obfuscation).
# ---------------------------------------------------------------------------
-keep class com.google.gson.** { *; }
-keep interface com.google.gson.** { *; }
-keep class * extends com.google.gson.TypeAdapter
-keep class * implements com.google.gson.TypeAdapterFactory
-keep class * implements com.google.gson.JsonSerializer
-keep class * implements com.google.gson.JsonDeserializer
-keep class * extends com.google.gson.reflect.TypeToken { *; }
-keepclassmembers,allowobfuscation class * {
    @com.google.gson.annotations.SerializedName <fields>;
}
-keepclasseswithmembers class * {
    @com.google.gson.annotations.SerializedName <fields>;
}
-keepattributes RuntimeVisibleAnnotations,RuntimeVisibleParameterAnnotations
-dontwarn com.google.gson.**

# ---------------------------------------------------------------------------
# OkHttp / Okio (not on the current classpath; keep + silence warnings so a
# transitive HTTP client can never break the release build or runtime).
# ---------------------------------------------------------------------------
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn javax.annotation.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
-keep class okhttp3.** { *; }
-keep interface okhttp3.** { *; }
-keep class okio.** { *; }
-dontwarn org.jetbrains.annotations.**

# Kotlin metadata / coroutines used by the Kotlin-based plugins.
-keep class kotlin.Metadata { *; }
-keepclassmembers class kotlinx.coroutines.** { volatile <fields>; }
-dontwarn kotlinx.coroutines.**
