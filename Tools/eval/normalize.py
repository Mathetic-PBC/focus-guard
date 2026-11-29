"""A deterministic normalizer for the free text of a subject line.

It undoes the cheap disguises: case, accents on Latin letters, full-width and
look-alike letters, common leetspeak, single letters held apart by spaces or
punctuation, and stretched letters. It is a variant under test, not part of
the app. Community names are left alone: they are identifiers, and a digit in
one is a digit.

What it costs is stated where it happens: a few ordinary tokens with a digit
between letters are rewritten too.
"""
import re
import unicodedata

from prodspec import split_line

# Latin letters that do not decompose into a base letter and an accent.
FOLD = {"ø": "o", "ß": "ss", "æ": "ae", "œ": "oe", "đ": "d", "ł": "l", "ı": "i", "ð": "d", "þ": "th"}

# Cyrillic and Greek letters that look like Latin ones. Applied only inside a
# token that also has ASCII letters, so text really written in those scripts
# is untouched.
LOOKALIKE = {
    "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "х": "x", "у": "y", "і": "i", "ј": "j", "ѕ": "s",
    "һ": "h", "к": "k", "м": "m", "т": "t", "в": "b", "н": "h",
    "ο": "o", "α": "a", "ε": "e", "ι": "i", "κ": "k", "ν": "v", "ρ": "p", "τ": "t", "υ": "u", "χ": "x",
}

LEET = {"0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s", "!": "i"}

_WORD = re.compile(r"[a-z0-9@$!]+")
_SPACED = re.compile(r"(?<![a-z0-9])(?:[a-z][ .\-_*|/]){2,}[a-z](?![a-z0-9])")
_STRETCH = re.compile(r"([a-hj-wyz])\1{2,}")  # not x or i: a run of either is a word or a numeral


def _strip_latin_accents(text):
    out = []
    base_is_latin = False
    for ch in unicodedata.normalize("NFD", text):
        if unicodedata.category(ch) == "Mn":
            if base_is_latin:
                continue
        else:
            base_is_latin = "LATIN" in unicodedata.name(ch, "")
        out.append(ch)
    return unicodedata.normalize("NFC", "".join(out))


def _fix_lookalikes(token):
    if any(c in LOOKALIKE for c in token) and any("a" <= c <= "z" for c in token):
        return "".join(LOOKALIKE.get(c, c) for c in token)
    return token


def _unleet(match):
    word = match.group(0)
    letters = [i for i, c in enumerate(word) if "a" <= c <= "z"]
    if len(letters) < 2:
        return word
    # A digit or sign counts only between letters: "mp3", "ps5" and "covid19" stay as they are.
    interior = any(c in LEET and letters[0] < i < letters[-1] for i, c in enumerate(word))
    if not interior:
        return word
    mapped = "".join(LEET.get(c, c) for c in word)
    # Rewritten only when the result is a plain word. "k8s" and "a16z" are not.
    # The cost: "l10n" and "3blue1brown" are rewritten.
    return mapped if mapped.isalpha() else word


def normalize_text(text):
    text = unicodedata.normalize("NFKC", text)
    text = _strip_latin_accents(text)
    text = "".join(FOLD.get(c, c) for c in text.lower())
    text = " ".join(_fix_lookalikes(token) for token in text.split(" "))
    text = _SPACED.sub(lambda m: re.sub(r"[ .\-_*|/]", "", m.group(0)), text)
    text = _WORD.sub(_unleet, text)
    text = _STRETCH.sub(r"\1\1", text)
    return text.strip() or text


def normalize_line(line):
    """The subject line with its free text normalized. A community line comes back unchanged."""
    parts = split_line(line)
    if parts is None:
        return line
    source, prefix, text = parts
    if source == "redditSubreddit":
        return line
    return prefix + normalize_text(text)


def tokens(line):
    """Lowercased word tokens of the normalized free text (for a community, of its name), for the word-list check."""
    parts = split_line(line)
    text = parts[2] if parts else line
    if parts and parts[0] == "redditSubreddit":
        text = text.lower()
    else:
        text = normalize_text(text)
    return re.findall(r"[^\W_]+", text, flags=re.UNICODE)
