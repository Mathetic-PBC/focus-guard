#!/usr/bin/env python3
"""Writes one self-contained HTML page for reviewing a proposed Focus Guard
setup before anything is applied.

    python3 Tools/config-page/make_config_page.py ~/Desktop/focus-guard-config.html

The page lists suggested sites and apps for Social, Entertainment, Games and
Adult. Rows can be removed and sites and apps added. Done sends the list to
Focus Guard as focusguard://import?d=<base64url>, where it is shown in full
and nothing is applied until Add These is pressed.

The page is made from three things read now, on this Mac:
  - the apps in /Applications, /System/Applications and ~/Applications
    (name and CFBundleIdentifier from each Info.plist);
  - Focus Guard's settings, vice.json, read only, so the page can show what is
    already in force and leave it out of the proposal;
  - the presets below.
It makes no network requests and neither does the page. Standard library only.
"""

import argparse
import datetime
import json
import os
import plistlib
import re
import sys

CATEGORIES = ["social", "entertainment", "games", "adult"]

# The bundled adult list, as Focus Guard counts it once loaded.
ADULT_HOSTS = "64,296"

DEFAULT_SETTINGS = os.path.expanduser("~/Library/Application Support/FocusGuard/vice.json")
DEFAULT_APP_DIRS = ["/Applications", "/System/Applications", os.path.expanduser("~/Applications")]

# Well-known mainstream services only. Not in Social: x.com and twitter.com,
# which are the optional "X feed" item under Other. Not in Entertainment:
# youtube.com, which another tool handles, and music or podcast apps.
PRESET_SITES = {
    "social": [
        "instagram.com", "facebook.com", "tiktok.com", "threads.net", "snapchat.com", "reddit.com",
        "linkedin.com/feed", "bsky.app", "mastodon.social", "tumblr.com", "pinterest.com",
    ],
    "entertainment": [
        "netflix.com", "hulu.com", "disneyplus.com", "max.com", "primevideo.com", "tv.apple.com",
        "peacocktv.com", "paramountplus.com", "twitch.tv", "crunchyroll.com", "vimeo.com",
        "dailymotion.com", "9gag.com", "imgur.com", "buzzfeed.com",
    ],
    "games": [
        "poki.com", "crazygames.com", "coolmathgames.com", "basketballstars.io", "snake.io", "slither.io",
        "agar.io", "miniclip.com", "y8.com", "friv.com", "kongregate.com", "armorgames.com",
        "addictinggames.com", "itch.io", "roblox.com", "chess.com", "lichess.org",
        "store.steampowered.com", "epicgames.com",
        # Google's built-in games: the doodle archive and the hidden games.
        "google.com/logos", "doodles.google", "google.com/fbx",
    ],
    "adult": [],
}

# (name, bundle identifiers). An installed app matches on either.
PRESET_APPS = {
    "social": [
        ("Discord", ["com.hnc.Discord"]),
        ("WhatsApp", ["net.whatsapp.WhatsApp", "desktop.WhatsApp"]),
        ("Telegram", ["ru.keepcoder.Telegram", "org.telegram.desktop"]),
        ("Messenger", ["com.facebook.archon", "com.facebook.archon.developerID"]),
        ("Signal", ["org.whispersystems.signal-desktop"]),
    ],
    "entertainment": [
        ("TV", ["com.apple.TV"]),
        ("Netflix", ["com.netflix.Netflix"]),
        ("Twitch", ["tv.twitch"]),
    ],
    "games": [
        ("Steam", ["com.valvesoftware.steam"]),
        ("Epic Games Launcher", ["com.epicgames.EpicGamesLauncher"]),
        ("Roblox", ["com.roblox.RobloxPlayer"]),
        ("Chess", ["com.apple.Chess"]),
        ("Minecraft", ["com.mojang.minecraftlauncher", "com.mojang.minecraft"]),
    ],
    "adult": [],
}

# Focus Guard refuses these from a list (see ViceImport.appProblem), so the
# page doesn't offer them.
REFUSED_APPS = {"com.apple.finder", "com.apple.systempreferences"}

BUNDLE_ID = re.compile(r"^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+$")


# MARK: Apps


