"""The production classifier request, read out of the Swift source.

Nothing about the prompt is copied into this file. The policy texts, the
system prompt, the reply schema, the request template and the self-check
probes are parsed from Core/Sources/FocusGuardCore/Classifier.swift, so the
harness sends what the app sends and follows the source when it changes.
check_request_bytes.py compares the result with a build of the Swift code.
"""
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_SOURCE = os.path.normpath(os.path.join(HERE, "..", "..", "Core", "Sources", "FocusGuardCore", "Classifier.swift"))

# The line formats ClassifierSubject.line produces. Group 1 is everything up
# to the free text; group 2 is the text a person typed or a title.
LINE_PATTERNS = [
    ("redditSubreddit", re.compile(r"^(Reddit community: )(r/[A-Za-z0-9_+]+)$")),
    ("redditPost", re.compile(r"^(Reddit post in r/[A-Za-z0-9_+]+ titled: )(.+)$")),
    ("redditPost", re.compile(r"^(Reddit post titled: )(.+)$")),
    ("redditSearch", re.compile(r"^(Reddit (?:image and video )?search(?: in r/[A-Za-z0-9_+]+)?: )(.+)$")),
    ("google", re.compile(r"^(Google (?:web|image|video) search: )(.+)$")),
    ("bing", re.compile(r"^(Bing (?:web|image|video) search: )(.+)$")),
    ("duckduckgo", re.compile(r"^(DuckDuckGo (?:web|image|video) search: )(.+)$")),
]


def split_line(line):
    """(source, prefix, text) for a subject line, or None when it is not one the app can produce."""
    for source, pattern in LINE_PATTERNS:
        match = pattern.match(line)
        if match:
            return source, match.group(1), match.group(2)
    return None


def subject_fields(line):
    """(source, kind, community, text) as ClassifierSubject holds them, for the Swift reference build."""
    parts = split_line(line)
    if parts is None:
        raise ValueError("not a production subject line: %r" % line)
    source, prefix, text = parts
    kind, community = "-", "-"
    found = re.search(r" in (r/[A-Za-z0-9_+]+)", prefix)
    if found:
        community = found.group(1)
    if source in ("google", "bing", "duckduckgo"):
        kind = {"web": "web", "image": "images", "video": "videos"}[prefix.split(" ")[1]]
    elif source == "redditSearch":
        kind = "images" if prefix.startswith("Reddit image and video search") else "web"
    return source, kind, community, text


def _multiline_literal(source, start):
    """The value of the Swift multi-line string literal that opens at or after `start`,
    with interpolations left in place as \\(...). Returns (text, end offset)."""
    opening = source.index('"""', start)
    line_end = source.index("\n", opening)
    if source[opening + 3:line_end].strip():
        raise ValueError("text after the opening delimiter")
    closing = source.index('"""', line_end)
    body = source[line_end + 1:closing]
    indent = body[body.rfind("\n") + 1:]
    if indent.strip():
        raise ValueError("closing delimiter is not on its own line")
    lines = body[:body.rfind("\n")].split("\n") if "\n" in body else []
    out = []
    joined = True  # the first line starts the text
    for raw in lines:
        if raw.strip() == "":
            piece = ""
        elif raw.startswith(indent):
            piece = raw[len(indent):]
        else:
            raise ValueError("line is indented less than the closing delimiter")
        continues = piece.endswith("\\")
        if continues:
            piece = piece[:-1]
        if not joined:
            out.append("\n")
        out.append(piece)
        joined = continues
    return "".join(out), closing + 3


def _interpolate(text, values):
    """Replaces each \\(expression) with values[expression]; any other backslash is an error."""
    out = []
    i = 0
    while i < len(text):
        if text[i] == "\\":
            if text[i + 1] != "(":
                raise ValueError("unhandled escape in Swift literal: %r" % text[i:i + 12])
            depth, j = 1, i + 2
            while depth:
                depth += {"(": 1, ")": -1}.get(text[j], 0)
                j += 1
            expression = text[i + 2:j - 1]
            if expression not in values:
                raise ValueError("unknown interpolation: %s" % expression)
            out.append(values[expression])
            i = j
        else:
            out.append(text[i])
            i += 1
    return "".join(out)


