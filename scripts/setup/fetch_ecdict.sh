#!/usr/bin/env bash
# Builds the trimmed, read-only ECDICT database shipped with WordSprout.
#
# The source is the official ECDICT 1.0.28 SQLite release. We keep the common
# core (frequency / Oxford / exam-tagged headwords) plus their inflections,
# drop the 2M multi-word phrases the single-word form cannot query, and build
# a Chinese -> English reverse index. The generated database is a build
# artifact: it is ignored by git and must be attached to the app bundle.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ECDICT_RELEASE_URL="https://github.com/skywind3000/ECDICT/releases/download/1.0.28"
ZIP="${ECDICT_ZIP:-$ROOT/.tooling/ecdict-sqlite-28.zip}"
URL="${ECDICT_URL:-$ECDICT_RELEASE_URL/ecdict-sqlite-28.zip}"
SOURCE_DB="$ROOT/.tooling/ecdict/stardict.db"
OUT_DIR="$ROOT/resources/ecdict"
OUT_DB="$OUT_DIR/ecdict.sqlite"

mkdir -p "$(dirname "$ZIP")" "$ROOT/.tooling/ecdict" "$OUT_DIR"

if [[ ! -f "$ZIP" ]]; then
    echo "Downloading ECDICT 1.0.28 from $URL"
    partial="$ZIP.part"
    rm -f "$partial"
    curl -fL --retry 3 --retry-delay 2 -o "$partial" "$URL"
    mv "$partial" "$ZIP"
fi
if [[ ! -s "$ZIP" ]]; then
    echo "error: $ZIP is empty" >&2
    exit 1
fi

echo "Verifying $ZIP"
if [[ -z "${ECDICT_URL:-}" ]]; then
    "${ECDICT_PYTHON:-python3}" - "$ZIP" <<'CHECK'
import hashlib, sys
with open(sys.argv[1], "rb") as archive:
    digest = hashlib.sha256()
    for block in iter(lambda: archive.read(1024 * 1024), b""):
        digest.update(block)
if digest.hexdigest() != "ea01f76a3b3351021ce47077e89234465cc9441c8793054495320d06c0c3f3f6":
    sys.exit("Unexpected ECDICT archive SHA-256")
CHECK
fi
if ! unzip -t "$ZIP" >/dev/null; then
    echo "error: $ZIP is corrupt or the download is incomplete; remove it and retry" >&2
    exit 1
fi

if [[ ! -f "$SOURCE_DB" || "$SOURCE_DB" -ot "$ZIP" ]]; then
    echo "Extracting stardict.db"
    unzip -o -q "$ZIP" stardict.db -d "$ROOT/.tooling/ecdict"
    touch "$SOURCE_DB"
fi

tmp_db="$OUT_DB.tmp.$$"
trap 'rm -f "$tmp_db"' EXIT

echo "Trimming ECDICT into resources/ecdict/ecdict.sqlite"
"${ECDICT_PYTHON:-python3}" - "$SOURCE_DB" "$tmp_db" <<'PY'
import os
import re
import sqlite3
import sys

source_path, output_path = sys.argv[1], sys.argv[2]
if os.path.exists(output_path):
    os.remove(output_path)

target = sqlite3.connect(output_path)
target.execute("PRAGMA journal_mode = OFF")
target.execute("PRAGMA synchronous = OFF")
target.execute("PRAGMA temp_store = MEMORY")
target.execute("PRAGMA cache_size = -65536")
target.execute("ATTACH DATABASE ? AS src", (source_path,))

target.execute(
    "CREATE TABLE stardict ("
    "word TEXT NOT NULL, "
    "phonetic TEXT, "
    "translation TEXT, "
    "definition TEXT)"
)

# Keep the common core: entries with a Collins/Oxford flag, a corpus rank or an
# exam tag. Everything else in the 3.4M-row source is long-tail terminology
# (and 60% of the source is multi-word phrases the single-word form forbids).
base_rows = target.execute(
    "SELECT word, exchange, collins, oxford, bnc, frq FROM src.stardict "
    "WHERE word IS NOT NULL AND word <> '' AND ("
    "collins > 0 OR bnc > 0 OR frq > 0 OR oxford > 0 "
    "OR (tag IS NOT NULL AND tag <> ''))"
).fetchall()
base = {row[0].lower() for row in base_rows}

# Prefer the lowercase spelling when ECDICT carries both BANK and bank.
preferred = {}
for word, *_ in base_rows:
    lower = word.lower()
    if lower not in preferred or word == lower:
        preferred[lower] = word

# Add inflections of the core words. The frequency columns only exist on the
# lemma, so without this pass lookups for went/mice/feet/children regress.
forms = set()
for word, exchange, *_ in base_rows:
    if not exchange:
        continue
    for part in exchange.split('/'):
        key, sep, value = part.partition(':')
        if sep and key in ('p', 'd', 'i', '3', 's', 'r', 't'):
            value = value.strip().lower()
            if value and value != word.lower():
                forms.add(value)

