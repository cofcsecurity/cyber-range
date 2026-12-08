# The Blue team packet

`scripts/range-packet.py` builds one PDF per Blue team: cover, contents, a letter from the company, the competition
schedule, rules, scoring, connection details, the team's machines and service checks, communication and reporting, a
quick-start checklist and a glossary. `scripts/range-handout.sh` runs it; to build one by hand:

```
scripts/range-packet.py --team 2 --out packet-team2.pdf     # PDF (needs Chrome); --html writes the HTML instead
```

A finished sample with placeholder addresses and a sample password is in `docs/examples/`. Both PDFs there are built from
the ACMEE setup, one with its logo and one without, for comparison.

What the packet says is generated from the build: the team's size and network, the scored services, whether the VPN, coach
view, spectator view and Help Desk recovery are on, and the recovery delay. It never states how often Red attacks, how many
attacks there are, what they use or what they do; it says only that Red is active, and more or less often on a harder network.
The jump box, coach and spectator limits are written as "by design" notes so nobody takes them for faults.

![Packet cover](screenshots/blue-packet-cover.png) ![Letter](screenshots/blue-packet-letter.png)

## Theme

The packet carries no company name, colors or logo of its own. Each setup may have `setups/<setup>/theme.json`
and an optional logo beside it. With no theme the packet is neutral: a plain wordmark, a dark blue accent, no company text.

```json
{
  "name": "ACMEE Corporation",            "short": "ACMEE",
  "tagline": "Heavy goods, delivered.",   "event": "Cyber Defense Range",
  "logo": "logo.svg",                     "footer": "ACMEE Corporation. Internal.",
  "blurb": "One sentence about the company.",
  "colors": {"ink": "#1d1d1b", "paper": "#ffffff", "accent": "#d8541c", "accent2": "#f2b60f", "tint": "#fdf3e3", "muted": "#6a645c"},
  "fonts":  {"heading": "Rockwell, Georgia, serif", "body": "Georgia, serif", "mono": "Menlo, monospace"},
  "intro": {"title": "A note from Human Resources", "paragraphs": ["..."], "from": "Name", "role": "Title"},
  "glossary_extra": [["Term", "Meaning"]]
}
```

Every field is optional. Colors are `#rgb` or `#rrggbb`; fonts are system font stacks (nothing is fetched from the network).
`logo` is an SVG file in the setup folder, drawn on the cover. The packet falls back to the text wordmark if the file is
missing, is not an SVG, or contains scripts, `foreignObject` or remote links, and says so when it builds. A missing or
unreadable `theme.json`, or a bad color or font value, falls back to the default for that field. `intro` is the company's
own letter and must not hint at Red's methods, the machines' faults or any answer; the packet is for Blue.

`tests/test_packet_theme.py` builds the packet with no theme, a theme with no logo, a broken logo path, a scripted logo and
the ACMEE setup, and checks that the builder itself contains no company strings.
