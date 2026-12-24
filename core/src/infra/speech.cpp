#include "wordsprout/infra/speech.h"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <filesystem>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "wordsprout/common/result.h"
#include "wordsprout/common/strings.h"

#if defined(__APPLE__)
#include <crt_externs.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

#if defined(__ANDROID__) || defined(_WIN32)

// Android and Windows use their own speech providers.

#else

namespace fs = std::filesystem;

namespace ws {
namespace {

#if defined(__APPLE__) && defined(WORDSROUT_BUILD_SHARED)

constexpr char kSayPath[] = "/usr/bin/say";

int spawn_say(pid_t& pid, const std::vector<std::string>& args,
              const posix_spawn_file_actions_t* actions = nullptr) {
    std::vector<char*> argv;
    argv.reserve(args.size() + 1);
    for (const auto& arg : args) {
        argv.push_back(const_cast<char*>(arg.c_str()));
    }
    argv.push_back(nullptr);
    return ::posix_spawn(&pid, kSayPath, actions, nullptr, argv.data(), *_NSGetEnviron());
}

bool wait_for_say(pid_t pid) {
    int status = 0;
    pid_t result;
    do {
        result = ::waitpid(pid, &status, 0);
    } while (result < 0 && errno == EINTR);
    return result == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

/// Runs a command and captures stdout. Used only for `say -v '?'`.
Result<std::string> installed_voice_listing() {
    int pipe_fds[2];
    if (::pipe(pipe_fds) != 0) {
        return Result<std::string>::fail(ErrorCode::kIo, "无法检查本机语音");
    }
    posix_spawn_file_actions_t actions;
    int error = ::posix_spawn_file_actions_init(&actions);
    pid_t pid;
    if (error == 0) {
        error = ::posix_spawn_file_actions_addclose(&actions, pipe_fds[0]);
        if (error == 0) {
            error = ::posix_spawn_file_actions_adddup2(&actions, pipe_fds[1], STDOUT_FILENO);
        }
        if (error == 0) {
            error = ::posix_spawn_file_actions_addclose(&actions, pipe_fds[1]);
        }
        if (error == 0) {
            error = spawn_say(pid, {kSayPath, "-v", "?"}, &actions);
        }
        ::posix_spawn_file_actions_destroy(&actions);
    }
    ::close(pipe_fds[1]);
    if (error != 0) {
        ::close(pipe_fds[0]);
        return Result<std::string>::fail(ErrorCode::kIo, "无法检查本机语音");
    }
    std::string output;
    char buffer[4096];
    while (true) {
        const ssize_t read = ::read(pipe_fds[0], buffer, sizeof(buffer));
        if (read < 0 && errno == EINTR) {
            continue;
        }
        if (read <= 0) {
            break;
        }
        output.append(buffer, static_cast<std::size_t>(read));
    }
    ::close(pipe_fds[0]);
    if (!wait_for_say(pid)) {
        return Result<std::string>::fail(ErrorCode::kIo, "无法检查本机语音");
    }
    return Result<std::string>::ok(std::move(output));
}

/// Voices that read English clearly and ship with macOS. Novelty voices are
/// deliberately not preferred, but any installed en_* voice is acceptable.
constexpr const char* kPreferredVoices[] = {
    "Samantha", "Alex", "Daniel", "Karen", "Moira", "Tessa", "Fiona", "Ava",
    "Allison", "Susan", "Tom", "Eddy", "Flo", "Reed", "Rocko", "Sandy",
    "Shelley", "Albert", "Fred", "Kathy", "Vicki", "Victoria", "Ralph",
};

std::string pick_english_voice(const std::string& listing) {
    std::vector<std::string> english;
    std::size_t start = 0;
    while (start <= listing.size()) {
        const std::size_t end = listing.find('\n', start);
        const std::string line = listing.substr(
            start, end == std::string::npos ? std::string::npos : end - start);
        const std::size_t locale = line.find(" en_");
        if (locale != std::string::npos) {
            const std::string name = trim(line.substr(0, locale));
            if (!name.empty()) {
                english.push_back(name);
            }
        }
        if (end == std::string::npos) {
            break;
        }
        start = end + 1;
    }
    for (const char* preferred : kPreferredVoices) {
        if (std::find(english.begin(), english.end(), preferred) != english.end()) {
            return preferred;
        }
    }
    return english.empty() ? std::string() : english.front();
}

std::string english_voice() {
    static std::mutex mutex;
    static std::optional<std::string> cached;
    static std::chrono::steady_clock::time_point checked_at;
    std::lock_guard<std::mutex> lock(mutex);
    const auto now = std::chrono::steady_clock::now();
    if (cached && now - checked_at < std::chrono::seconds(5)) {
        return *cached;
    }
    auto listing = installed_voice_listing();
    cached = listing ? pick_english_voice(*listing) : std::string();
    checked_at = now;
    return *cached;
}

bool available() {
    return !english_voice().empty();
}

Result<std::string> synthesize(const std::string& text, const std::string& output_path) {
    if (trim(text).empty()) {
        return Result<std::string>::fail(ErrorCode::kInvalidArgument, "卡片没有可朗读的单词");
    }
    const std::string voice = english_voice();
    if (voice.empty()) {
        return Result<std::string>::fail(ErrorCode::kNotFound, "本机没有可用的英文语音");
    }
    std::error_code ignored;
    fs::remove(output_path, ignored);

    // macOS defaults to LPCM even in an M4A file. Android's MediaPlayer
    // supports AAC in this container.
    const std::vector<std::string> args = {
        kSayPath, "-v", voice, "-o", output_path, "--file-format=m4af", "--data-format=aac",
        "--", text,
    };
    pid_t pid;
    if (spawn_say(pid, args) != 0 || !wait_for_say(pid)) {
        return Result<std::string>::fail(ErrorCode::kIo, "本机语音合成失败");
    }
    if (fs::file_size(output_path, ignored) == 0 || ignored) {
        return Result<std::string>::fail(ErrorCode::kIo, "本机语音没有生成音频");
    }
    return Result<std::string>::ok(output_path);
}

SpeechProvider platform_provider() {
    SpeechProvider provider;
    provider.available = available;
    provider.synthesize = synthesize;
    provider.extension = ".m4a";
    provider.mime = "audio/mp4";
    provider.cache_tag = "macos-say-v1";
    return provider;
}

#else

SpeechProvider platform_provider() {
    return {};
}

#endif

}  // namespace

SpeechProvider default_speech_provider() {
    static const SpeechProvider provider = platform_provider();
    return provider;
}

}  // namespace ws

#endif
