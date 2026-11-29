#!/usr/bin/env python3
"""Tests for make_config_page.py and the page it writes.

    python3 Tools/config-page/test_config_page.py

The page's script is run under node, when node is installed, against a small
stand-in for the browser's document: the page is never opened. The payload it
builds is checked against the one Core's ViceImportTests decodes, so the page
and the app can't drift apart unnoticed.
"""

import base64
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_config_page as page  # noqa: E402

SWIFT_TEST = os.path.join(HERE, "..", "..", "Core", "Tests", "FocusGuardCoreTests", "ViceImportTests.swift")
NODE = shutil.which("node")


def make_app(folder, name, info, wrapped=False, meta=None):
    bundle = os.path.join(folder, name + ".app")
    if wrapped:
        inner = os.path.join(bundle, "Wrapper", name + "Inner.app")
        os.makedirs(inner)
        os.symlink(os.path.join("Wrapper", name + "Inner.app"), os.path.join(bundle, "WrappedBundle"))
        with open(os.path.join(inner, "Info.plist"), "wb") as handle:
            plistlib.dump(info, handle)
        if meta:
            with open(os.path.join(bundle, "Wrapper", "iTunesMetadata.plist"), "wb") as handle:
                plistlib.dump(meta, handle)
    else:
        os.makedirs(os.path.join(bundle, "Contents"))
        with open(os.path.join(bundle, "Contents", "Info.plist"), "wb") as handle:
            plistlib.dump(info, handle)


def decode_link(link):
    prefix = "focusguard://import?d="
    assert link.startswith(prefix), link
    body = link[len(prefix):]
    return json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)).decode("utf-8"))


# A stand-in for the few parts of the browser the page uses.
FAKE_DOM = r"""
function Node(tag) {
  this.tagName = tag; this.children = []; this.listeners = {}; this.id = ""; this.hidden = false;
  this.value = ""; this.checked = false; this._text = "";
}
Object.defineProperty(Node.prototype, "textContent", {
  get: function () {
    if (this.tagName === "#text") return this._text;
    return this._text + this.children.map(function (c) { return c.textContent; }).join("");
  },
  set: function (v) { this._text = String(v); this.children = []; }
});
Node.prototype.appendChild = function (c) { this.children.push(c); return c; };
Node.prototype.replaceChildren = function () { this.children = []; this._text = ""; };
Node.prototype.addEventListener = function (type, f) { (this.listeners[type] = this.listeners[type] || []).push(f); };
Node.prototype.fire = function (type, event) {
  (this.listeners[type] || []).forEach(function (f) { f(event || {}); });
};
var app = new Node("div"); app.id = "app";
var document = {
  createElement: function (tag) { return new Node(tag); },
  createTextNode: function (t) { var n = new Node("#text"); n._text = String(t); return n; },
  getElementById: function (id) { return id === "app" ? app : find(app, function (n) { return n.id === id; }); }
};
var window = {location: {href: ""}};
function all(node, test, out) {
  out = out || [];
  if (test(node)) out.push(node);
  node.children.forEach(function (c) { all(c, test, out); });
  return out;
}
function find(node, test) { return all(node, test)[0] || null; }
function section(id) { return find(app, function (n) { return n.id === id; }); }
function rowsOf(box, header) {
  var table = all(box, function (n) { return n.tagName === "table"; }).filter(function (t) {
    return t.children.length && t.children[0].children[0].textContent === header;
  })[0];
  return table.children.slice(1).map(function (tr) { return tr.children.map(function (td) { return td.textContent; }); });
}
function buttonIn(box, label, near) {
  var rows = all(box, function (n) { return n.tagName === "tr"; }).filter(function (tr) {
    return tr.children[0] && tr.children[0].textContent === near;
  });
  return find(rows[0], function (n) { return n.tagName === "button" && n.textContent === label; });
}
function inputs(box) { return all(box, function (n) { return n.tagName === "input"; }); }
"""


def run_node(script):
    result = subprocess.run([NODE, "-"], input=script, capture_output=True, text=True, timeout=60)
    if result.returncode != 0:
        raise AssertionError("node failed:\n" + result.stderr)
    return json.loads(result.stdout)


