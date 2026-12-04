# focus-guard

Blocks websites and apps on a Mac for as long as a Focus is on, and makes
switching that Focus off take two minutes instead of one click.

- **Profiles** hold the rules: a list of websites and a list of apps, each
  either "block these" or "allow only these".
- **Connecting** a profile to a Focus is done in System Settings. From then on
  the profile's rules are in force whenever that Focus is on, however it was
  switched on: by hand, on a schedule, or from another device.
- **Switching the Focus off** starts a countdown. Blocking stays on until it
  finishes. A panel shows the time left and a **Stay Focused** button that
  calls the whole thing off. The panel can be dragged out of the way and
  comes up in the same place next time.
- **Quitting** the app doesn't end a session. macOS restarts it, and a
  restart during a countdown begins the countdown again.

- **Limits hold all day, Focus or not.** Sites and apps go into four
  categories (Social, Entertainment, Games, Adult), each with a daily limit,
  times of day it is blocked, and a number of passes a week. A pass is booked
  hours ahead or unlocked by a friend's text. A change that loosens a rule
  takes a day to apply.
- **A session can be locked.** Started inside one of its profile's lock
  windows, a session can't be ended until the lock runs out.

- **Posts to X and emails can still be written.** While X or Gmail is
  blocked, a drafts window takes the post or the email and keeps it on the
  Mac. When the session ends the drafts come up to be sent on or deleted.

The repository ships no rules. On first run the app asks you to make a
profile, fill in its lists, and connect it to a Focus.

## Install

Needs macOS 14 or later, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

    make install

This builds the app, copies it to `/Applications/FocusGuard.app` and opens it.
A shield appears in the menu bar and the settings window opens.

## Set up

1. **Make a profile.** Add websites (`x.com`, `mail.google.com`, or a single
   path such as `linkedin.com/feed`) and apps.
2. **Connect it to a Focus.** In System Settings › Focus, choose the Focus,
   click **Add Filter** under Focus Filters, choose **Focus Guard**, and set
   Profile to the one you made. Repeat for any other Focus, with the same
   profile or a different one.
3. **Let it read your browsers.** In the Setup pane, click **Allow…** next to
   each browser. macOS asks once per browser.
4. **Switch the Focus on once.** The profile shows "Switched on by a Focus"
   when the connection works.
5. **Optional: cover WebKit apps.** Built-in browsers in Chromium-based apps
   (Claude, Engelbart, Cursor and other Electron apps) are covered with no
   setup. For WebKit-based apps (Codex, and web views in native Mac apps),
   click **Set Up…** under "Built-in browsers in other apps" and enter your
   password once.

Rules can't be edited while a session is running.

### Limits, passes and friends

These are separate from profiles and need no Focus. In the settings window:

1. **Put sites and apps into a category.** Each thing you add is an item with
   a name: "Netflix", "X feed". An item can carry a limit and blocked times of
   its own, and can stand outside the categories under **Other**. A path works
   as it does in a profile, so an item made of `x.com/home`, `x.com/explore`
   and `x.com/search` with a 15-minute limit closes the feed and leaves
   messages and posting open.
2. **Set the category's daily limit and blocked times.** A limit of zero
   means blocked unless a pass is active. A category's limit can't be below
   the limit of something in it.
3. **Set its passes**: how many a week, how much notice a booked one needs,
   and whether a friend can unlock it.
4. **Add friends** under Friends, by phone number. Reading their reply needs
   Full Disk Access, the same permission Import People uses.
5. **Switch on Adult** if you want it. It has no limit to set: once on it is
   blocked unless a pass is active.
