#include <iostream>
#include <optional>
#include <string>
#include <vector>

#include "wordsprout/app/core.h"

namespace {

void print_usage() {
    std::cout << "wscli — WordSprout core development tool\n\n"
                 "Usage:\n"
                 "  wscli --data <dir> profiles\n"
                 "  wscli --data <dir> create-profile <name> <child|adult>\n"
                 "  wscli --data <dir> create-group <profile-id> <name>\n"
                 "  wscli --data <dir> groups <profile-id>\n"
                 "  wscli --data <dir> add-card <profile-id> <group-id> <term> [meaning]\n"
                 "  wscli --data <dir> cards <profile-id> [group-id]\n"
                 "  wscli --data <dir> home <profile-id> <group-id>\n";
}

}  // namespace

int main(int argc, char** argv) {
    std::string data;
    std::string command;
    std::vector<std::string> args;
    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--data" && i + 1 < argc) {
            data = argv[++i];
        } else if (arg == "--help" || arg == "-h") {
            print_usage();
            return 0;
        } else if (command.empty()) {
            command = arg;
        } else {
            args.push_back(arg);
        }
    }
    if (data.empty() || command.empty()) {
        print_usage();
        return 2;
    }

    ws::CoreOptions options;
    options.data_root = data;
    auto core = ws::Core::open(std::move(options));
    if (!core) {
        std::cerr << "error: " << core.error().message << " (" << core.error().detail << ")\n";
        return 1;
    }

    if (command == "profiles") {
        auto profiles = (*core)->profiles();
        if (!profiles) {
            std::cerr << profiles.error().message << "\n";
            return 1;
        }
        for (const auto& summary : *profiles) {
            std::cout << summary.profile.id << "\t" << summary.profile.name << "\t"
                      << ws::to_string(summary.profile.mode) << "\tgroups="
                      << summary.group_count << "\tcards=" << summary.card_count << "\n";
        }
        return 0;
    }
    if (command == "create-profile" && args.size() == 2) {
        auto mode = ws::profile_mode_from_string(args[1]);
        if (!mode) {
            std::cerr << "mode must be child or adult\n";
            return 2;
        }
        auto profile = (*core)->create_profile(args[0], "🌱", *mode);
        if (!profile) {
            std::cerr << profile.error().message << "\n";
            return 1;
        }
        std::cout << profile->id << "\n";
        return 0;
    }
    if (command == "create-group" && args.size() == 2) {
        auto group = (*core)->create_group(args[0], args[1]);
        if (!group) {
            std::cerr << group.error().message << "\n";
            return 1;
        }
        std::cout << group->id << "\n";
        return 0;
    }
    if (command == "groups" && args.size() == 1) {
        auto groups = (*core)->groups(args[0], true);
        if (!groups) {
            std::cerr << groups.error().message << "\n";
            return 1;
        }
        for (const auto& summary : *groups) {
            std::cout << summary.group.id << "\t" << summary.group.name << "\tcards="
                      << summary.card_count << "\tdue=" << summary.due_count
                      << (summary.group.archived_at ? "\tarchived" : "") << "\n";
        }
        return 0;
    }
    if (command == "add-card" && args.size() >= 3) {
        ws::CardDraft draft;
        draft.group_id = args[1];
        draft.term = args[2];
        draft.meaning_zh = args.size() > 3 ? args[3] : "测试";
        auto card = (*core)->add_card(args[0], draft);
        if (!card) {
            std::cerr << card.error().message << "\n";
            return 1;
        }
        std::cout << card->card.id << "\t" << card->card.term << "\n";
        return 0;
    }
    if (command == "cards" && !args.empty()) {
        ws::CardQuery query;
        query.limit = 200;
        auto cards = (*core)->cards(args[0],
                                    args.size() > 1 ? std::optional<std::string>(args[1])
                                                    : std::nullopt,
                                    query);
        if (!cards) {
            std::cerr << cards.error().message << "\n";
            return 1;
        }
        for (const auto& view : *cards) {
            std::cout << view.card.id << "\t" << view.card.term << "\t" << view.card.meaning_zh
                      << "\t" << ws::to_string(view.stage) << "\t"
                      << (view.usable ? "usable" : "unusable") << "\n";
        }
        return 0;
    }
    if (command == "home" && args.size() == 2) {
        auto summary = (*core)->home(args[0], args[1]);
        if (!summary) {
            std::cerr << summary.error().message << "\n";
            return 1;
        }
        std::cout << "due=" << summary->due_count << " new=" << summary->available_new_count
                  << " batch=" << summary->batch_size << " minutes=" << summary->estimated_minutes
                  << "\n";
        return 0;
    }

    print_usage();
    return 2;
}
