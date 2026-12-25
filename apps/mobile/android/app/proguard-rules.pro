# The ads library brings in WorkManager, whose Room database is created by
# reflection. Without this rule release builds crash on launch.
-keep class * extends androidx.room.RoomDatabase { <init>(); }