def quoted(text):
    """ClassifierRequest.quoted: a JSON string literal, escaping only what the Swift code escapes."""
    out = ['"']
    for ch in text:
        if ch == '"':
            out.append('\\"')
        elif ch == "\\":
            out.append("\\\\")
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif ord(ch) < 0x20:
            out.append("\\u%04x" % ord(ch))
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


class ProductionSpec:
    def __init__(self, source_path=DEFAULT_SOURCE):
        with open(source_path, encoding="utf-8") as f:
            src = f.read()
        self.source_path = source_path
        self.model = re.search(r'static let defaultModel = "([^"]+)"', src).group(1)
        self.threshold = int(re.search(r"static let defaultThreshold = (\d+)", src).group(1))
        self.endpoint = re.search(r'static let defaultEndpoint = "([^"]+)"', src).group(1)
        self.route = re.search(r'static let route = "([^"]+)"', src).group(1)
        self.keep_alive = re.search(r'static let keepAlive = "([^"]+)"', src).group(1)
        self.timeout = float(re.search(r"static let timeout: TimeInterval = (\d+)", src).group(1))
        self.schema = re.search(r'static let schema = #"(.*)"#', src).group(1)
        self.not_allowed, _ = _multiline_literal(src, src.index("static let defaultNotAllowed"))
        self.allowed, _ = _multiline_literal(src, src.index("static let defaultAllowed"))
        prompt_template, _ = _multiline_literal(src, src.index("static func systemPrompt(settings: ClassifierSettings)"))
        self.system_prompt = _interpolate(prompt_template, {
            "settings.allowed.trimmingCharacters(in: .whitespacesAndNewlines)": self.allowed.strip(),
            "settings.notAllowed.trimmingCharacters(in: .whitespacesAndNewlines)": self.not_allowed.strip(),
        })
        self._body_template, _ = _multiline_literal(src, src.index("let json = ", src.index("public static func body(")))
        # The worked examples the app sends with every Adult request, as
        # (user line, assistant JSON text) turns, read from the Swift literals.
        block = src[src.index("static let adultExamples"):src.index("public static let leisurePrompt")]
        literal = r'"((?:[^"\\]|\\.)*)"'
        shot = re.compile(r'Example\(\s*%s,\s*"(\w+)",\s*(\d+),\s*%s\)' % (literal, literal), re.S)
        self.examples = [(line, '{"reason":%s,"verdict":%s,"confidence":%s}' % (quoted(reason), quoted(answer), number))
                         for line, answer, number, reason in shot.findall(block)]
        if not self.examples:
            raise ValueError("no worked examples found in the Swift source")
        self.probes = []
        probe = re.compile(
            r'Probe\(subject: ClassifierSubject\(source: \.(\w+)(?:, kind: \.(\w+))?, text: "([^"]+)"\), expect: "(\w+)"\)')
        for source, kind, text, expect in probe.findall(src):
            if source == "redditSubreddit":
                line = "Reddit community: " + text
            else:
                word = {"web": "web", "images": "image", "videos": "video"}[kind or "web"]
                line = "%s %s search: %s" % ({"google": "Google", "bing": "Bing", "duckduckgo": "DuckDuckGo"}[source], word, text)
            self.probes.append({"line": line, "expect": expect})

    def body(self, line, model=None, system=None, examples=None, think_field=True):
        """The request body as bytes. With the defaults this is the Adult request,
        ClassifierRequest.body(for:settings:), byte for byte, worked examples included.
        `system` replaces the system prompt; `examples` is a list of (user line,
        assistant JSON text) turns put before the subject in place of the app's own
        (pass [] for none); think_field=False drops "think":false for a model whose
        runner refuses the field."""
        if examples is None:
            examples = self.examples
        text = _interpolate(self._body_template, {
            "quoted(settings.model)": quoted(model or self.model),
            "quoted(keepAlive)": quoted(self.keep_alive),
            "format": self.schema,
            "quoted(system)": quoted(self.system_prompt if system is None else system),
            "turns": "",
            "quoted(subject.line)": quoted(line),
        })
        if examples:
            marker = '{"role":"user","content":'
            head, tail = text.rsplit(marker, 1)
            turns = "".join('{"role":"user","content":%s},{"role":"assistant","content":%s},' % (quoted(u), quoted(a))
                            for u, a in examples)
            text = head + turns + marker + tail
        if not think_field:
            if '"think":false,' not in text:
                raise ValueError("request template has no think field to drop")
            text = text.replace('"think":false,', "", 1)
        return text.encode("utf-8")
