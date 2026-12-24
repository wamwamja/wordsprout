# JNI looks these members up by name from libwordsprout.so, so release R8 must
# not inline, remove or rename them.
-keep class com.wordsprout.android.TtsBridge {
    public static boolean isAvailable();
    public static boolean synthesize(java.lang.String, java.lang.String);
    native <methods>;
}

# Native methods are resolved by the Java_<class>_<method> symbol.
-keepclasseswithmembernames class com.wordsprout.android.CoreHost {
    native <methods>;
}

# sherpa-onnx reads its config objects through JNI field/method lookups, so R8
# must keep the whole package (names and fields).
-keep class com.k2fsa.sherpa.onnx.** { *; }