def _load_plist(path):
    try:
        with open(path, "rb") as handle:
            value = plistlib.load(handle)
        return value if isinstance(value, dict) else None
    except (OSError, ValueError, plistlib.InvalidFileException):
        return None


def _is_games(info, wrapper_meta):
    kind = str(info.get("LSApplicationCategoryType") or "")
    if kind.startswith("public.app-category.games") or "-games" in kind:
        return True
    # An iPhone or iPad app on the Mac carries its store genre instead.
    if wrapper_meta and (wrapper_meta.get("genre") == "Games" or wrapper_meta.get("genreId") == 6014):
        return True
    return False


def read_app(bundle):
    """Name, identifier and whether it is a game, or None to leave it out."""
    name = os.path.basename(bundle)[: -len(".app")]
    if name.startswith(".") or "helper" in name.lower() or "uninstall" in name.lower():
        return None
    info = _load_plist(os.path.join(bundle, "Contents", "Info.plist"))
    meta = None
    if info is None:
        # An iPhone or iPad app keeps its own bundle inside a wrapper.
        info = _load_plist(os.path.join(bundle, "WrappedBundle", "Info.plist"))
        meta = _load_plist(os.path.join(bundle, "Wrapper", "iTunesMetadata.plist"))
    if info is None or info.get("LSBackgroundOnly") in (True, "1", "YES"):
        return None
    bundle_id = info.get("CFBundleIdentifier")
    if not isinstance(bundle_id, str) or not BUNDLE_ID.match(bundle_id) or len(bundle_id) > 255:
        return None
    lowered = bundle_id.lower()
    if lowered.startswith("com.mathetic.focusguard") or lowered in REFUSED_APPS:
        return None
    return {"name": name, "bundleID": bundle_id, "games": _is_games(info, meta)}


def installed_apps(folders):
    """Apps in each folder and one level of subfolders, not inside other apps."""
    apps = []
    seen = set()
    for folder in folders:
        if not os.path.isdir(folder):
            continue
        places = [folder]
        try:
            entries = sorted(os.listdir(folder))
        except OSError:
            continue
        places += [os.path.join(folder, e) for e in entries
                   if not e.endswith(".app") and not e.startswith(".") and os.path.isdir(os.path.join(folder, e))]
        for place in places:
            try:
                names = sorted(os.listdir(place))
            except OSError:
                continue
            for entry in names:
                if not entry.endswith(".app"):
                    continue
                app = read_app(os.path.join(place, entry))
                if app and app["bundleID"].lower() not in seen:
                    seen.add(app["bundleID"].lower())
                    apps.append(app)
    apps.sort(key=lambda a: a["name"].lower())
    return apps


# MARK: Focus Guard's settings


