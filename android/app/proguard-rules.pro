# Keep Room / WorkManager reflection-instantiated classes and constructors
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class androidx.work.** { *; }
-keep class androidx.startup.** { *; }
-keep class com.cota.snow.cota_snow.** { *; }
-keep class androidx.core.content.FileProvider { *; }

# Keep flutter_local_notifications & Gson reflection models
-keep class com.dexterous.** { *; }
-keep class com.google.gson.** { *; }
-keepattributes Signature, InnerClasses, EnclosingMethod
