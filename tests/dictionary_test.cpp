#include <catch_amalgamated.hpp>

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include "wordsprout/common/ids.h"
#include "wordsprout/infra/database.h"
#include "wordsprout/infra/dictionary.h"

using namespace ws;
namespace fs = std::filesystem;

namespace {

class TempDictionary {
public:
    TempDictionary() {
        root_ = fs::current_path() / (".dictionary-test-" + new_uuid_v7());
        fs::create_directories(root_);
    }
    ~TempDictionary() {
        std::error_code ignored;
        fs::remove_all(root_, ignored);
    }

    std::string path(const std::string& name = "ecdict.sqlite") const {
        return (root_ / name).string();
    }
    const fs::path& root() const { return root_; }

private:
    fs::path root_;
};

void create_fixture(const std::string& path) {
    auto db = Database::open(path);
    REQUIRE(db.has_value());
    REQUIRE(db->exec(
                    "CREATE TABLE stardict ("
                    "word TEXT NOT NULL, phonetic TEXT, translation TEXT, definition TEXT)")
                .has_value());

    REQUIRE(db->exec(
                    "CREATE TABLE stardict_cn ("
                    "term TEXT NOT NULL, word TEXT NOT NULL, rank INTEGER NOT NULL)")
                .has_value());

    auto insert = db->prepare(
        "INSERT INTO stardict(word, phonetic, translation, definition) VALUES(?, ?, ?, ?)");
    REQUIRE(insert.has_value());

    const auto add = [&](const std::string& word, const std::string& phonetic,
                         const std::string& translation, const std::string& definition) {
        REQUIRE(insert->reset().has_value());
        REQUIRE(insert->bind(1, word).has_value());
        REQUIRE(insert->bind(2, phonetic).has_value());
        REQUIRE(insert->bind(3, translation).has_value());
        REQUIRE(insert->bind(4, definition).has_value());
        auto step = insert->step();
        REQUIRE(step.has_value());
        REQUIRE_FALSE(*step);
    };

    add("bank", "bæŋk", "n. 银行, 堤, 岸\n[医] 库",
        "n. a financial institution\nv. to deposit money");
    add("BANK", "bæŋk", "n. 大写 BANK 词条", "");
    add("penguin", "'pengwin", "n. 企鹅, 空军地勤人员",
        "n. a flightless bird of the southern hemisphere");
    add("banker", "'bæŋkə", "n. 银行家", "");

    REQUIRE(db->exec("INSERT INTO stardict_cn(term, word, rank) VALUES"
                     "('银行', 'bank', 0),"
                     "('银行', 'banker', 1),"
                     "('银行家', 'banker', 2),"
                     "('企鹅', 'penguin', 0)")
                .has_value());
}

const DictionaryEntry* find_entry(const std::vector<DictionaryEntry>& entries,
                                  const std::string& word) {
    const auto found = std::find_if(entries.begin(), entries.end(),
                                    [&](const DictionaryEntry& entry) {
                                        return entry.word == word;
                                    });
    return found == entries.end() ? nullptr : &*found;
}

}  // namespace

TEST_CASE("dictionary lookup is case and whitespace insensitive", "[dictionary]") {
    TempDictionary temp;
    const std::string path = temp.path();
    create_fixture(path);

    auto dictionary = Dictionary::open(path);
    REQUIRE(dictionary.has_value());
    CHECK(dictionary->available());
    CHECK(dictionary->path() == path);
    CHECK(dictionary->unavailable_reason().empty());

    SECTION("trimmed lowercase input matches both case variants") {
        auto entries = dictionary->lookup(" \t bank \n");
        REQUIRE(entries.has_value());
        REQUIRE(entries->size() == 2);
        // ORDER BY word COLLATE NOCASE, word: binary order breaks the NOCASE tie.
        CHECK((*entries)[0].word == "BANK");
        CHECK((*entries)[1].word == "bank");

        const DictionaryEntry* bank = find_entry(*entries, "bank");
        REQUIRE(bank != nullptr);
        CHECK(bank->phonetic == "bæŋk");
        CHECK(bank->translation == "n. 银行, 堤, 岸\n[医] 库");
        CHECK(bank->definition ==
              "n. a financial institution\nv. to deposit money");
    }

    SECTION("uppercase and mixed-case input returns the same headwords") {
        auto upper = dictionary->lookup("BANK");
        REQUIRE(upper.has_value());
        REQUIRE(upper->size() == 2);
        CHECK((*upper)[0].word == "BANK");
        CHECK((*upper)[1].word == "bank");

        auto mixed = dictionary->lookup("\tBaNk  ");
        REQUIRE(mixed.has_value());
        REQUIRE(mixed->size() == 2);

        auto penguin = dictionary->lookup("  PENGUIN\t");
        REQUIRE(penguin.has_value());
        REQUIRE(penguin->size() == 1);
        CHECK((*penguin)[0].word == "penguin");
        CHECK((*penguin)[0].translation == "n. 企鹅, 空军地勤人员");
    }
}