class Generator(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.mkdtemp(prefix="config-page-test-")
        self.apps = os.path.join(self.temp, "Applications")
        os.makedirs(os.path.join(self.apps, "Utilities"))
        make_app(self.apps, "Discord", {"CFBundleIdentifier": "com.hnc.Discord",
                                        "LSApplicationCategoryType": "public.app-category.social-networking"})
        make_app(self.apps, "Steam", {"CFBundleIdentifier": "com.valvesoftware.steam"})
        make_app(self.apps, "Puzzle Quest", {"CFBundleIdentifier": "com.example.puzzle",
                                             "LSApplicationCategoryType": "public.app-category.puzzle-games"})
        make_app(self.apps, "Arcade", {"CFBundleIdentifier": "com.example.arcade",
                                       "LSApplicationCategoryType": "public.app-category.games"})
        make_app(self.apps, "Notes Plus", {"CFBundleIdentifier": "com.example.notes",
                                           "LSApplicationCategoryType": "public.app-category.productivity"})
        make_app(self.apps, "Spotify", {"CFBundleIdentifier": "com.spotify.client",
                                        "LSApplicationCategoryType": "public.app-category.music"})
        make_app(self.apps, "Updater Helper", {"CFBundleIdentifier": "com.example.helper"})
        make_app(self.apps, "Agent", {"CFBundleIdentifier": "com.example.agent", "LSBackgroundOnly": True})
        make_app(self.apps, "No Identifier", {})
        make_app(self.apps, "Odd", {"CFBundleIdentifier": "not an id"})
        make_app(self.apps, "FocusGuard", {"CFBundleIdentifier": "com.mathetic.FocusGuard"})
        make_app(self.apps, "System Settings", {"CFBundleIdentifier": "com.apple.systempreferences"})
        make_app(os.path.join(self.apps, "Utilities"), "Chess", {
            "CFBundleIdentifier": "com.apple.Chess", "LSApplicationCategoryType": "public.app-category.board-games"})
        make_app(self.apps, "Netflix", {"CFBundleIdentifier": "com.netflix.Netflix"}, wrapped=True,
                 meta={"genre": "Entertainment", "genreId": 6016})
        make_app(self.apps, "Tiny Racer", {"CFBundleIdentifier": "com.example.racer"}, wrapped=True,
                 meta={"genre": "Games", "genreId": 6014})
        # Inside another app: not read.
        make_app(os.path.join(self.apps, "Discord.app", "Contents"), "Nested", {"CFBundleIdentifier": "com.example.nested"})

        self.settings = os.path.join(self.temp, "vice.json")
        with open(self.settings, "w") as handle:
            json.dump({
                "adultOn": True,
                "social": {"cliffs": []},
                "entertainment": {"limitMinutes": 0, "cliffs": [{"start": 480, "end": 780}]},
                "games": {"limitMinutes": 0, "cliffs": []},
                "adult": {"limitMinutes": 0, "cliffs": [{"start": 120, "end": 1200}]},
                "items": [
                    {"id": "1", "name": "netflix.com", "category": "entertainment", "sites": ["netflix.com"], "apps": [], "cliffs": []},
                    {"id": "2", "name": "Steam", "category": "games", "sites": [],
                     "apps": [{"bundleID": "com.valvesoftware.steam", "name": "Steam"}], "cliffs": []},
                    {"id": "3", "name": "Shopping", "sites": ["amazon.com"], "apps": [], "limitMinutes": 20, "cliffs": []},
                ],
                "friends": [], "ownHandles": [], "personName": "",
            }, handle)
        self.out = os.path.join(self.temp, "out", "page.html")
        page.main([self.out, "--settings", self.settings, "--apps", self.apps, "--date", "2026-11-28"])
        with open(self.out, encoding="utf-8") as handle:
            self.html = handle.read()
        self.data = json.loads(re.search(r"var DATA = (.*?);\n", self.html).group(1))

    def tearDown(self):
        shutil.rmtree(self.temp)

    def test_reads_installed_apps(self):
        ids = [a["bundleID"] for a in self.data["installed"]]
        self.assertEqual(sorted(ids), sorted([
            "com.hnc.Discord", "com.valvesoftware.steam", "com.example.puzzle", "com.example.arcade",
            "com.example.notes", "com.spotify.client", "com.apple.Chess", "com.netflix.Netflix", "com.example.racer"]))
        names = {a["bundleID"]: a["name"] for a in self.data["installed"]}
        self.assertEqual(names["com.netflix.Netflix"], "Netflix")
        self.assertEqual(names["com.apple.Chess"], "Chess")

    def test_presets_only_installed_apps(self):
        presets = self.data["presets"]
        self.assertEqual(presets["social"]["apps"], [{"bundleID": "com.hnc.Discord", "name": "Discord"}])
        self.assertEqual(presets["entertainment"]["apps"], [{"bundleID": "com.netflix.Netflix", "name": "Netflix"}])
        # Steam is already in Focus Guard. Chess by name and identifier, then
        # every app that says it is a game, the store's genre included.
        self.assertEqual([a["name"] for a in presets["games"]["apps"]], ["Chess", "Arcade", "Puzzle Quest", "Tiny Racer"])
        self.assertEqual(presets["adult"], {"sites": [], "apps": []})

    def test_preset_sites(self):
        sites = page.PRESET_SITES
        for host in ("x.com", "twitter.com"):
            self.assertNotIn(host, sites["social"])
        self.assertFalse(any("youtube" in s for c in sites for s in sites[c]))
        self.assertEqual(sites["adult"], [])
        for category in page.CATEGORIES:
            for site in sites[category]:
                self.assertEqual(site, site.lower())
        self.assertIn("google.com/fbx", sites["games"])
        self.assertIn("basketballstars.io", sites["games"])
        everything = [s for c in sites for s in sites[c]]
        self.assertEqual(len(everything), len(set(everything)), "a site is in one category")

    def test_reads_settings_without_writing(self):
        before = os.stat(self.settings).st_mtime_ns
        existing = self.data["existing"]
        self.assertTrue(self.data["settingsFound"])
        self.assertIsNone(existing["social"]["limitMinutes"])
        self.assertEqual(existing["entertainment"]["limitMinutes"], 0)
        self.assertEqual(existing["entertainment"]["cliffs"], ["8 am–1 pm"])
        self.assertEqual(existing["entertainment"]["sites"], ["netflix.com"])
        self.assertEqual(existing["games"]["apps"], [{"bundleID": "com.valvesoftware.steam", "name": "Steam"}])
        self.assertEqual(existing["other"][0]["name"], "Shopping")
        self.assertTrue(existing["adultOn"])
        self.assertEqual(os.stat(self.settings).st_mtime_ns, before)

    def test_no_settings_file(self):
        out = os.path.join(self.temp, "bare.html")
        page.main([out, "--settings", os.path.join(self.temp, "missing.json"), "--apps", self.apps])
        with open(out, encoding="utf-8") as handle:
            data = json.loads(re.search(r"var DATA = (.*?);\n", handle.read()).group(1))
        self.assertFalse(data["settingsFound"])
        self.assertEqual(data["existing"]["games"]["apps"], [])
        self.assertIn("Steam", [a["name"] for a in data["presets"]["games"]["apps"]])

    def test_style_and_no_network(self):
        html = self.html
        self.assertIn("font-family: Times New Roman, Times, serif", html)
        self.assertIn("max-width: 660px", html)
        self.assertIn("border-collapse: collapse", html)
        self.assertIn("border: 1px solid #000", html)
        self.assertIn("default-src 'none'", html)
        for banned in ("border-radius", "box-shadow", "@font-face", "@import", "<link", "<img", "fetch(",
                       "XMLHttpRequest", "http://", "https://", "prefers-color-scheme", "gradient"):
            self.assertNotIn(banned, html, banned)
        colors = set(re.findall(r"#[0-9a-fA-F]{3,6}\b", page.STYLE))
        self.assertEqual(colors, {"#000", "#fff"})
        self.assertNotIn("innerHTML", html)

    def test_data_cannot_end_the_script(self):
        installed = [{"name": "</script><b>x", "bundleID": "com.example.evil", "games": False}]
        html = page.render_page(page.page_data(installed, page.empty_settings(), False, "2026-11-28"))
        self.assertEqual(html.count("</script>"), 1)
        self.assertIn("<\\/script><b>x", html)


@unittest.skipUnless(NODE, "node is not installed")
class PageScript(unittest.TestCase):
    """The page's own script, run under node."""

    def test_normalizes_like_site_rule(self):
        cases = {
            "Instagram.com": "instagram.com",
            "https://www.reddit.com/": "reddit.com",
            "http://LinkedIn.com/feed/?trk=1": "linkedin.com/feed",
            "www.google.com/logos#x": "google.com/logos",
            "*.example.com": "example.com",
            "localhost:8080": "localhost",
            "example.com:443/path//": "example.com/path",
            "  poki.com\n": "poki.com",
            "not a site": None,
            "nodot": None,
            ".com": None,
            "com.": None,
            "exa_mple.com": None,
            "": None,
        }
        got = run_node(page.CORE_JS + "\nconsole.log(JSON.stringify(%s.map(normalizeSite)));" % json.dumps(list(cases)))
        self.assertEqual(dict(zip(cases, got)), cases)

        split = run_node(page.CORE_JS + "\nconsole.log(JSON.stringify(splitSites('a.com, b.com;c.com  bad a.com\\nd.com/x/')));")
        self.assertEqual(split, {"sites": ["a.com", "b.com", "c.com", "d.com/x"], "bad": ["bad"]})

    def test_payload_matches_what_core_decodes(self):
        """The fixture in ViceImportTests.testDecodesWhatTheSetupPageBuilds is
        exactly what this code builds."""
        with open(SWIFT_TEST, encoding="utf-8") as handle:
            fixture = re.search(r'let fromPage = "([A-Za-z0-9_-]+)"', handle.read()).group(1)
        script = page.CORE_JS + r"""
            var model = {xFeed: true, categories: {
              social: {sites: ["instagram.com", normalizeSite("https://www.LinkedIn.com/feed/?x=1"), "example.org"],
                       apps: [{bundleID: "com.hnc.Discord", name: "Discord"}], limitText: " 30 ", currentLimit: null},
              entertainment: {sites: [], apps: [], limitText: "", currentLimit: 0},
              games: {sites: ["google.com/logos", "poki.com"], apps: [{bundleID: "com.apple.Chess", name: "Chess"}],
                      limitText: "", currentLimit: 0},
              adult: {sites: ["example-adult.com"], apps: [], limitText: "", currentLimit: 0}}};
            console.log(JSON.stringify(importLink(buildPayload(model))));
        """
        link = run_node(script)
        self.assertEqual(link, "focusguard://import?d=" + fixture)
        payload = decode_link(link)
        self.assertEqual(list(payload), ["v", "categories", "other"])
        self.assertEqual(list(payload["categories"]), ["social", "games", "adult"])

    def test_limit_is_sent_only_when_changed(self):
        script = page.CORE_JS + r"""
            function social(text, current) {
              var model = {xFeed: false, categories: {
                social: {sites: [], apps: [], limitText: text, currentLimit: current},
                entertainment: {sites: [], apps: [], limitText: "", currentLimit: 0},
                games: {sites: [], apps: [], limitText: "", currentLimit: 0},
                adult: {sites: [], apps: [], limitText: "", currentLimit: 0}}};
              return buildPayload(model).categories.social || null;
            }
            console.log(JSON.stringify([social("", null), social("30", null), social("30", 30), social("", 30),
                                        social("45", 30), social("0", null), parseLimit("2000"), parseLimit("1.5")]));
        """
        got = run_node(script)
        self.assertEqual(got[:6], [None, {"limitMinutes": 30}, None, None, {"limitMinutes": 45}, {"limitMinutes": 0}])
        self.assertIn("error", got[6])
        self.assertIn("error", got[7])

    def drive(self, html, actions):
        """Runs the page's script with the fake document, then `actions`."""
        source = re.search(r"<script>\n(.*)\n</script>", html, re.S).group(1)
        return run_node(FAKE_DOM + source + "\n" + actions)

    def test_the_page_from_start_to_done(self):
        with tempfile.TemporaryDirectory() as temp:
            out = os.path.join(temp, "page.html")
            settings = os.path.join(temp, "vice.json")
            with open(settings, "w") as handle:
                json.dump({"adultOn": True, "social": {}, "entertainment": {"limitMinutes": 0},
                           "games": {"limitMinutes": 0}, "adult": {"limitMinutes": 0},
                           "items": [{"id": "1", "name": "netflix.com", "category": "entertainment",
                                      "sites": ["netflix.com"], "apps": [], "cliffs": []}]}, handle)
            apps = os.path.join(temp, "Applications")
            os.makedirs(apps)
            make_app(apps, "Discord", {"CFBundleIdentifier": "com.hnc.Discord"})
            make_app(apps, "Signal", {"CFBundleIdentifier": "org.whispersystems.signal-desktop"})
            make_app(apps, "Slack", {"CFBundleIdentifier": "com.tinyspeck.slackmacgap"})
            make_app(apps, "Chess", {"CFBundleIdentifier": "com.apple.Chess",
                                     "LSApplicationCategoryType": "public.app-category.board-games"})
            page.main([out, "--settings", settings, "--apps", apps, "--date", "2026-11-28"])
            with open(out, encoding="utf-8") as handle:
                html = handle.read()

        got = self.drive(html, r"""
            var result = {};
            var social = section("social");
            result.socialText = social.children[1].textContent;
            result.startSites = rowsOf(social, "site").map(function (r) { return r[0]; });
            result.startApps = rowsOf(social, "app").map(function (r) { return r[0]; });
            result.entertainment = rowsOf(section("entertainment"), "site").slice(0, 2);
            result.entertainmentText = section("entertainment").children[1].textContent;
            result.adultText = section("adult").children[1].textContent;
            result.adultSites = rowsOf(section("adult"), "site");
            result.gamesApps = rowsOf(section("games"), "app");

            // Remove reddit.com and Signal from Social.
            buttonIn(section("social"), "Remove", "reddit.com").fire("click");
            buttonIn(section("social"), "Remove", "Signal").fire("click");

            // Type sites into Social: one new, one bad, one already in Entertainment, one listed under Games.
            var field = inputs(section("social"))[1];
            field.value = "https://www.Example.org/, bad site, netflix.com, poki.com";
            find(section("social"), function (n) { return n.tagName === "button" && n.textContent === "Add"; }).fire("click");
            result.note = section("social").children.filter(function (n) { return n.tagName === "p"; })
              .map(function (n) { return n.textContent; }).filter(function (t) { return t.indexOf("Added") === 0; })[0];

            // Find Slack by name and add it to Social.
            var search = inputs(section("social"))[2];
            search.value = "sla";
            search.fire("input");
            var hits = all(section("social"), function (n) { return n.tagName === "button" && n.textContent === "Add"; });
            hits[hits.length - 1].fire("click");

            // A bad limit stops Done; a good one goes through.
            var minutes = document.getElementById("social-minutes");
            minutes.value = "abc"; minutes.fire("input");
            find(section("done"), function (n) { return n.tagName === "button"; }).fire("click");
            result.badLimit = document.getElementById("done-note").textContent;
            result.hrefAfterBad = window.location.href;
            minutes = document.getElementById("social-minutes");
            minutes.value = "30"; minutes.fire("input");

            var tick = document.getElementById("x-feed");
            tick.checked = true; tick.fire("change");

            find(section("done"), function (n) { return n.tagName === "button"; }).fire("click");
            result.href = window.location.href;
            result.fallback = document.getElementById("link").value;
            result.fallbackShown = !document.getElementById("fallback").hidden;
            console.log(JSON.stringify(result));
        """)

        self.assertIn("Social has no limit yet", got["socialText"])
        self.assertNotIn("x.com", got["startSites"])
        self.assertEqual(got["startSites"][0], "instagram.com")
        self.assertEqual(got["startApps"], ["Discord", "Signal"])
        self.assertEqual(got["entertainment"][0], ["netflix.com", "already in Focus Guard"])
        self.assertEqual(got["entertainment"][1], ["hulu.com", "Remove"])
        self.assertIn("0 minutes a day", got["entertainmentText"])
        self.assertIn("pass is active", got["entertainmentText"])
        self.assertIn("64,296 hosts", got["adultText"])
        self.assertEqual(got["adultSites"], [["none", ""]])
        self.assertEqual(got["gamesApps"], [["Chess", "Remove"]])
        self.assertEqual(got["note"], "Added example.org. Not a site: bad, site. netflix.com is already in Focus Guard. "
                                      "poki.com is already listed under games.")
        self.assertEqual(got["hrefAfterBad"], "")
        self.assertIn("minutes", got["badLimit"])
        self.assertEqual(got["href"], got["fallback"])
        self.assertTrue(got["fallbackShown"])

        payload = decode_link(got["href"])
        social = payload["categories"]["social"]
        self.assertNotIn("reddit.com", social["sites"])
        self.assertEqual(social["sites"][-1], "example.org")
        self.assertEqual([a["name"] for a in social["apps"]], ["Discord", "Slack"])
        self.assertEqual(social["limitMinutes"], 30)
        self.assertNotIn("netflix.com", payload["categories"]["entertainment"]["sites"])
        self.assertNotIn("adult", payload["categories"])
        self.assertEqual(payload["other"], [{"name": "X feed", "sites": ["x.com/home", "x.com/explore", "x.com/search"],
                                             "limitMinutes": 15}])
        self.assertLess(len(got["href"]), 8000)


if __name__ == "__main__":
    unittest.main()
