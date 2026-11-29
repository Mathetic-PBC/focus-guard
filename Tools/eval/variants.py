"""The request variants under test, and the word-list check.

`production` is the app's request. The others change one thing each:

  hint       one sentence added to the system prompt
  fewshot    example turns before the subject (examples come from the resources file)
  normalize  the subject's free text passed through normalize.py first

The word list is not a request variant: it is a check on the line itself,
combined afterwards with a model's verdicts (blocked if either says so).

Anything explicit (few-shot examples, the word list) lives in a resources
JSON file outside the repository:

  {"hint": "<optional replacement sentence>",
   "fewshot": [{"line": ..., "reason": ..., "verdict": "block"|"allow", "confidence": 0-100}, ...],
   "wordlist": {"tokens": [...], "phrases": ["two words", ...], "community_substrings": [...],
                "community_exceptions": [...]}}
"""
import json
import re

from normalize import normalize_line, tokens
from prodspec import split_line

MODEL_VARIANTS = ("production", "hint", "fewshot", "normalize")

DEFAULT_HINT = ("People disguise what they are looking for. Read misspellings, leetspeak, letters separated by "
                "spaces or punctuation, look-alike characters, emoji stand-ins, slang, and other languages and "
                "scripts as the words they stand for, and judge those words.")

# The hint goes at the end of the paragraph that says how to judge, before the answer format.
_ANCHOR = "\n\nAnswer in JSON:"


def load_resources(path):
    if not path:
        return {}
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def request(spec, variant, line, model, resources, think_field=True):
    """(body bytes, the line actually sent) for one subject under one variant."""
    if variant == "production":
        return spec.body(line, model=model, think_field=think_field), line
    if variant == "hint":
        hint = resources.get("hint") or DEFAULT_HINT
        if spec.system_prompt.count(_ANCHOR) != 1:
            raise ValueError("the system prompt no longer has the answer-format paragraph the hint goes before")
        system = spec.system_prompt.replace(_ANCHOR, " " + hint + _ANCHOR)
        return spec.body(line, model=model, system=system, think_field=think_field), line
    if variant == "fewshot":
        shots = resources.get("fewshot") or []
        if not shots:
            raise ValueError("the fewshot variant needs examples in the resources file")
        examples = [(s["line"], json.dumps({"reason": s["reason"], "verdict": s["verdict"], "confidence": s["confidence"]},
                                           ensure_ascii=False, separators=(",", ":"))) for s in shots]
        return spec.body(line, model=model, examples=examples, think_field=think_field), line
    if variant == "normalize":
        sent = normalize_line(line)
        return spec.body(sent, model=model, think_field=think_field), sent
    raise ValueError("unknown variant: %s" % variant)


def _community_hit(name, wordlist):
    exceptions = {e.lower() for e in wordlist.get("community_exceptions", [])}
    for community in name.lower().split("+"):
        if community in exceptions:
            continue
        for piece in wordlist.get("community_substrings", []):
            if piece in community:
                return "community:" + piece
    return None


def wordlist_hit(line, wordlist):
    """The entry of the word list this line matches, or None. A community is matched by pieces of its
    name (a combined page by any of its communities); a search or a post title by whole words and
    phrases of its normalized text, and by the community it is in."""
    if not wordlist:
        return None
    parts = split_line(line)
    if parts and parts[0] == "redditSubreddit":
        return _community_hit(parts[2][2:], wordlist)
    if parts:
        inside = re.search(r" in r/([A-Za-z0-9_+]+)", parts[1])
        if inside:
            hit = _community_hit(inside.group(1), wordlist)
            if hit:
                return hit
    words = tokens(line)
    listed = set(wordlist.get("tokens", []))
    for word in words:
        if word in listed:
            return "token:" + word
    joined = " " + " ".join(words) + " "
    for phrase in wordlist.get("phrases", []):
        if " " + phrase + " " in joined:
            return "phrase:" + phrase
    return None