6. **Give it a model**, if Adult is on or any of the other three has a limit
   or a blocked time. Install [Ollama](https://ollama.com) and run
   `ollama pull gemma4:e4b` (9.5 GB). The Model pane shows whether it answers.
   Without it, Reddit and search pages are closed whenever there would be
   something to judge.

To lock a profile's sessions, add a lock window on the profile's page.

**Setting up from a list.** Since removing a site takes a day, a setup can be
reviewed before anything is added.
`python3 Tools/config-page/make_config_page.py ~/Desktop/focus-guard-config.html`
writes one HTML page, with no network requests, that suggests well-known sites
and apps for each category, offers only the apps installed on this Mac, and
shows what is already in Focus Guard (it reads `vice.json` and never writes
it). Remove rows, add sites or apps, then press **Done**: the page opens
`focusguard://import?d=<list>`, where the list is base64url-encoded JSON
(`{"v":1,"categories":{"social":{"sites":[…],"apps":[{"bundleID":…,"name":…}],"limitMinutes":30},…},"other":[{"name":…,"sites":[…],"limitMinutes":15}]}`).
Focus Guard then shows, in a **Review List** pane, every site and app it would
add, what is already there, what it leaves out and why, and which changes
wait. Nothing is applied until **Add These** is pressed there, so a link from
any page can't change a rule on its own. Each site and app becomes an item of
its own, adding applies at once, and a raised limit waits 24 hours like any
other. Finder, System Settings and Focus Guard itself are never taken from a
list. `python3 Tools/config-page/test_config_page.py` tests the page, running
its script under node when node is installed.

### Keeping the Focus itself on during the countdown

Blocking lasts through the countdown with no further setup. The Focus in the
menu bar, though, goes off the moment you click it, and notifications come
back for those two minutes.

macOS lets an app switch a Focus only through Shortcuts. Each profile's page
lists two shortcut names and has an **Add Shortcuts…** button that creates
them. With both in place, Focus Guard switches the Focus back on when you
click it off, and switches it off itself when the countdown ends.

## How it works

**Knowing when a Focus is on.** The app declares a Focus Filter, the interface
macOS gives apps for reacting to Focus changes. macOS calls it with the chosen
profile when the Focus goes on, and again when it goes off. The app also asks
macOS for the current filter, every three seconds when idle and every second
during a session, to catch a change it was not told about. During a session a
single "no Focus" answer is not acted on; two in a row are.

**Websites.** Every quarter of a second the app asks the frontmost browser
for the address of the tab in its front window, and every three quarters of
a second for the tab showing in each window. Other running browsers are
asked every three seconds, and background tabs twice a minute. A tab on a
blocked address is sent to a local page that says so.

Each copy of a browser is asked by its process id, through Scripting Bridge,
on a thread of its own. AppleScript names a browser by its bundle id, and
macOS hands that to one of its processes: while a second copy of Chrome was
running, hidden, every question went to that copy, and the Chrome on screen
went unread for most of a day with nothing in the log. Now every copy is
read as itself, and one that stops answering holds up only its own reading.

**Built-in browsers in other apps.** An app with a web view of its own has no
tabs to read. So while a session is on, macOS is also pointed at a proxy
auto-config file served by Focus Guard. Every request from every app that
follows the system proxy settings is run through it. Requests for a blocked
host go to a listener in Focus Guard, which opens the tunnel and drops it;
everything else connects as it always does. Only whole hosts from a block
list are enforced this way: an encrypted request doesn't show its path, and
an allow list applied to the whole Mac would cut off every app's own traffic.

Chromium gives up when the tunnel drops. Apple's networking retries directly,
unless the network service has direct fallback switched off, which is the one
setting that needs a password and is changed only from the Setup pane.

**Drafts for X.** The page a blocked X tab is sent to links to a drafts
window, which is also in the menu bar menu. Drafts are a file on this Mac,
with their images in a folder beside it. Up to four images can be attached
by choosing, dropping or pasting them. Links and tags are coloured as they
are typed, and a link counts as 23 characters, as it does on X.

Typing `@` brings up a list of people, name over handle, matched against the
start of the handle or of any word of the name. The arrow keys move through
it and Return or Tab takes the highlighted one. The list is searched on this
Mac, because X can't be asked who exists while it is blocked, and its user
search is not open to apps without a paid API key. It holds everyone tagged
in an earlier draft, and it can be filled from your browser: **Import
People…** reads the address and title of X profile pages in the history of
Chrome and browsers built on it, which is where the names come from. It runs
only when asked and nothing it reads leaves the Mac. Someone you have never
visited or tagged has to be typed in full.

From macOS 27, macOS keeps an app out of other apps' folders unless it has
Full Disk Access, and refuses without asking. Import People names each
browser it was kept out of, instead of reporting an empty history, and offers
to open the Full Disk Access list in System Settings. Switch Focus Guard on
there and import again.

Post is disabled for as long as the rules in force block x.com. When that
stops being true, the window opens by itself with the drafts first. Post
opens X's own compose page with the text filled in, in your browser. That
address can't carry images, so a draft's images are put on the clipboard and,
once X's box has loaded, the browser is told to paste them, as ⌘V would. That
works in Chrome and browsers built on it. Where Chrome's View › Developer ›
Allow JavaScript from Apple Events is on, Focus Guard also puts the caret in
the box first and checks afterwards that the images are showing; where it is
off, the paste is made unchecked. In other browsers the images wait on the
clipboard for you to paste. The draft stays until you mark it posted. Focus
Guard never presses Post, sends nothing to X itself, and holds no X
credentials.

**Drafts for Gmail.** The same window has a Gmail side, and the page a
blocked Gmail tab is sent to links to it. An email has recipients, a subject,
plain text and any number of attached files, which are copied into the drafts
folder under their own names. Recipients are separated by commas, and an
address written to before is offered again as it is typed, by the start of
the address, of its domain, or of a word of the name. Cc, Bcc and From are a
click away. From takes the Gmail address of an account the browser is signed
in to, for a browser signed in to several, and is remembered from one email
to the next.

Open in Gmail is disabled for as long as the rules in force block
mail.google.com. It opens Gmail's own compose page with recipients, subject
and text filled in, in the account named in From. Gmail keeps what it is
handed as a draft of its own, and nothing is sent until Send is pressed
there. The address that carries all this can be about 8,000 characters long
before Google's servers refuse it, which is an email of roughly 900 words. A
longer one is opened without its text, and the text is pasted into the
message instead. Attachments are pasted the same way, after the text. Both
use the paste described above for X, with the same limits: Chrome and
browsers built on it only, and elsewhere the text or the files wait on the
clipboard, with **Copy Text** and **Copy Attachments** to put them back
there. Gmail shows a pasted image inside the message, not as an attachment.
Whether a paste arrived is reported only when the page shows it. Gmail's page
gives its parts no stable names to check by, so a paste the app can't see is
reported as made and unconfirmed, never as failed. Focus Guard never presses
Send, sends nothing to Gmail itself, and holds no Google credentials.

**Apps.** An app on a block list is asked to quit when the session starts and
each time it is opened. One opened during a session is forced if it doesn't
go. One that was already open is hidden instead, since it may be waiting on a
"save changes?" sheet. Under an allow list, every other app is hidden whenever
it comes to the front, and is left running.

**The countdown.** A small state machine in `Core/` decides when rules are in
force. It has three states (idle, active, cooling down) and no way from active
to idle that doesn't pass through cooling down.

**Lock windows.** A profile can have windows such as 8:00 to 10:00 with a
lock of four hours. A session that starts while one is open is locked until
its start plus that length. Switching the Focus off during the lock starts no
countdown: Focus Guard switches it back on, through the same shortcuts that
hold it during a countdown, and End Session does nothing. When the lock runs
out the ordinary rules are back, so a Focus that is off by then gets its
countdown. The end of the lock is saved as a time, and a restart keeps it.
Focus Guard never switches a Focus on by itself.

**Limits.** Time counts for an item while one of its pages is the front tab
of the front browser window, or one of its apps is in front, with the screen
awake and unlocked. It doesn't pause for lack of input, because watching has
none. A category's time is the sum over its items, and the count starts again
at local midnight. When an item's limit, its category's limit or a blocked
time applies, the item is blocked the way a profile's rules are: tabs go to
the page that says why ("X feed: 15 of 15 min used today"), apps are quit,
and whole hosts are refused inside other apps. During a Focus session a page
or app is blocked if either the profile or a limit says so. Because limits
are always on, browsers that can't report their tabs are closed whenever any
site is under a limit, and the system proxy setting described above can be in
force at any time of day.

**Passes.** A pass opens one category for a stretch of time: its limits, its
blocked times and, for Adult, the classifier. It never lifts a Focus
session's rules, and an item outside the categories has none. Each category
has a number of passes a week, counted Monday to Sunday by when a pass
starts. There are two ways to use one, and neither can be decided on the spot
by the person it is for:

- **Booked ahead.** The start has to be at least the category's notice away
  (eight hours unless changed) and no later than the end of tomorrow, the
  length at most an hour unless changed, and one booked pass a day in each
  category. Booking uses the pass. Cancelling before it starts gives it back.
- **A friend's yes.** Focus Guard texts a friend from Messages: "Alex wants
  Entertainment unlocked for 2 hours and says he's with you. Reply YES if
  that's true." It then reads the Mac's own Messages database, and unlocks
  only for a reply of "yes" from that friend's number, received after the
  request and within fifteen minutes of it. The request carries no link and
  no code, since anything sent from this Mac also sits in its own Sent
  messages. A pass is used only when the friend says yes. Your own numbers
  can't be added as friends.

**Tighten now, loosen later.** Every change to limits, passes, friends and
lock windows is judged before it is made. One that makes blocking stricter
applies at once. One that loosens it waits 24 hours: raising a limit,
removing or shortening a blocked time, removing a site or app, deleting a
lock window, adding a friend, shortening the notice, lengthening a pass,
switching Adult off. Raising the passes a week waits seven days. Changing a
blocked time or a lock window is an add and a remove, so the stricter of the
two holds for the day in between. A change that is waiting is listed with
its time left and can be called off.

**Adult.** While the category is on and no pass has it open, three things
apply. Tabs on a host from a bundled list of known adult domains are blocked;
the list is `App/Resources/adult-hosts.txt`, refreshed with `make blocklist`,
and its source and license are recorded beside it. Reddit pages and search
results on Google, Bing and DuckDuckGo are judged by a model running on this
Mac through Ollama, from text alone: the subreddit's name, the post's title,
the search query and whether it is an image or video search. The model is
told that seeking sexual images or video is not allowed and that written
erotica, sex education, health, relationships, news and discussion are, in
wording that can be changed in settings, and is shown ten worked examples:
disguised spellings, another language, a stated innocent purpose, and the
look-alikes that are not porn. A page is blocked only when the model says
block with a confidence at or above the bar, 80 unless changed. On the
held-back half of a 416-line set written to get past it (`Tools/eval`), that
let through 2 of 104 and wrongly blocked 5 of 104.
Every verdict is logged. No verdict lets a page through unless the model has
answered a few questions whose answers are known (four for Adult, two for
the other three) in the last two minutes. A page is not shown until the
model has read it: the tab is sent to a local page that says it is being
checked, and from there back to where it came from or on to the block page.
Without the wait, the results were on screen while the model read them, long
enough to play a game in them or to click through to a site that is on no
list.

**Keeping that wait short.** With the model loaded and checked, both
questions are answered in about 0.4 seconds. Loading it takes about five,
and the check questions one more, and a page used to pay for whichever was
missing; since searches are usually minutes apart, most did. So while there
has been keyboard or mouse input in the last ten minutes, the check
questions are put in the background every 100 seconds, before the last
answers run out. That keeps the check fresh and the model loaded. Ten
minutes after the last input they stop, and Ollama lets the model go five
minutes later; the first input after that loads it again, usually before a
search has been typed. When a page does find the model unloaded, its own
questions go first: a block closes it as soon as it is answered, and an
allow waits for the check questions as well. If the model stops answering, Focus Guard starts Ollama
when it finds it closed. If it still gets no answer, Reddit and search
results are closed until it is back, and the menu bar icon shows a warning.
Nothing is ever judged from an image or a screenshot.

**Searches for the other three.** A list of sites can't know that searching
"snake game" plays a game on the results page. So while Social,
Entertainment or Games is closed (a blocked time, a limit of zero with no
pass, or a limit used up), the same Reddit and search pages are put a second
question: is this a way to play, watch or scroll right now, and which. The
line it draws is between doing the thing and looking something up about it:
"pacman" and "watch severance free" are closed, "alphazero chess paper",
"netflix earnings" and one named person's Twitter are not. A verdict closes
a page only for a category that is closed at that moment, a pass opens a
category's searches along with its sites, and a category that is open is
never judged. This question has its own wording, examples and bar (85), none
of them settings; one switch in the Model pane turns it off, after the usual
day. Two sets of searches are in `Tools/eval/leisure`: the one the wording
was tuned on, and one written afterwards, on which it let through 1 of 44
and wrongly closed 0 of 50. `Tools/try-classifier.sh` puts both to the model.

**The model's memory.** Ollama keeps what it computed for every request so a
repeat is faster, and for this kind of model only starts discarding past
8 GB, so a 9 GB model grows towards 18 GB as pages are judged. Focus Guard
asks Ollama how large the loaded model is, and lets it go once it has grown
by 2 GB, then loads it again at once if someone is at the Mac.

**Staying alive.** The app registers itself as a background item, so macOS
starts it at login and restarts it within a second if it is killed. The session
is saved to disk on every change.

## What it does not do

- **It is not instant.** A blocked page can be on screen for up to three
  quarters of a second before it is replaced.
- **It reads Chrome, Chromium, Brave, Edge, Vivaldi, Opera and Safari.**
  Firefox, Arc, Zen, DuckDuckGo, Orion and other browsers that don't report
  their tabs are closed while a profile with website rules is on. A browser
  missing from both lists in `App/Sources/Browsers.swift` is not handled.
- **Inside other apps, only whole hosts on a block list are refused.** Path
  rules and allow lists work in browsers only. An app that ignores the system
  proxy settings is not covered, and neither is a site's own desktop app,
  which has to be on the app list.
- **With WebKit coverage on, the proxy setting must not outlive the app.**
  Focus Guard takes the setting down when it is asked to stop, and macOS
  restarts it within a second if it is killed. If it is ever gone for good
  during a session, Safari and other WebKit apps show every site as offline
  until Automatic Proxy Configuration is switched off under System Settings ›
  Network › Details › Proxies. `make uninstall` does that for you.
- **A proxy file you already use is left alone.** If a network service has its
  own auto-config address, Focus Guard doesn't replace it, and the block
  inside other apps isn't in force on that service.
- **It can be removed.** Deleting the filter in System Settings, or unloading
  the background item from Terminal, ends blocking with no countdown. The
  same goes for the limits: the files they are kept in can be edited by hand.
  The aim is to make stopping a deliberate act, not an impossible one.
- **Limits cover what you list.** Apart from the adult list, nothing is
  blocked that hasn't been put into a category. A site's time is counted only
  in a browser Focus Guard can read.
- **The adult rules are not a filter for images.** They block known hosts
  and judge names and queries. A page that is neither is not looked at.
- **A friend's yes is only as good as the friend.** Nothing stops a second
  number of your own from being added, beyond the day it takes.
- **A Focus ending on a schedule is treated like one switched off by hand.**
  The countdown runs after it.

## Files

Rules, session state, limits, drafts and a log live in
`~/Library/Application Support/FocusGuard/`. `vice.json` holds the limits,
passes settings and friends; `vice-state.json` holds the time used today,
passes, and changes that are waiting. The log records each Focus change,
each session, each page and app blocked, each change to a limit, and each
verdict of the classifier.

## Development

    make test     # state machine and rule matching
    make debug    # debug build in build/
    make install  # release build into /Applications
    make uninstall
    make blocklist  # fetch the adult-domain list again

Debug builds listen for a distributed notification that stands in for macOS
switching a Focus, so a session can be driven from a script. Release builds
don't contain it. A debug build is a separate app to macOS, with its own
bundle identifier, and refuses to start unless `FOCUSGUARD_HOME` points it at
a folder of its own, so it can't touch the installed copy's rules or session.
It also leaves the system proxy setting alone, since that setting is shared
with the installed copy. To test blocking inside other apps with a debug
build, set `FOCUSGUARD_NET=1` and `FOCUSGUARD_PORT` to a free port, with no
session running in the installed copy.

    FOCUSGUARD_HOME=/tmp/fg build/Build/Products/Debug/FocusGuard.app/Contents/MacOS/FocusGuard &
    osascript -l JavaScript -e 'ObjC.import("Foundation");
      $.NSDistributedNotificationCenter.defaultCenter
        .postNotificationNameObjectUserInfoDeliverImmediately(
          "com.mathetic.FocusGuard.debug", "on:My Profile", $(), true)'

The commands are `on:<profile name>`, `off`, `stay` and `end`.

With `FOCUSGUARD_DRY=1` a debug build decides everything and touches
nothing: no browser is read or redirected and no app is closed, and what
would have been done is logged. The limits are driven the same way as
sessions. `tab:<address>` judges an address as a front tab would be,
`limits-edit:<json>` makes one change (the JSON is the form changes are saved
in), `limits-dump` logs what is blocked, `pass-book:<category>|<minutes from
now>|<length>` books a pass, and `settings-pane:<name>` chooses the pane a
snapshot shows. `limits-import:<base64url>` stages a list as the
`focusguard://import` link does (a debug build's link scheme is
`focusguard-debug`, so real links never reach it), `limits-import-apply`
presses Add These and logs what it did, and `limits-import-dismiss` presses
Don't Add. A debug build never sends a text and reads no Messages
database but the one `FOCUSGUARD_CHATDB` names.

With `FOCUSGUARD_HEADLESS=1` as well, a debug build shows nothing at all: no
menu bar item, and windows that are laid out and drawn without appearing on
any screen. `snapshot-drafts:<path>` then writes a picture of the drafts
window to a file, which is how the drafts screens are checked without getting
in the way of whoever is using the Mac.

The settings window is checked the same way. `settings-pane:<name>` chooses a
pane (`today`, `setup`, `social`, `entertainment`, `games`, `adult`, `other`,
`passes`, `friends`, `model`, `review`, or `profile:<id>`; `friends` is the
last part of the passes pane and is scrolled to). `settings-expand:<name>`
opens an item's row by its id, or a folded group by its name
(`pass-rules:<category>`, `adult-what`, `model-wording`, `friend-request`,
`setup-builtin`, `connect:<profile id>`, `hold:<profile id>`).
`settings-size:<w>x<h>` and `settings-scroll:<y>` bring a long pane into view,
and `settings-shot:<path>` writes the picture. Every debug build that is
running hears every command, so prefer `settings-shot:` to `snapshot:` when
another may be running: only a build that knows the command answers it. In a
headless run the sidebar is laid out as a plain column so that it shows in
these pictures: its real see-through material draws nothing into them.

## License

MIT