# Some irregular forms (were, gotten) are not listed on the lemma; they point
# back with exchange "0:<lemma>" instead.
for word, exchange in target.execute(
        "SELECT word, exchange FROM src.stardict "
        "WHERE exchange IS NOT NULL AND exchange <> '' AND exchange LIKE '%0:%'"):
    for part in exchange.split('/'):
        key, sep, value = part.partition(':')
        if sep and key == '0' and value.strip().lower() in base:
            forms.add(word.lower())
            break

keep = base | forms
target.execute("CREATE TEMP TABLE keep(word TEXT PRIMARY KEY)")
target.executemany("INSERT OR IGNORE INTO keep VALUES (?)",
                   ((word,) for word in keep))
target.execute(
    "INSERT INTO stardict "
    "SELECT s.word, s.phonetic, s.translation, s.definition "
    "FROM src.stardict s JOIN keep k ON lower(s.word) = k.word "
    "WHERE s.word NOT LIKE '% %'"
)
target.execute("CREATE INDEX idx_stardict_word ON stardict(word COLLATE NOCASE)")
# The reverse index stores exact headword spellings, so give the join a BINARY
# index instead of scanning every headword for each Chinese term.
target.execute("CREATE INDEX idx_stardict_word_exact ON stardict(word)")

# Chinese -> English reverse index. Only lemmas (not inflections) are indexed,
# and each candidate keeps a popularity rank so the UI sees bank before lombard.
target.execute(
    "CREATE TABLE stardict_cn ("
    "term TEXT NOT NULL, word TEXT NOT NULL, rank INTEGER NOT NULL, "
    "PRIMARY KEY (term, word))"
)
target.execute("CREATE INDEX idx_stardict_cn_term ON stardict_cn(term, rank)")

cjk = re.compile(
    r'[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U0002fa1f]')
pos_marker = re.compile(r'^\s*(?:\[[^\]]{0,24}\]|[A-Za-z]{1,6}\.)\s*')
parenthetical = re.compile(r'[（(][^）)]*[）)]')
separator = re.compile(r'[;；,，、/\\|]+')
trim_chars = (
    ' \t\r\n。．.!！?？:：;；,，、()（）[]【】<>《》'
    '"“”\'‘’·…—–-'
)


def popularity(collins, oxford, bnc, frq):
    # Lower sorts first: Collins/Oxford entries, then corpus ranks.
    return ((0 if collins else 1_000_000)
            + (0 if oxford else 100_000)
            + (bnc if bnc is not None else 99_999)
            + (frq if frq is not None else 99_999))


seen = set()
rows = []
for word, translation, collins, oxford, bnc, frq in target.execute(
        "SELECT s.word, s.translation, s.collins, s.oxford, s.bnc, s.frq "
        "FROM src.stardict s JOIN keep k ON lower(s.word) = k.word "
        "WHERE s.word NOT LIKE '% %' AND s.translation IS NOT NULL "
        "AND s.translation <> '' AND (s.collins > 0 OR s.bnc > 0 "
        "OR s.frq > 0 OR s.oxford > 0 OR (s.tag IS NOT NULL AND s.tag <> '')) "
        "AND (s.exchange IS NULL OR s.exchange = '' "
        "OR s.exchange NOT LIKE '%0:%')"):
    rank = popularity(collins, oxford, bnc, frq)
    lower = word.lower()
    preferred_word = preferred.get(lower, word)
    for line in translation.splitlines():
        line = parenthetical.sub('', pos_marker.sub('', line.strip()))
        for piece in separator.split(line):
            term = parenthetical.sub('', pos_marker.sub('', piece.strip()))
            term = term.strip(trim_chars)
            if not term or len(term) > 20 or not cjk.search(term):
                continue
            key = (term, lower)
            if key in seen:
                continue
            seen.add(key)
            rows.append((term, preferred_word, rank))

target.executemany("INSERT OR IGNORE INTO stardict_cn VALUES (?, ?, ?)", rows)
target.commit()

count = target.execute("SELECT count(*) FROM stardict").fetchone()[0]
terms = target.execute("SELECT count(*) FROM stardict_cn").fetchone()[0]
target.execute("DETACH DATABASE src")
target.close()

print(f"ECDICT entries: {count:,}")
print(f"Chinese reverse terms: {terms:,}")
print(f"Output size: {os.path.getsize(output_path):,} bytes")
PY

mv "$tmp_db" "$OUT_DB"
trap - EXIT
echo "Wrote $OUT_DB"

# The release archive normally contains only stardict.db, but copy a license or
# readme when one is present. Do not overwrite our own README.md.
while IFS= read -r entry; do
    [[ -z "$entry" ]] && continue
    base="$(basename "$entry")"
    lower="$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')"
    case "$lower" in
        readme*) dest="ECDICT-$base" ;;
        *) dest="$base" ;;
    esac
    unzip -p "$ZIP" "$entry" >"$OUT_DIR/$dest"
    echo "Copied $entry -> resources/ecdict/$dest"
done < <(unzip -Z1 "$ZIP" | grep -iE '(^|/)(readme|license|copying)(\.[[:alnum:]]+)?$' || true)

if [[ ! -f "$OUT_DIR/README.md" ]]; then
    echo "warning: resources/ecdict/README.md is missing" >&2
fi
