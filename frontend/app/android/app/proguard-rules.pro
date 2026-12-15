# The bill scanner uses ML Kit text recognition. That plugin can also talk to
# the Chinese, Devanagari, Japanese and Korean models, which we do not ship
# (Latin script only), so R8 sees those classes as missing. They are never
# called at run time, so tell R8 not to worry about them.
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**

# Flutter's own embedding keeps its rules; nothing of ours needs protecting.
-dontwarn io.flutter.embedding.**

# If shrinking is ever turned back on, ML Kit must be kept whole: it looks its
# recognisers up by reflection, so R8 cannot see that they are used.
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_** { *; }
-keep class com.google.android.odml.** { *; }