TEST_CASE("dictionary lookup is exact and honours the limit", "[dictionary]") {
    TempDictionary temp;
    const std::string path = temp.path();
    create_fixture(path);

    auto dictionary = Dictionary::open(path);
    REQUIRE(dictionary.has_value());
    REQUIRE(dictionary->available());

    SECTION("no prefix or fuzzy matching") {
        auto prefix = dictionary->lookup("ban");
        REQUIRE(prefix.has_value());
        CHECK(prefix->empty());

        auto plural = dictionary->lookup("banks");
        REQUIRE(plural.has_value());
        CHECK(plural->empty());

        auto empty = dictionary->lookup("   ");
        REQUIRE(empty.has_value());
        CHECK(empty->empty());
    }

    SECTION("limit is clamped to 1..10") {
        auto one = dictionary->lookup("bank", 1);
        REQUIRE(one.has_value());
        REQUIRE(one->size() == 1);
        CHECK((*one)[0].word == "BANK");

        auto zero = dictionary->lookup("bank", 0);
        REQUIRE(zero.has_value());
        REQUIRE(zero->size() == 1);

        auto negative = dictionary->lookup("bank", -5);
        REQUIRE(negative.has_value());
        REQUIRE(negative->size() == 1);

        auto all = dictionary->lookup("bank", 10);
        REQUIRE(all.has_value());
        REQUIRE(all->size() == 2);

        auto default_limit = dictionary->lookup("bank");
        REQUIRE(default_limit.has_value());
        REQUIRE(default_limit->size() == 2);
    }
}

TEST_CASE("dictionary reverse lookup matches Chinese terms", "[dictionary]") {
    TempDictionary temp;
    const std::string path = temp.path();
    create_fixture(path);

    auto dictionary = Dictionary::open(path);
    REQUIRE(dictionary.has_value());
    REQUIRE(dictionary->available());
    CHECK(dictionary->supports_reverse());

    SECTION("exact term matches are ordered by popularity") {
        auto entries = dictionary->lookup_reverse(" 银行 ");
        REQUIRE(entries.has_value());
        REQUIRE(entries->size() == 2);
        CHECK((*entries)[0].word == "bank");
        CHECK((*entries)[0].phonetic == "bæŋk");
        CHECK((*entries)[0].translation == "n. 银行, 堤, 岸\n[医] 库");
        CHECK((*entries)[1].word == "banker");
    }

    SECTION("prefix terms add candidates and de-duplicate headwords") {
        auto entries = dictionary->lookup_reverse("银");
        REQUIRE(entries.has_value());
        REQUIRE(entries->size() == 2);
        CHECK((*entries)[0].word == "bank");
        CHECK((*entries)[1].word == "banker");
    }

    SECTION("another term and the limit") {
        auto penguin = dictionary->lookup_reverse("企鹅");
        REQUIRE(penguin.has_value());
        REQUIRE(penguin->size() == 1);
        CHECK((*penguin)[0].word == "penguin");

        auto one = dictionary->lookup_reverse("银行", 1);
        REQUIRE(one.has_value());
        REQUIRE(one->size() == 1);
        CHECK((*one)[0].word == "bank");

        auto zero = dictionary->lookup_reverse("银行", 0);
        REQUIRE(zero.has_value());
        REQUIRE(zero->size() == 1);
        CHECK((*zero)[0].word == "bank");
    }

    SECTION("empty and unknown terms yield no rows") {
        auto missing = dictionary->lookup_reverse("老虎");
        REQUIRE(missing.has_value());
        CHECK(missing->empty());

        auto empty = dictionary->lookup_reverse("   ");
        REQUIRE(empty.has_value());
        CHECK(empty->empty());
    }
}

