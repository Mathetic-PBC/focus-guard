#!/usr/bin/env bash
# Rebuilds App/Resources/adult-hosts.txt, the list of adult sites the Adult
# category blocks by host, from StevenBlack/hosts' "porn-only" list.
#
# The download is treated purely as data. Only well-formed host names are kept
# from it and nothing in it is ever run. A short result means the download
# failed or was cut off, and then the file already in the repository is left
# as it was rather than replaced by a list that blocks less.
set -euo pipefail

SOURCE="https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/porn-only/hosts"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/App/Resources/adult-hosts.txt"
MINIMUM=10000

# Mainstream sites that a bad upstream entry must never block. Only these exact
# hosts are removed: a listed subdomain of one (a single blog on tumblr.com,
# say) is a real entry and stays.
KEEP="google.com reddit.com x.com twitter.com youtube.com wikipedia.org github.com
imgur.com tumblr.com discord.com instagram.com facebook.com amazon.com apple.com
netflix.com linkedin.com medium.com substack.com archive.org bing.com
duckduckgo.com t.co redd.it twitch.tv pinterest.com tiktok.com whatsapp.com
telegram.org microsoft.com stackoverflow.com"

# Sites of written erotica. The rules allow words and block pictures and
# video, so these come off a list that upstream draws more widely. Their
# cam and media hosts stay on it.
KEEP="$KEEP literotica.com forum.literotica.com tags.literotica.com asstr.org
sexstories.com storiesonline.net lushstories.com bdsmlibrary.com nifty.org"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading $SOURCE"
curl -fsSL --max-time 120 -o "$WORK/upstream" "$SOURCE"

# A hosts file line is "0.0.0.0 example.com", sometimes with a trailing
# comment. Everything after the address is a host name; the rest is dropped.
# A host has to look like one (letters, digits and hyphens in dotted labels),
# and the machine's own names and bare addresses are not sites.
LC_ALL=C awk '
    {
        line = tolower($0)
        sub(/#.*/, "", line)
        n = split(line, field, /[ \t\r]+/)
        start = (field[1] == "") ? 2 : 1
        if (field[start] != "0.0.0.0" && field[start] != "127.0.0.1") next
        for (i = start + 1; i <= n; i++) {
            host = field[i]
            sub(/^www\./, "", host)
            if (host !~ /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/) continue
            if (host ~ /\.[0-9]+$/) continue
            if (host == "localhost.localdomain" || host == "broadcasthost" || host ~ /^ip6-/ || host ~ /^localhost\./) continue
            print host
        }
    }
' "$WORK/upstream" | LC_ALL=C sort -u > "$WORK/listed"

LC_ALL=C awk -v keep="$(echo $KEEP)" -v removed="$WORK/removed" '
    BEGIN { n = split(keep, name, / +/); for (i = 1; i <= n; i++) if (name[i] != "") spared[name[i]] = 1 }
    ($0 in spared) { print > removed; next }
    { print }
' "$WORK/listed" > "$WORK/hosts"

count="$(wc -l < "$WORK/hosts" | tr -d ' ')"
if [ "$count" -lt "$MINIMUM" ]; then
    echo "Only $count hosts came back (at least $MINIMUM expected). The download failed or was cut off; $OUT is unchanged." >&2
    exit 1
fi

if [ -s "$WORK/removed" ]; then
    echo "Removed hosts that are kept off this list: $(tr '\n' ' ' < "$WORK/removed")"
else
    echo "Upstream listed none of the hosts kept off this list."
fi

cp "$WORK/hosts" "$OUT.partial"
mv "$OUT.partial" "$OUT"
echo "Wrote $count hosts to $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes)"
