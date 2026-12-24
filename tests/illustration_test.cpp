#include <catch_amalgamated.hpp>

#include <filesystem>
#include <string>

#include "nlohmann/json.hpp"
#include "wordsprout/c_api/wordsprout.h"
#include "wordsprout/common/ids.h"
#include "wordsprout/common/result.h"

namespace fs = std::filesystem;
using json = nlohmann::json;

namespace {

class TempDir {
public:
    TempDir() {
        path_ = fs::current_path() / (".illustration-test-" + ws::new_uuid_v7());
        fs::create_directories(path_);
    }
    ~TempDir() {
        std::error_code ignored;
        fs::remove_all(path_, ignored);
    }
    const fs::path& path() const { return path_; }

private:
    fs::path path_;
};

struct CallResult {
    bool ok = false;
    json value;
    WsError error{};
};

CallResult call(WsCore* core, const std::string& method, const json& request) {
    CallResult result;
    const std::string payload = request.dump();
    char* output = ws_core_call(core, method.c_str(), payload.c_str(), &result.error);
    if (output != nullptr) {
        result.ok = true;
        result.value = json::parse(output, nullptr, false);
        ws_string_free(output);
    }
    return result;
}

}  // namespace

TEST_CASE("illustration settings default to OpenAI and persist a provider", "[illustration]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.4.0-test", &error);
    REQUIRE(core != nullptr);

    auto initial = call(core, "illustration.config", json::object());
    REQUIRE(initial.ok);
    CHECK(initial.value["provider"] == "openai");
    CHECK(initial.value["model"] == "gpt-image-1");
    CHECK(initial.value["base_url"] == "");
    CHECK(initial.value["default_provider"] == "openai");
    CHECK(initial.value["default_model"] == "gpt-image-1");
    // The API key is never part of the core response.
    CHECK_FALSE(initial.value.contains("api_key"));
    CHECK_FALSE(initial.value.contains("apiKey"));

    auto minimax = call(core, "illustration.configure",
                        {{"provider", "minimax"},
                         {"model", "  MiniMax-H3-Image-Highspeed  "},
                         {"base_url", "https://ignored.example/v1/images/generations"}});
    REQUIRE(minimax.ok);
    CHECK(minimax.value["provider"] == "minimax");
    CHECK(minimax.value["model"] == "MiniMax-H3-Image-Highspeed");
    // Presets use a fixed endpoint, so a supplied override is dropped.
    CHECK(minimax.value["base_url"] == "");
    CHECK(minimax.value["default_model"] == "MiniMax-H3-Image");
    CHECK_FALSE(minimax.value.contains("api_key"));

    ws_core_close(core);
    core = ws_core_open(dir.path().string().c_str(), "1.4.0-test", &error);
    REQUIRE(core != nullptr);
    auto reopened = call(core, "illustration.config", json::object());
    REQUIRE(reopened.ok);
    CHECK(reopened.value["provider"] == "minimax");
    CHECK(reopened.value["model"] == "MiniMax-H3-Image-Highspeed");
    CHECK(reopened.value["default_model"] == "MiniMax-H3-Image");
    ws_core_close(core);
}

TEST_CASE("illustration custom provider stores only a full HTTPS endpoint",
          "[illustration]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.4.0-test", &error);
    REQUIRE(core != nullptr);

    auto custom = call(core, "illustration.configure",
                       {{"provider", "custom"},
                        {"model", "my-image-model"},
                        {"base_url",
                         "  https://images.example.com:8443/v1/images/generations?api-version=1  "}});
    REQUIRE(custom.ok);
    CHECK(custom.value["provider"] == "custom");
    CHECK(custom.value["model"] == "my-image-model");
    CHECK(custom.value["base_url"] ==
          "https://images.example.com:8443/v1/images/generations?api-version=1");
    CHECK(custom.value["default_model"] == "gpt-image-1");

    // Changing only the model keeps the saved custom endpoint.
    auto model_only = call(core, "illustration.configure", {{"model", "second-model"}});
    REQUIRE(model_only.ok);
    CHECK(model_only.value["provider"] == "custom");
    CHECK(model_only.value["base_url"] ==
          "https://images.example.com:8443/v1/images/generations?api-version=1");

    ws_core_close(core);
    core = ws_core_open(dir.path().string().c_str(), "1.4.0-test", &error);
    REQUIRE(core != nullptr);
    auto reopened = call(core, "illustration.config", json::object());
    REQUIRE(reopened.ok);
    CHECK(reopened.value["provider"] == "custom");
    CHECK(reopened.value["base_url"] ==
          "https://images.example.com:8443/v1/images/generations?api-version=1");
    ws_core_close(core);
}

TEST_CASE("illustration settings reject unknown providers and malformed values",
          "[illustration]") {
    TempDir dir;
    WsError error{};
    WsCore* core = ws_core_open(dir.path().string().c_str(), "1.4.0-test", &error);
    REQUIRE(core != nullptr);

    auto unknown = call(core, "illustration.configure",
                        {{"provider", "some-other-service"},
                         {"model", "gpt-image-1"}});
    CHECK_FALSE(unknown.ok);
    CHECK(unknown.error.code == static_cast<int>(ws::ErrorCode::kInvalidArgument));

    const std::string too_long(101, 'm');
    for (const std::string& model : {std::string{}, std::string("   "), too_long,
                                     std::string("gpt image"), std::string("gpt\nimage")}) {
        auto rejected = call(core, "illustration.configure",
                             {{"provider", "openai"}, {"model", model}});
        CHECK_FALSE(rejected.ok);
        CHECK(rejected.error.code == static_cast<int>(ws::ErrorCode::kInvalidArgument));
    }
    auto missing = call(core, "illustration.configure", json::object());
    CHECK_FALSE(missing.ok);
    CHECK(missing.error.code == static_cast<int>(ws::ErrorCode::kInvalidArgument));

    for (const std::string& url :
         {std::string{}, std::string("   "), std::string("http://images.example.com/v1/images/generations"),
          std::string("https://"), std::string("https:///v1/images/generations"),
          std::string("https://images.example.com/v1/images generations"),
          std::string("https://user:pass@images.example.com/v1/images/generations"),
          std::string("https://images.example.com/v1/images/generations#frag"),
          "https://" + std::string(500, 'a')}) {
        auto rejected = call(core, "illustration.configure",
                             {{"provider", "custom"},
                              {"model", "my-image-model"},
                              {"base_url", url}});
        CHECK_FALSE(rejected.ok);
        CHECK(rejected.error.code == static_cast<int>(ws::ErrorCode::kInvalidArgument));
    }

    auto unchanged = call(core, "illustration.config", json::object());
    REQUIRE(unchanged.ok);
    CHECK(unchanged.value["provider"] == "openai");
    CHECK(unchanged.value["model"] == "gpt-image-1");
    CHECK(unchanged.value["base_url"] == "");

    // Omitting the provider keeps the current choice, so an older client that
    // only sends a model cannot silently reset a MiniMax setup.
    auto minimax = call(core, "illustration.configure",
                        {{"provider", "minimax"}, {"model", "MiniMax-H3-Image"}});
    REQUIRE(minimax.ok);
    auto legacy_shape = call(core, "illustration.configure", {{"model", "MiniMax-H3-Image"}});
    REQUIRE(legacy_shape.ok);
    CHECK(legacy_shape.value["provider"] == "minimax");

    auto unknown_method = call(core, "illustration.unknown", json::object());
    CHECK_FALSE(unknown_method.ok);
    CHECK(unknown_method.error.code == static_cast<int>(ws::ErrorCode::kNotFound));
    ws_core_close(core);
}