TEST_CASE("dictionary degrades when the file is missing or invalid", "[dictionary]") {
    TempDictionary temp;

    SECTION("empty path") {
        auto dictionary = Dictionary::open("");
        REQUIRE(dictionary.has_value());
        CHECK_FALSE(dictionary->available());
        CHECK_FALSE(dictionary->unavailable_reason().empty());
        CHECK(dictionary->path().empty());

        auto entries = dictionary->lookup("bank");
        REQUIRE(entries.has_value());
        CHECK(entries->empty());
    }

    SECTION("missing file") {
        const std::string path = temp.path("missing.sqlite");
        auto dictionary = Dictionary::open(path);
        REQUIRE(dictionary.has_value());
        CHECK_FALSE(dictionary->available());
        CHECK(dictionary->unavailable_reason().find("不存在") != std::string::npos);
        CHECK(dictionary->path() == path);

        auto entries = dictionary->lookup("bank");
        REQUIRE(entries.has_value());
        CHECK(entries->empty());
    }

    SECTION("file is not SQLite") {
        const std::string path = temp.path("garbage.sqlite");
        {
            std::ofstream out(path, std::ios::binary);
            REQUIRE(out.good());
            out << "this is definitely not an ECDICT database\n";
        }
        auto dictionary = Dictionary::open(path);
        REQUIRE(dictionary.has_value());
        CHECK_FALSE(dictionary->available());
        CHECK_FALSE(dictionary->unavailable_reason().empty());
        auto entries = dictionary->lookup("bank");
        REQUIRE(entries.has_value());
        CHECK(entries->empty());
    }

    SECTION("valid SQLite without the stardict table") {
        const std::string path = temp.path("other.sqlite");
        {
            auto db = Database::open(path);
            REQUIRE(db.has_value());
            REQUIRE(db->exec("CREATE TABLE unrelated (id INTEGER PRIMARY KEY)").has_value());
        }
        auto dictionary = Dictionary::open(path);
        REQUIRE(dictionary.has_value());
        CHECK_FALSE(dictionary->available());
        CHECK(dictionary->unavailable_reason().find("stardict") != std::string::npos);
        auto entries = dictionary->lookup("bank");
        REQUIRE(entries.has_value());
        CHECK(entries->empty());
    }

    SECTION("path is a directory") {
        const std::string path = temp.path("folder");
        fs::create_directories(path);
        auto dictionary = Dictionary::open(path);
        REQUIRE(dictionary.has_value());
        CHECK_FALSE(dictionary->available());
        CHECK_FALSE(dictionary->unavailable_reason().empty());
        auto entries = dictionary->lookup("bank");
        REQUIRE(entries.has_value());
        CHECK(entries->empty());
    }
}

TEST_CASE("dictionary tolerates an ECDICT table with only required columns", "[dictionary]") {
    TempDictionary temp;
    const std::string path = temp.path();
    {
        auto db = Database::open(path);
        REQUIRE(db.has_value());
        REQUIRE(db->exec("CREATE TABLE stardict (word TEXT, translation TEXT)").has_value());
        REQUIRE(db->exec("INSERT INTO stardict(word, translation) VALUES('bank', 'n. 银行')")
                    .has_value());
    }

    auto dictionary = Dictionary::open(path);
    REQUIRE(dictionary.has_value());
    CHECK(dictionary->available());
    CHECK_FALSE(dictionary->supports_reverse());

    auto entries = dictionary->lookup("BANK");
    REQUIRE(entries.has_value());
    REQUIRE(entries->size() == 1);
    CHECK((*entries)[0].word == "bank");
    CHECK((*entries)[0].translation == "n. 银行");
    CHECK((*entries)[0].phonetic.empty());
    CHECK((*entries)[0].definition.empty());

    auto reverse = dictionary->lookup_reverse("银行");
    REQUIRE(reverse.has_value());
    CHECK(reverse->empty());
}
