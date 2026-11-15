# flutter_local_notifications (com.dexterous.flutterlocalnotifications) schedules notifications
# via AlarmManager and persists them as JSON through Gson, which relies on reflection and generic
# signatures that R8 strips by default, so this plugin needs explicit keep rules.
-keep class com.dexterous.** { *; }

-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken
-keepattributes Signature
-keepattributes *Annotation*
-keepattributes EnclosingMethod
-keepattributes InnerClasses

-keepclassmembers class * {
    @com.google.gson.annotations.SerializedName <fields>;
}

# WorkManager instantiates ListenableWorker subclasses by class name via
# reflection (Class.forName), so our worker must keep its name and constructor.
-keep class com.omer.sheket.NightCaptureWorker { *; }
-keep class androidx.work.CoroutineWorker { *; }
-keep class androidx.work.ListenableWorker { *; }

# WorkManager's internal WorkDatabase is a Room database, and Room locates its
# generated "*_Impl" implementation class by name at runtime, so the whole
# androidx.work/androidx.room packages must survive shrinking unobfuscated.
-keep class androidx.work.** { *; }
-keep class androidx.room.** { *; }
-dontwarn androidx.work.**
-dontwarn androidx.room.**

# Health Connect's client reads/writes records (SleepSessionRecord, Metadata,
# ...) through reflection on their generic/annotated fields.
-keep class androidx.health.connect.client.** { *; }
-keepattributes RuntimeVisibleAnnotations
-dontwarn androidx.health.connect.client.**
-dontwarn kotlinx.coroutines.**
