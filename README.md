<p align="center">
  <img src="https://i.imageupload.app/e3dd8a1cfc33bdf11280.svg" alt="qany" width="120">
</p>

<p align="center">
  <a href="https://github.com/QexleOSS/qany/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/QexleOSS/qany?style=flat-square"></a>
  <a href="https://github.com/QexleOSS/qany/releases"><img alt="Latest release" src="https://img.shields.io/github/v/release/QexleOSS/qany?style=flat-square"></a>
  <a href="https://www.npmjs.com/package/@qexle/qany"><img alt="npm downloads" src="https://img.shields.io/npm/dt/%40qexle%2Fqany?style=flat-square&label=npm%20downloads"></a>
  <img alt="Zig 0.17.1" src="https://img.shields.io/badge/zig-0.17.1-9caf88?style=flat-square">
</p>

# qany

Zero-dependency keyless web search & fetch in a single Zig binary (`src/main.zig` + sibling modules in `src/`, stdlib only).
No API keys/accounts/cache files/config. 1 static binary for you to install.

<p align="center">
  <img src="https://i.imageupload.app/e0c176686e184bfc3c0a.gif" alt="qany demo (search, docs, fetch & research in a terminal)" width="640">
</p>

## Install

Prebuilt binaries for Linux (x86_64/aarch64), macOS (x86_64/arm64), and
Windows (x86_64/arm64) are on the [Releases page](https://github.com/QexleOSS/qany/releases).
You can find the release history in [CHANGELOG.md](CHANGELOG.md).

```sh
# Linux/macOS
curl -fsSL https://raw.githubusercontent.com/QexleOSS/qany/main/install.sh | sh
# Windows (PowerShell)
irm https://raw.githubusercontent.com/QexleOSS/qany/main/install.ps1 | iex
# npm/bun (any OS; needs Node >= 24/bun at install time)
npm i -g @qexle/qany        # or: bun i -g @qexle/qany
```

Build from source instead (needs Zig 0.17.1):

```sh
zig build-exe -O ReleaseFast src/main.zig -femit-bin=qany              # -> ./qany
zig build-exe -O ReleaseFast -target x86_64-windows src/main.zig -femit-bin=qany.exe  # cross-compile
```

## Usage (nothing to memorize)

```sh
qany where did yazidis originate     # bare words      -> web search
qany https://github.com/owner/repo   # a URL           -> fetch as clean text
qany docs zig http client            # docs + topic    -> official docs, latest first
qany zig docs http client            # same, other order
qany docs python 3.11 asyncio gather # name a version  -> that exact version, not latest
qany research quantum computing history # deeper       -> up to 10 pages fetched, evidence per source
```

Explicit forms also work: `qany search <query>`, `qany fetch <url>`, `qany docs <query>`, `qany research <query>`.
`qany` or `qany help` prints usage.

## How it works

Fetch strips boilerplate (script/style/nav/header/footer) to readable text.
PDF URLs return their extracted text (FlateDecode contents decoded through
each font's ToUnicode map).
GitHub repo URLs return the README (via `raw.githubusercontent.com`); GitHub
`/blob/` URLs return the raw file. Reddit post URLs return the post and
comments from the keyless Arctic Shift archive, and X status URLs return the
tweet via X's syndication endpoint, because both sites block direct fetch.
If a live fetch is refused, qany falls back to the matching Wayback Machine
snapshot.

Search fuses results from DuckDuckGo Lite (workhorse web index), Brave (429s
stdlib-TLS clients from many IPs; fused when it answers), Marginalia (HTML
search needs no key and always runs; its api2 JSON API runs only if you set
your own key (`export MARGINALIA_API_KEY=your-key`)), and Wikipedia (structured facts),
ranked by reciprocal rank. Every source is optional so if you block 1, you'll
still get results from the others.

The answer block is extractive (nothing is generated), qany copies the best
query-matching sentences verbatim from the top fetched pages and the top-8
search-result snippets (pages that block live fetch still answer via their
excerpt), with citations.
It notes when the winning sentence's salient terms also appear in another
independent source (that's only token overlap, not agreement with the claim),
so qany says "matching terms in N other source(s)" rather than corroborated.

Docs mode boosts official-looking hosts (`docs.*`, `/docs/`, and the host
qany infers for the named ecosystem from the results, e.g. `zig` →
`ziglang.org`), prefers `/latest/`/`/stable/` URLs, and demotes old
versioned paths unless you named a version (e.g., `qany docs python 3.11 …`) the exact-version pages get boosted & `/latest/`
loses. When qany identifies that host, it
probes the official `llms-full.txt`/`llms.txt` (latest by definition) and
answers verbatim from it when present.

Research mode runs search with higher limits and lower hit and score
bars. It fetches up to 10 pages (one per host), lists 20 results, and
prints up to six top-scoring sentences, one per source, with duplicates
dropped. Sources that disagree stay visible.

## Star history

<p align="center">
  <a href="https://star-history.com/#QexleOSS/qany&Date"><img alt="Star History Chart" src="https://api.star-history.com/svg?repos=QexleOSS/qany&type=Date" width="640"></a>
</p>
