#include "wordsprout/c_api/wordsprout.h"

#include <jni.h>

#include <android/log.h>

#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>

#include "../infra/android_tts.h"
#include "wordsprout/app/core.h"

namespace {

constexpr char kLogTag[] = "WordSproutCore";

JavaVM* g_vm = nullptr;
std::mutex g_tts_mutex;
jclass g_tts_class = nullptr;
jmethodID g_tts_available = nullptr;
jmethodID g_tts_synthesize = nullptr;

void clear_exception(JNIEnv* env) {
    if (env->ExceptionCheck()) {
        env->ExceptionDescribe();
        env->ExceptionClear();
    }
}

void throw_core_error(JNIEnv* env, WsError* error) {
    std::string message = "核心操作失败";
    if (error != nullptr && error->message != nullptr) {
        message = error->message;
        if (error->detail != nullptr && error->detail[0] != '\0') {
            message += "：";
            message += error->detail;
        }
    }
    __android_log_print(ANDROID_LOG_ERROR, kLogTag, "%s", message.c_str());
    jclass type = env->FindClass("java/lang/IllegalStateException");
    if (type != nullptr) {
        env->ThrowNew(type, message.c_str());
    }
    if (error != nullptr) {
        ws_error_free(error);
    }
}

/// Attaches the calling native thread to the JVM. Android TTS runs on the sync
/// server thread as well as the UI thread, so every JNI call must be attached.
JNIEnv* attached_env(bool* detach) {
    *detach = false;
    JavaVM* vm = g_vm;
    if (vm == nullptr) {
        return nullptr;
    }
    void* raw = nullptr;
    const jint status = vm->GetEnv(&raw, JNI_VERSION_1_6);
    if (status == JNI_EDETACHED) {
        JNIEnv* env = nullptr;
        if (vm->AttachCurrentThread(&env, nullptr) != JNI_OK) {
            return nullptr;
        }
        *detach = true;
        return env;
    }
    if (status != JNI_OK) {
        return nullptr;
    }
    return static_cast<JNIEnv*>(raw);
}

struct ScopedEnv {
    JNIEnv* env = nullptr;
    bool detach = false;

    ScopedEnv() { env = attached_env(&detach); }
    ~ScopedEnv() {
        if (detach && env != nullptr && g_vm != nullptr) {
            g_vm->DetachCurrentThread();
        }
    }
    bool usable() const { return env != nullptr; }
};

}  // namespace

extern "C" {

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* /*reserved*/) {
    g_vm = vm;
    return JNI_VERSION_1_6;
}

JNIEXPORT jstring JNICALL
Java_com_wordsprout_android_CoreHost_nativeVersion(JNIEnv* env, jclass /*clazz*/) {
    return env->NewStringUTF(ws_core_version());
}

JNIEXPORT jlong JNICALL
Java_com_wordsprout_android_CoreHost_nativeOpenCore(JNIEnv* env, jclass /*clazz*/,
                                                    jstring data_root,
                                                    jstring app_version,
                                                    jstring dictionary_path) {
    WsError error{};
    const char* root = data_root == nullptr ? nullptr : env->GetStringUTFChars(data_root, nullptr);
    const char* version =
        app_version == nullptr ? nullptr : env->GetStringUTFChars(app_version, nullptr);
    const char* dictionary = dictionary_path == nullptr
                                 ? nullptr
                                 : env->GetStringUTFChars(dictionary_path, nullptr);
    WsCore* core = ws_core_open_v2(root, version, dictionary, &error);
    if (root != nullptr) env->ReleaseStringUTFChars(data_root, root);
    if (version != nullptr) env->ReleaseStringUTFChars(app_version, version);
    if (dictionary != nullptr) env->ReleaseStringUTFChars(dictionary_path, dictionary);
    if (core == nullptr) {
        throw_core_error(env, &error);
        return 0;
    }
    return reinterpret_cast<jlong>(core);
}

JNIEXPORT void JNICALL
Java_com_wordsprout_android_CoreHost_nativeCloseCore(JNIEnv* /*env*/, jclass /*clazz*/,
                                                     jlong handle) {
    ws_core_close(reinterpret_cast<WsCore*>(handle));
}

/// Caches the TtsBridge class after Kotlin has loaded this library and created
/// the TextToSpeech engine. Called once from Application.onCreate.
JNIEXPORT void JNICALL
Java_com_wordsprout_android_TtsBridge_nativeInitTts(JNIEnv* env, jclass /*clazz*/) {
    std::lock_guard<std::mutex> lock(g_tts_mutex);
    if (g_tts_class != nullptr) {
        return;
    }
    jclass local = env->FindClass("com/wordsprout/android/TtsBridge");
    if (local == nullptr) {
        clear_exception(env);
        return;
    }
    g_tts_class = static_cast<jclass>(env->NewGlobalRef(local));
    env->DeleteLocalRef(local);
    if (g_tts_class == nullptr) {
        return;
    }
    g_tts_available = env->GetStaticMethodID(g_tts_class, "isAvailable", "()Z");
    g_tts_synthesize = env->GetStaticMethodID(
        g_tts_class, "synthesize", "(Ljava/lang/String;Ljava/lang/String;)Z");
    if (g_tts_available == nullptr || g_tts_synthesize == nullptr) {
        clear_exception(env);
        env->DeleteGlobalRef(g_tts_class);
        g_tts_class = nullptr;
        g_tts_available = nullptr;
        g_tts_synthesize = nullptr;
    }
}

}  // extern "C"

namespace ws::android {

bool tts_available() {
    ScopedEnv scoped;
    if (!scoped.usable()) {
        return false;
    }
    JNIEnv* env = scoped.env;
    std::lock_guard<std::mutex> lock(g_tts_mutex);
    if (g_tts_class == nullptr || g_tts_available == nullptr) {
        return false;
    }
    const jboolean available = env->CallStaticBooleanMethod(g_tts_class, g_tts_available);
    if (env->ExceptionCheck()) {
        clear_exception(env);
        return false;
    }
    return available == JNI_TRUE;
}

bool tts_synthesize(const std::string& text, const std::string& path) {
    ScopedEnv scoped;
    if (!scoped.usable()) {
        return false;
    }
    JNIEnv* env = scoped.env;
    std::lock_guard<std::mutex> lock(g_tts_mutex);
    if (g_tts_class == nullptr || g_tts_synthesize == nullptr) {
        return false;
    }
    jstring jtext = env->NewStringUTF(text.c_str());
    jstring jpath = env->NewStringUTF(path.c_str());
    if (jtext == nullptr || jpath == nullptr) {
        if (jtext != nullptr) env->DeleteLocalRef(jtext);
        if (jpath != nullptr) env->DeleteLocalRef(jpath);
        clear_exception(env);
        return false;
    }
    const jboolean ok =
        env->CallStaticBooleanMethod(g_tts_class, g_tts_synthesize, jtext, jpath);
    env->DeleteLocalRef(jtext);
    env->DeleteLocalRef(jpath);
    if (env->ExceptionCheck()) {
        clear_exception(env);
        return false;
    }
    return ok == JNI_TRUE;
}

}  // namespace ws::android
