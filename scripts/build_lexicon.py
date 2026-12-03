#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Build TootSpeak/Resources/Lexicon/lexicon.json: an offline English-Chinese dictionary
for tap-to-lookup on any imported material, extracted from ECDICT
(https://github.com/skywind3000/ECDICT, MIT License). It keeps every headword that is
reasonably common (BNC / COCA frequency rank, exam lists, Oxford 3000, Collins stars)
plus a map from inflected forms to their lemma.

  curl -L -o /path/to/ecdict.csv https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv
  python3 scripts/build_lexicon.py --ecdict /path/to/ecdict.csv

Output shape (compact keys keep the bundle small):
  {"source": ..., "license": ..., "entries": {"go": {"p": "ɡəʊ", "t": ["..."]}, ...}, "forms": {"went": "go", ...}}
  p = phonetic (IPA), t = up to 3 Chinese sense lines, l = lemma (inflected headwords),
  x = exam/level tags (e.g. "cet4 ielts"), o = 1 when in the Oxford 3000
"""

import argparse
import csv
import json
import os
import re
import sys

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_PATH = os.path.join(REPO_ROOT, "TootSpeak/Resources/Lexicon/lexicon.json")

MAX_SENSE_LINES = 3
MAX_RANK = 40000  # BNC / COCA frequency rank cut-off for headwords without other signals
# Known errors in ECDICT's phonetic field
PHONETIC_OVERRIDES = {"shut": "ʃʌt"}
MAX_LINE_CHARS = 72


def is_common(row: dict) -> bool:
    word = row["word"]
    if not re.fullmatch(r"[A-Za-z]+(?:[-'][A-Za-z]+)*", word):
        return False
    def rank(key):
        try:
            return int(row[key] or 0)
        except ValueError:
            return 0
    return (0 < rank("frq") <= MAX_RANK or 0 < rank("bnc") <= MAX_RANK or bool(row["tag"].strip())
            or row["oxford"].strip() == "1" or rank("collins") > 0)


def inflections(exchange: str) -> list:
    out = []
    for part in exchange.split("/"):
        kind, _, value = part.partition(":")
        if kind in {"p", "d", "i", "3", "s", "r", "t"} and value:
            out.append(value.strip().lower())
    return out


OLD_DJ_DIPHTHONGS = [("єә", "eə"), ("εə", "eə"), ("ei", "eɪ"), ("ai", "aɪ"), ("au", "aʊ"), ("əu", "əʊ"),
                     ("oʊ", "əʊ"), ("ou", "əʊ"), ("ɔi", "ɔɪ"), ("ɒi", "ɔɪ"), ("iə", "ɪə"), ("uə", "ʊə")]


def normalize_phonetic(p: str) -> str:
    p = p.strip().strip("/")
    # Several variants squeezed into one field ("puə. pɒː", "ˈkɒndʌkt, -dəkt"): keep the first
    p = re.split(r"[;；]|[.,]\s|\s{2,}", p)[0].strip()
    if not p:
        return ""
    # ECDICT mixes notations: ASCII stress/length marks and look-alike letters -> IPA
    p = p.replace("'", "ˈ").replace(",", "ˌ").replace(":", "ː")
    p = re.sub(r"^\.|(?<=[ˈ\s])\.|\.(?=\w)", "ˌ", p)
    p = (p.replace("ә", "ə").replace("ɵ", "ə").replace("є", "ε")
          .replace("g", "ɡ").replace("^", "ɡ"))
    # Old Daniel Jones / American symbols -> modern British (Gimson, as in OALD)
    for old, new in OLD_DJ_DIPHTHONGS:
        p = p.replace(old, new)
    p = re.sub(r"i(?!ː)", "ɪ", p)
    p = re.sub(r"u(?![ːə])", "ʊ", p)
    p = re.sub(r"ɔ(?![ːɪ])", "ɒ", p)
    p = p.replace("ɒː", "ɔː").replace("əː", "ɜː").replace("ε", "e").replace("ɛ", "e").replace("ɚ", "ə")
    p = re.sub(r"\\+ː", "ɜː", p)
    # happY vowel: final /ɪ/ is written /i/ (but not the second half of eɪ/aɪ/ɔɪ)
    p = re.sub(r"(?<![eaɔ])ɪ(?=$|\s)", "i", p)
    return p


def sense_lines(translation: str) -> list:
    lines = []
    for raw in translation.replace("\\n", "\n").split("\n"):
        line = raw.strip()
        if not line or line.startswith("[网络]") or line.startswith("[人名]") or line.startswith("[地名]"):
            continue
        if len(line) > MAX_LINE_CHARS:
            cut = line[:MAX_LINE_CHARS]
            line = cut[: cut.rfind("；")] if "；" in cut else cut
        lines.append(line)
        if len(lines) >= MAX_SENSE_LINES:
            break
    if not lines:
        # Only web senses available: keep the first one
        for raw in translation.replace("\\n", "\n").split("\n"):
            if raw.strip():
                lines.append(raw.strip()[:MAX_LINE_CHARS])
                break
    return lines


def american_spellings(word: str) -> list:
    out = []
    for pattern, repl in [(r"tre$", "ter"), (r"tres$", "ters"), (r"our", "or"), (r"ise", "ize"), (r"isation", "ization"),
                          (r"yse", "yze"), (r"ll(ed|ing|er)$", r"l\1"), (r"ogue$", "og"), (r"ence$", "ense")]:
        v = re.sub(pattern, repl, word)
        if v != word:
            out.append(v)
    return out


def lemma_of(exchange: str) -> str:
    for part in exchange.split("/"):
        if part.startswith("0:"):
            return part[2:].strip().lower()
    return ""


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--ecdict", required=True, help="path to ecdict.csv")
    args = ap.parse_args()

    csv.field_size_limit(sys.maxsize)
    rows: dict = {}
    us_phonetic: dict = {}
    with open(args.ecdict, encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            key = row["word"].strip().lower()
            if row["phonetic"].strip():
                us_phonetic.setdefault(key, row["phonetic"])
            if not is_common(row):
                continue
            # Prefer the lower-case headword when both "Polish" and "polish" exist
            if key in rows and row["word"] != key:
                continue
            rows[key] = row

    entries, forms = {}, {}
    for key, row in rows.items():
        phonetic = row["phonetic"]
        if not phonetic.strip():
            # British spellings often lack a phonetic in ECDICT; borrow it from the American headword
            phonetic = next((us_phonetic[v] for v in american_spellings(key) if v in us_phonetic), "")
        lines = sense_lines(row["translation"])
        if not lines:
            continue
        entry = {"p": PHONETIC_OVERRIDES.get(key) or normalize_phonetic(phonetic), "t": lines}
        lemma = lemma_of(row["exchange"])
        if lemma and lemma != key:
            entry["l"] = lemma
        tags = " ".join(t for t in row["tag"].split() if t in {"zk", "gk", "cet4", "cet6", "ky", "ielts", "toefl", "gre"})
        if tags:
            entry["x"] = tags
        if row["oxford"].strip() == "1":
            entry["o"] = 1
        entries[key] = entry
        for form in inflections(row["exchange"]):
            if form != key:
                forms.setdefault(form, key)
    forms = {f: l for f, l in forms.items() if f not in entries}

    os.makedirs(os.path.dirname(OUT_PATH), exist_ok=True)
    out = {
        "source": "ECDICT https://github.com/skywind3000/ECDICT",
        "license": open(os.path.join(REPO_ROOT, "scripts/licenses/ECDICT-LICENSE.txt"), encoding="utf-8").read(),
        "entries": dict(sorted(entries.items())),
        "forms": dict(sorted(forms.items())),
    }
    with open(OUT_PATH, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    print(f"Wrote {OUT_PATH} ({os.path.getsize(OUT_PATH) / 1024 / 1024:.1f} MB): "
          f"{len(entries)} headwords, {len(forms)} inflected forms")
    return 0


if __name__ == "__main__":
    sys.exit(main())