def _clock(minute):
    hour, rest = (minute // 60) % 24, minute % 60
    suffix = "am" if hour < 12 else "pm"
    shown = 12 if hour % 12 == 0 else hour % 12
    return f"{shown} {suffix}" if rest == 0 else f"{shown}:{rest:02d} {suffix}"


def read_settings(path):
    """What is in force now, per category and under Other. None if there is
    no settings file or it can't be read. The file is only read."""
    try:
        with open(path, "rb") as handle:
            raw = json.load(handle)
    except (OSError, ValueError):
        return None
    if not isinstance(raw, dict):
        return None

    existing = {}
    for category in CATEGORIES:
        rules = raw.get(category) if isinstance(raw.get(category), dict) else {}
        limit = rules.get("limitMinutes")
        cliffs = []
        for window in rules.get("cliffs") or []:
            if isinstance(window, dict) and isinstance(window.get("start"), int) and isinstance(window.get("end"), int):
                cliffs.append(f"{_clock(window['start'])}–{_clock(window['end'])}")
        existing[category] = {
            "limitMinutes": 0 if category == "adult" else (limit if isinstance(limit, int) else None),
            "cliffs": cliffs,
            "sites": [],
            "apps": [],
        }
    existing["adultOn"] = bool(raw.get("adultOn"))
    existing["other"] = []

    for item in raw.get("items") or []:
        if not isinstance(item, dict):
            continue
        sites = [s for s in item.get("sites") or [] if isinstance(s, str)]
        apps = [{"bundleID": a.get("bundleID", ""), "name": a.get("name", "")}
                for a in item.get("apps") or [] if isinstance(a, dict)]
        category = item.get("category")
        if category in CATEGORIES:
            existing[category]["sites"] += sites
            existing[category]["apps"] += apps
        else:
            existing["other"].append({
                "name": str(item.get("name") or ""),
                "sites": sites,
                "apps": apps,
                "limitMinutes": item.get("limitMinutes") if isinstance(item.get("limitMinutes"), int) else None,
            })
    return existing


def empty_settings():
    existing = {c: {"limitMinutes": 0 if c == "adult" else None, "cliffs": [], "sites": [], "apps": []}
                for c in CATEGORIES}
    existing["adultOn"] = False
    existing["other"] = []
    return existing


# MARK: Presets


def preset_apps(installed, existing):
    """The preset apps that are installed, per category, leaving out any
    already in Focus Guard. Games also takes every app that calls itself one."""
    taken = set()
    for category in CATEGORIES:
        taken |= {a["bundleID"].lower() for a in existing[category]["apps"]}
    for item in existing["other"]:
        taken |= {a["bundleID"].lower() for a in item["apps"]}

    chosen = {c: [] for c in CATEGORIES}
    for category in CATEGORIES:
        for name, ids in PRESET_APPS[category]:
            wanted = {i.lower() for i in ids}
            for app in installed:
                key = app["bundleID"].lower()
                if key in taken:
                    continue
                if key in wanted or app["name"].lower() == name.lower():
                    chosen[category].append({"bundleID": app["bundleID"], "name": app["name"]})
                    taken.add(key)
    for app in installed:
        key = app["bundleID"].lower()
        if app["games"] and key not in taken:
            chosen["games"].append({"bundleID": app["bundleID"], "name": app["name"]})
            taken.add(key)
    return chosen


# MARK: The page

STYLE = """
body { font-family: Times New Roman, Times, serif; color: #000; background: #fff; max-width: 660px; margin: 0 auto; padding: 0 8px 40px; }
.title { text-align: center; font-weight: bold; }
h3 { text-transform: lowercase; }
table { border-collapse: collapse; }
th, td { border: 1px solid #000; padding: 2px 6px; text-align: left; }
"""

# The part of the script that touches no page: normalizing, building the
# payload, encoding it. test_config_page.py runs it under node.
CORE_JS = r"""
"use strict";
var CATEGORIES = ["social", "entertainment", "games", "adult"];
var X_FEED = {name: "X feed", sites: ["x.com/home", "x.com/explore", "x.com/search"], limitMinutes: 15};

// The same steps as SiteRule in Focus Guard: lowercase, no scheme, nothing
// from ? or #, no port, no leading *. or www., no trailing slash.
function normalizeSite(raw) {
  var text = String(raw == null ? "" : raw).trim().toLowerCase();
  var scheme = text.indexOf("://");
  if (scheme >= 0) text = text.slice(scheme + 3);
  var cut = text.search(/[?#]/);
  if (cut >= 0) text = text.slice(0, cut);
  var host = text, path = "";
  var slash = text.indexOf("/");
  if (slash >= 0) { host = text.slice(0, slash); path = text.slice(slash); }
  var colon = host.indexOf(":");
  if (colon >= 0) host = host.slice(0, colon);
  if (host.indexOf("*.") === 0) host = host.slice(2);
  if (host.indexOf("www.") === 0) host = host.slice(4);
  while (path.length && path.charAt(path.length - 1) === "/") path = path.slice(0, -1);
  if (!host || !/^[a-z0-9.-]+$/.test(host)) return null;
  if (host.indexOf(".") < 0 && host !== "localhost") return null;
  if (host.charAt(0) === "." || host.charAt(host.length - 1) === ".") return null;
  return host + path;
}

// Several sites typed at once, separated by commas, spaces or semicolons.
function splitSites(text) {
  var sites = [], bad = [];
  String(text == null ? "" : text).split(/[\s,;]+/).forEach(function (part) {
    if (!part) return;
    var site = normalizeSite(part);
    if (site === null) bad.push(part);
    else if (sites.indexOf(site) < 0) sites.push(site);
  });
  return {sites: sites, bad: bad};
}

function parseLimit(text) {
  var t = String(text == null ? "" : text).trim();
  if (t === "") return {value: null};
  if (!/^[0-9]+$/.test(t) || Number(t) > 1440) {
    return {error: "Type a whole number of minutes from 0 to 1440, or leave it blank."};
  }
  return {value: Number(t)};
}

// Sites and apps already in Focus Guard, with where they are.
function existingSites(data) {
  var found = {};
  CATEGORIES.forEach(function (cat) {
    data.existing[cat].sites.forEach(function (raw) {
      var site = normalizeSite(raw);
      if (site !== null) found[site] = cat;
    });
  });
  data.existing.other.forEach(function (item) {
    item.sites.forEach(function (raw) {
      var site = normalizeSite(raw);
      if (site !== null) found[site] = "other";
    });
  });
  return found;
}

function existingApps(data) {
  var found = {};
  CATEGORIES.forEach(function (cat) {
    data.existing[cat].apps.forEach(function (app) { found[app.bundleID.toLowerCase()] = cat; });
  });
  data.existing.other.forEach(function (item) {
    item.apps.forEach(function (app) { found[app.bundleID.toLowerCase()] = "other"; });
  });
  return found;
}

function hasXFeed(data) {
  return data.existing.other.some(function (item) { return item.name.trim().toLowerCase() === "x feed"; });
}

// What the page starts with: the presets, less what is already in force.
function initialModel(data) {
  var model = {categories: {}, xFeed: false};
  var have = existingSites(data);
  var seen = {};
  CATEGORIES.forEach(function (cat) {
    var preset = data.presets[cat] || {sites: [], apps: []};
    var sites = [];
    preset.sites.forEach(function (raw) {
      var site = normalizeSite(raw);
      if (site === null || have[site] || seen[site]) return;
      seen[site] = cat;
      sites.push(site);
    });
    var current = data.existing[cat].limitMinutes;
    model.categories[cat] = {
      sites: sites,
      apps: preset.apps.map(function (a) { return {bundleID: a.bundleID, name: a.name}; }),
      currentLimit: current == null ? null : current,
      limitText: cat === "social" && current != null ? String(current) : ""
    };
  });
  return model;
}

function siteOwner(model, site) {
  for (var i = 0; i < CATEGORIES.length; i++) {
    if (model.categories[CATEGORIES[i]].sites.indexOf(site) >= 0) return CATEGORIES[i];
  }
  return null;
}

function appOwner(model, bundleID) {
  var key = bundleID.toLowerCase();
  for (var i = 0; i < CATEGORIES.length; i++) {
    var apps = model.categories[CATEGORIES[i]].apps;
    for (var j = 0; j < apps.length; j++) {
      if (apps[j].bundleID.toLowerCase() === key) return CATEGORIES[i];
    }
  }
  return null;
}

// Adds typed sites to one category. Returns what happened, in words.
function addSites(model, data, cat, text) {
  var parsed = splitSites(text);
  var have = existingSites(data);
  var added = [], skipped = [];
  parsed.sites.forEach(function (site) {
    if (have[site]) { skipped.push(site + " is already in Focus Guard"); return; }
    var owner = siteOwner(model, site);
    if (owner) { skipped.push(site + " is already listed under " + owner); return; }
    model.categories[cat].sites.push(site);
    added.push(site);
  });
  var lines = [];
  if (added.length) lines.push("Added " + added.join(", ") + ".");
  if (parsed.bad.length) lines.push("Not a site: " + parsed.bad.join(", ") + ".");
  if (skipped.length) lines.push(skipped.join(". ") + ".");
  return lines.join(" ");
}

function addApp(model, data, cat, app) {
  var key = app.bundleID.toLowerCase();
  if (existingApps(data)[key]) return app.name + " is already in Focus Guard.";
  var owner = appOwner(model, app.bundleID);
  if (owner) return app.name + " is already listed under " + owner + ".";
  model.categories[cat].apps.push({bundleID: app.bundleID, name: app.name});
  return "Added " + app.name + ".";
}

// Installed apps whose name has the query in it, names that start with it first.
function searchApps(data, model, query) {
  var q = String(query == null ? "" : query).trim().toLowerCase();
  if (!q) return [];
  var have = existingApps(data);
  var hits = data.installed.filter(function (app) {
    return app.name.toLowerCase().indexOf(q) >= 0 && !have[app.bundleID.toLowerCase()] && !appOwner(model, app.bundleID);
  });
  hits.sort(function (a, b) {
    var pa = a.name.toLowerCase().indexOf(q) === 0 ? 0 : 1;
    var pb = b.name.toLowerCase().indexOf(q) === 0 ? 0 : 1;
    return pa - pb || (a.name.toLowerCase() < b.name.toLowerCase() ? -1 : 1);
  });
  return hits.slice(0, 8);
}

// The list Focus Guard is sent: {"v":1,"categories":{…},"other":[…]}.
// A category is left out when nothing is listed for it. Only Social's limit
// is sent, and only when it was changed: blank leaves it as it is.
function buildPayload(model) {
  var payload = {v: 1, categories: {}};
  CATEGORIES.forEach(function (cat) {
    var m = model.categories[cat];
    var entry = {};
    if (m.sites.length) entry.sites = m.sites.slice();
    if (m.apps.length) entry.apps = m.apps.map(function (a) { return {bundleID: a.bundleID, name: a.name}; });
    if (cat === "social") {
      var limit = parseLimit(m.limitText);
      if (limit.value != null && limit.value !== m.currentLimit) entry.limitMinutes = limit.value;
    }
    if (Object.keys(entry).length) payload.categories[cat] = entry;
  });
  if (model.xFeed) {
    payload.other = [{name: X_FEED.name, sites: X_FEED.sites.slice(), limitMinutes: X_FEED.limitMinutes}];
  }
  return payload;
}

function isEmptyPayload(payload) {
  return Object.keys(payload.categories).length === 0 && !payload.other;
}

function base64url(text) {
  var bytes = new TextEncoder().encode(text);
  var binary = "";
  for (var i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function importLink(payload) {
  return "focusguard://import?d=" + base64url(JSON.stringify(payload));
}
"""

# The page itself: drawing and the buttons.
PAGE_JS = r"""
var model = initialModel(DATA);
var notes = {};
var root = document.getElementById("app");

function el(tag, text) {
  var node = document.createElement(tag);
  if (text != null) node.textContent = text;
  return node;
}

function text(value) { return document.createTextNode(value); }

function button(label, onClick) {
  var node = el("button", label);
  node.type = "button";
  node.addEventListener("click", onClick);
  return node;
}

function row(cells) {
  var tr = el("tr");
  cells.forEach(function (cell) {
    var td = el("td");
    if (typeof cell === "string") td.textContent = cell; else td.appendChild(cell);
    tr.appendChild(td);
  });
  return tr;
}

function headRow(label) {
  var tr = el("tr");
  tr.appendChild(el("th", label));
  tr.appendChild(el("th", ""));
  return tr;
}

function limitWords(limit) {
  if (limit == null) return "no limit";
  return limit + " minute" + (limit === 1 ? "" : "s") + " a day";
}

function explain(cat) {
  var now = DATA.existing[cat];
  var limit = now.limitMinutes;
  var cliffs = now.cliffs.length ? " Blocked " + now.cliffs.join(", ") + "." : "";
  if (cat === "adult") {
    var line = "Known adult sites are already blocked from a bundled list of " + DATA.adultHosts +
      " hosts. Add a site here only if you find one that gets through.";
    if (!DATA.existing.adultOn) line += " Adult is off in Focus Guard, so nothing here is blocked until it is switched on.";
    return line;
  }
  var name = cat.charAt(0).toUpperCase() + cat.slice(1);
  if (limit == null && !now.cliffs.length) {
    return name + " has no limit yet, so sites in it are counted but not blocked until a limit or blocked time is set.";
  }
  if (limit === 0) return "Limit now: 0 minutes a day, so everything in " + name + " is blocked unless a pass is active.";
  if (limit == null) return name + " has no daily limit." + cliffs;
  return "Limit now: " + limitWords(limit) + " across everything in " + name + "." + cliffs;
}

function renderCategory(cat) {
  var m = model.categories[cat];
  var now = DATA.existing[cat];
  var box = el("div");
  box.id = cat;
  box.appendChild(el("h3", cat));
  box.appendChild(el("p", explain(cat)));

  if (cat === "social") {
    var p = el("p");
    var minutes = el("input");
    minutes.type = "text";
    minutes.size = 5;
    minutes.value = m.limitText;
    minutes.id = "social-minutes";
    minutes.addEventListener("input", function () {
      m.limitText = minutes.value;
      warning.textContent = "";
    });
    p.appendChild(text("minutes a day: "));
    p.appendChild(minutes);
    p.appendChild(text(m.currentLimit == null
      ? " (blank: no limit)"
      : " (now " + m.currentLimit + ". Lower applies at once, higher waits 24 hours, blank keeps " + m.currentLimit + ".)"));
    box.appendChild(p);
    var warning = el("p", notes["social-minutes"] || "");
    warning.id = "social-minutes-note";
    box.appendChild(warning);
  }

  var sites = el("table");
  sites.appendChild(headRow("site"));
  now.sites.forEach(function (site) { sites.appendChild(row([site, "already in Focus Guard"])); });
  m.sites.forEach(function (site) {
    sites.appendChild(row([site, button("Remove", function () {
      m.sites.splice(m.sites.indexOf(site), 1);
      notes[cat] = "";
      render();
    })]));
  });
  if (!now.sites.length && !m.sites.length) sites.appendChild(row(["none", ""]));
  box.appendChild(sites);

  var add = el("p");
  var field = el("input");
  field.type = "text";
  field.size = 40;
  field.placeholder = "example.com, example.net";
  function addTyped() {
    if (!field.value.trim()) return;
    notes[cat] = addSites(model, DATA, cat, field.value);
    render();
  }
  field.addEventListener("keydown", function (event) { if (event.key === "Enter") addTyped(); });
  add.appendChild(text("add sites: "));
  add.appendChild(field);
  add.appendChild(text(" "));
  add.appendChild(button("Add", addTyped));
  box.appendChild(add);
  if (notes[cat]) box.appendChild(el("p", notes[cat]));

  var apps = el("table");
  apps.appendChild(headRow("app"));
  now.apps.forEach(function (app) { apps.appendChild(row([app.name, "already in Focus Guard"])); });
  m.apps.forEach(function (app) {
    apps.appendChild(row([app.name, button("Remove", function () {
      m.apps.splice(m.apps.indexOf(app), 1);
      notes[cat] = "";
      render();
    })]));
  });
  if (!now.apps.length && !m.apps.length) apps.appendChild(row(["none", ""]));
  box.appendChild(apps);

  var find = el("p");
  var query = el("input");
  query.type = "text";
  query.size = 30;
  query.placeholder = "app name";
  var results = el("table");
  query.addEventListener("input", function () {
    results.replaceChildren();
    searchApps(DATA, model, query.value).forEach(function (app) {
      results.appendChild(row([app.name, button("Add", function () {
        notes[cat] = addApp(model, DATA, cat, app);
        render();
      })]));
    });
  });
  find.appendChild(text("add an app on this Mac: "));
  find.appendChild(query);
  box.appendChild(find);
  box.appendChild(results);
  return box;
}

function renderOther() {
  var box = el("div");
  box.id = "other";
  box.appendChild(el("h3", "other"));
  DATA.existing.other.forEach(function (item) {
    var things = item.sites.concat(item.apps.map(function (a) { return a.name; })).join(", ");
    box.appendChild(el("p", item.name + ": " + things + " (already in Focus Guard)"));
  });
  if (hasXFeed(DATA)) return box;
  var p = el("p");
  var label = el("label");
  var tick = el("input");
  tick.type = "checkbox";
  tick.id = "x-feed";
  tick.checked = model.xFeed;
  tick.addEventListener("change", function () { model.xFeed = tick.checked; });
  label.appendChild(tick);
  label.appendChild(text(" X feed: " + X_FEED.sites.join(", ") + ", " + X_FEED.limitMinutes +
    " minutes a day (messages and posting stay open)"));
  p.appendChild(label);
  box.appendChild(p);
  return box;
}

function renderDone() {
  var box = el("div");
  box.id = "done";
  box.appendChild(el("h3", "send to focus guard"));
  var p = el("p");
  p.appendChild(button("Done", done));
  box.appendChild(p);
  var problem = el("p", notes.done || "");
  problem.id = "done-note";
  box.appendChild(problem);
  var after = el("p");
  after.appendChild(el("small",
    "Focus Guard opens and lists exactly what will be added. Nothing is applied until you press Add These there."));
  box.appendChild(after);
  var fallback = el("p");
  fallback.id = "fallback";
  fallback.hidden = !notes.link;
  fallback.appendChild(el("small", "If Focus Guard does not open, copy this link into the address bar:"));
  fallback.appendChild(el("br"));
  var link = el("textarea");
  link.id = "link";
  link.readOnly = true;
  link.rows = 4;
  link.cols = 70;
  link.value = notes.link || "";
  fallback.appendChild(link);
  box.appendChild(fallback);
  return box;
}

function done() {
  var limit = parseLimit(model.categories.social.limitText);
  if (limit.error) {
    notes["social-minutes"] = limit.error;
    notes.done = "Fix the minutes for social first.";
    render();
    return;
  }
  notes["social-minutes"] = "";
  var payload = buildPayload(model);
  if (isEmptyPayload(payload)) {
    notes.done = "Nothing is listed to add.";
    notes.link = "";
    render();
    return;
  }
  notes.done = "";
  notes.link = importLink(payload);
  render();
  window.location.href = notes.link;
}

function render() {
  root.replaceChildren();
  var intro = el("p", "Remove what you don't want limited, add what is missing, then press Done at the bottom. " +
    "Nothing changes until you confirm in Focus Guard.");
  root.appendChild(intro);
  root.appendChild(el("p", DATA.settingsFound
    ? "Made " + DATA.made + " from the apps on this Mac and Focus Guard's settings."
    : "Made " + DATA.made + " from the apps on this Mac. Focus Guard's settings were not found, so nothing is shown as already in it."));
  CATEGORIES.forEach(function (cat) { root.appendChild(renderCategory(cat)); });
  root.appendChild(renderOther());
  root.appendChild(renderDone());
}

render();
"""


def page_data(installed, existing, settings_found, made):
    presets = preset_apps(installed, existing)
    return {
        "made": made,
        "settingsFound": settings_found,
        "adultHosts": ADULT_HOSTS,
        "installed": [{"name": a["name"], "bundleID": a["bundleID"]} for a in installed],
        "existing": existing,
        "presets": {c: {"sites": PRESET_SITES[c], "apps": presets[c]} for c in CATEGORIES},
    }


def render_page(data):
    # Escaped so that nothing in an app's name can end the script early.
    blob = json.dumps(data, ensure_ascii=True, sort_keys=True).replace("</", "<\\/")
    return (
        "<!doctype html>\n"
        '<html lang="en">\n<head>\n<meta charset="utf-8">\n'
        # Nothing on the page may load from anywhere.
        "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; "
        "script-src 'unsafe-inline'; style-src 'unsafe-inline'; form-action 'none'\">\n"
        '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
        "<title>focus guard: what to limit</title>\n"
        f"<style>{STYLE}</style>\n</head>\n<body>\n"
        '<p class="title">focus guard: what to limit</p>\n'
        '<div id="app"></div>\n'
        "<noscript><p>This page needs JavaScript.</p></noscript>\n"
        f"<script>\nvar DATA = {blob};\n{CORE_JS}\n{PAGE_JS}\n</script>\n"
        "</body>\n</html>\n"
    )


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("output", help="where to write the HTML file")
    parser.add_argument("--settings", default=DEFAULT_SETTINGS,
                        help="Focus Guard's vice.json, read only (default: the installed app's)")
    parser.add_argument("--apps", action="append", metavar="DIR",
                        help="a folder of apps to read; repeat for more (default: the three Applications folders)")
    parser.add_argument("--date", help="the date the page says it was made (default: today)")
    args = parser.parse_args(argv)

    installed = installed_apps(args.apps or DEFAULT_APP_DIRS)
    existing = read_settings(args.settings)
    found = existing is not None
    data = page_data(installed, existing if found else empty_settings(), found,
                     args.date or datetime.date.today().isoformat())

    folder = os.path.dirname(os.path.abspath(args.output))
    os.makedirs(folder, exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as handle:
        handle.write(render_page(data))
    print(f"wrote {args.output}: {len(installed)} apps, settings {'read' if found else 'not found'}, "
          + ", ".join(f"{c} {len(data['presets'][c]['apps'])} preset app(s)" for c in CATEGORIES))
    return 0


if __name__ == "__main__":
    sys.exit(main())
