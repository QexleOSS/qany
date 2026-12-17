# Changelog

All notable changes to this project will be documented in this file. We follow [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) for format and [Semantic Versioning](https://semver.org/) for version numbers.

## [Unreleased]

## [0.7.0] - 2026-12-17

### Added

- Versioned docs queries whose matching-version results miss the topic probe up to two other official results with a version segment rewritten to the requested version & front the first fetched page that carries the topic.

### Changed

- Fetch waits block on I/O events; the 2 ms polling loop is gone. Parallel workers use thread-local arenas, fetched result pages parse inside their fetch worker & the GitHub update check runs on a background thread during the query.
- Search page fetches share a 4-second wait budget; docs `llms.txt` and URL-probe fetches wait 3 seconds per slot.
- GitHub README lookups prefetch the repo API & raw `main`/`master` READMEs in parallel and try fallback names together. Reddit archive post & comment lookups fetch together.
- Sentence scanning cuts repeated scans: lowercase text, token lists & static prefix/substring sets replace case-insensitive searches & candidates exit at the first failed gate. PDF inflation preallocates its buffer & skips image, font-file & cross-reference streams.
- Docs answers drop the ecosystem name from scored terms (`zig` in `docs zig comptime`) and official pages drop the requested version too; hit bars count the remaining terms. A page whose title or URL carries every leading term needs one hit.
- Ecosystem inference accepts host labels & title tokens that extend a 5+ letter ecosystem name; exact host-name matches score 1.5x.

### Fixed

- Official-host checks reject foreign-locale URL paths (`ziglang.org/ko/...`) unless the query names the locale; those results score a twentieth, down from half.
- Numbered list markers (`1.`, `12.`) at a line start or after a colon do not split sentences.
- Terminator-less snippets get a final period when they are a single sentence under 220 characters that ends on a word, carries no dangling stopword and has no trailing punctuation or ellipsis.
- Bullet-prefixed candidates (`- `, `• `), double-dot endings & `summary:`/`abstract:` intros leading with guide or how-to phrasing do not answer.
- Meta lead-ins (`In this chapter`, `As shown below`, `For more details`, `Description: `) & call-to-action phrases (`leave a comment`, `read our guide`, `let us know`) do not answer. Contrast & sequence starters (`However,`, `Furthermore,`, `Additionally,`, `Once installed,`) lose 2.5 points.
- The Wayback fallback runs for HTML bodies; short PDF & plain-text responses skip it.

## [0.6.0] - 2026-12-16

### Added

- Terminal output styling (bold headers/titles, dim hosts/URLs/citations) when stdout is a TTY; off when piped, with `NO_COLOR`, or with `TERM=dumb`, so piped output stays plain.

### Changed

- Search sources, fetched result pages & Brave redirects load in parallel. Completion polling tightens from 10 ms to 2 ms.
- Parallel fetches share one HTTP client, so the TLS certificate bundle loads once per run. Docs `llms.txt`/`llms-full.txt` probes and the site-restricted docs search start during the main search fetch; unversioned-docs URL probes fetch in parallel & Brave parsing overlaps the other search sources. Output is unchanged.
- Large-page scanning speeds up: `indexOfCi` anchors on a needle byte & sentence scoring skips zero-hit candidates early & `collapseWs` builds in a single pass.
- The landing page demo widget is gone, replaced by a demo-unavailable note in the hero.

## [0.5.0] - 2026-12-15

### Added

- Unversioned docs queries with stale or older official pages probe the versionless URL form plus the `latest`, `stable` & `master` forms and front the first fetched page that answers.

### Changed

- X fetches mark note tweets ending mid-word with `… [truncated]`.
- Release and source builds use `-O ReleaseSafe` with runtime safety checks on, so malformed web content panics during the run.
- `require()` of the npm launcher exports its helpers with no side effects; direct runs execute the binary.
- `near me` and `nearby` searches print results with no answer block.
- A relaxed-pass docs answer prints without the official-host match.
- One-term queries print a high-scoring answer (over 6.0) with no definitional pattern.

### Fixed

- Page text drops pilcrow marks (`¶`). Wikipedia citation stripping takes dotted groups (`[1.]`).
- Reddit archive lookups retry on failure, three tries for the post and two for the comments, 500 ms apart.
- Wikipedia search snippets strip citation markers like fetched Wikipedia pages.
- Docs mode ranks unversioned official docs pages ahead of versioned official pages (topical unversioned hits lead).
- Research evidence drops a sentence contained in a printed sentence or containing one, past exact duplicates.
- Comment lines join across a slash break and `//` markers strip before scoring, so commented text can answer.
- Answer tails taken from the last line start with a capital, a digit, or a quote.
- Term hits touching a dot count at most twice per sentence, the second within the first 40 characters. Long terms lose the four-letter prefix fallback; five letters is the shortest prefix.
- Aim-framed meta sentences (`the aim of this study`, `we aimed to`, `systematically review the current evidence`) and `Dive into` starters do not answer. How-to intros promising `easy ways to` or `many ways to` do not answer.
- Two-term `originate` and `origin` asks pass the last-term gate on a strong-pattern sentence hitting the first term.
- Scoring adds 1.5 for a sentence starting with the last query term; `Because` joins the demoted sentence starters.
- Answer scoring subtracts 3.0 for each missing term among the query's last two terms of four letters or more (1.5 when the sentence carries a digit). Fragments with no auxiliary, pattern, or causal marker and three or more commas, a trailing year, or a today-style opening lose 4.0. Shape words sit out the tail count.
- Typo queries can answer: distinct-term checks accept fuzzy hits & a first-term hit satisfies the last-term gate.
- Verbose queries keep their tail terms: contraction fillers (`I'm`, `I've`) are stopwords & `as a result of` and `results in` count as causal.
- Docs answers skip source-view (`/src/*.html`) pages; with a pinned version in the query, the first pass skips pages carrying a different version segment. `legacy.` hosts lose ecosystem inference and score a quarter in docs ranking.
- `figcaption` content drops from extracted page text.
- Answer splitting drops bracketed citation groups after a period (`.[1]`).
- Official-host checks match at a host boundary; substring lookalikes (`notziglang.org`) fail.
- Any `docs` host label counts in docs detection (`en.docs.example.com`).
- Ecosystem inference counts titles naming the ecosystem; regional hosts with two-letter suffixes score a quarter.
- The official-host score boost needs a docs URL or a topical hit in the title or URL.
- Hit bars count content terms; shape words (`explain`, `overview`, `evidence`) sit the count out.
- Fetched-page scoring adds up to 1.5 from query terms of three letters or more present in the result title.
- Docs llms answers on three-or-more-term queries need hits on all but one term.
- Meta phrases (`learn more about`, `we reviewed`, `today's article`) and call-to-action starters (`Find the`, `Order now`, `Get the app`) do not answer.
- Pronoun-led sentences with no query-term hit in the first 40 characters, `this process`-style generics outside the query, missing-space sentence joins & date-led fragments do not answer. Non-ASCII queries reject candidates with no term hit.
- `are a`, `were the` & `been a` count as definitional patterns.
- The `who won` year rule fires with a win token in the sentence; sentences lacking one skip it.
- With three or more distinctive terms, answers fail the gate when both final terms miss (shape words excluded).
- Digit asks add 2.0 when a digit sits within two tokens of a query term.
- A shape-word last term (`explain`, `evidence`) passes the last-term gate at the hit bar.
- `install.ps1` failed every checksum check: a single-match pipeline returned a scalar string & `[0]` took the hash's first character. The match wraps in `@(...)`.
- PDF text extraction hung forever on `/Name` tokens inside CMap sections: the tokenizer did not consume `/`, looping in place.
- `sharedLongTokens` returned 0 on every call (its duplicate scan matched the token being counted first), so no second corroborating answer sentence printed.

## [0.4.0] - 2026-12-15

### Added

- One-term queries print an answer when the sentence carries a definitional pattern (`is a`, `was built`, `born in`).
- `.github/FUNDING.yml` adds GitHub Sponsors and Ko-fi funding links.

### Changed

- Source builds run `zig build-exe -O ReleaseFast src/main.zig` from a `src/` module layout. The binary and CLI stay unchanged.
- Docs mode requires an official-host match when the ecosystem is known, in the first pass and at the answer gate. A `docs.` host or a `/docs/` path alone falls short & relaxed-pass answers need the host match too.
- The release workflow drops the x86_64-linux-musl smoke test step.

### Fixed

- Fetching a PDF printed its raw bytes. PDF URLs return extracted text (FlateDecode streams decoded through each font's ToUnicode map, `Tj`/`TJ` operators, cross-stream content). Other binary responses, with NUL bytes up front, fail with `could not fetch`.
- Answer sentences must hit a distinctive (non-generic) query term. Off-topic pages sharing filler words (`systematic review` for a coffee question) do not answer. Search and research drop results matching no distinctive term; when filler remains alone (web engines failed), qany reports no results.
- `who won X in <year>` answers require the year, a final/title/championship context, or an exact `won`; `previously` wins and `favourites to win` do not answer. `how old` answers require a year-scale unit, so `20 minutes` cannot answer the age of the universe; `age` counts as a hit for `old`.
- Docs mode puts fresh official results ahead of stale official versions (Zig 0.11 docs rank behind fresh results); a topical stale official page fronts third-party results when no fresh official page exists. It counts versions mentioned in snippets when finding the newest version. Docs mode skips Wikipedia generator hits when web engines fail.
- Unknown options (`qany --bogus`, `qany -x`) print usage and exit 2. Meta/intro sentences (`the good news is`, `learning how to`, `don't miss`, `Complete … guide …`) and no-verb title fragments ending in `on <Site>.` do not answer. Meta coverage grows with `we will explore`, `you now know`, `is not just about`, `See the …` starters & numbered headings carrying a year and `-` in the first 70 characters.
- Query terms keep dotted numbers whole (`3.11`) and keep single digits, so `type 2` asks carry the `2`. Candidates naming a different type (`type 1`, `T1D`, `T2D`) do not answer type-number asks.
- Event patterns (`was built`, `founded in`, `born in`, `released in`) count as definitional patterns. Date asks add score when the year follows an event word within 45 characters and the first query term hits before the year.
- URL trimming keeps balanced closing brackets, so `Foo_(bar)` URLs stay whole in fetch arguments.
- Snippets decode HTML entities a second time when an `&` survives the first pass (`&amp;amp;` becomes `&`).
- Multi-word `fetch` arguments with no URL token print usage and exit 2.

## [0.3.1] - 2026-12-14

### Added

- Interactive runs check GitHub for a newer release at most once a day and print a one-line update notice to stderr when one exists. The check compares the `latest` release with the version the release workflow stamps into the binary, throttles on the executable's mtime with no extra file (a read-only install checks every run) & downloads no binary. Source builds (`dev`), non-TTY runs, runs with `CI` set & `QANY_NO_UPDATE_CHECK=1` skip the check. The notice lives in the binary, so npm, `install.sh` & `install.ps1` installs all get it.

### Changed

- The npm launcher needs Node 24 or newer at install time. The package engine floor and the release workflow drop Node 18, 20 & 22.
- Docs mode counts `docs.` hosts and `/docs/` and `/documentation/` paths as official in the first pass. Unversioned queries where official results carry older versions than the newest result skip that filter. Unversioned docs queries without `documentation` search DuckDuckGo for `<query> documentation`.
- Answer scoring drops the hit bar by one when the bar starts over two and the last term is `example`, `syntax`, `definition`, `meaning`, or `code`.
- Installer, launcher & workflow comments drop usage notes and override documentation. The env overrides stay in the code.
- README badge shows npm downloads & the demo image shows research mode.

### Fixed

- Query terms keep bytes outside ASCII, so `café` stays one term. Stem matching accepts a `ve` suffix (`conservation` matches `conserve`).
- Meta phrases (`while researching`, `you may notice`, `this guide will`, `everything you need to know`), candidates with a backslash & fragments ending in `the.`, `a.`, or `for.` do not answer.
- A colon candidate with no auxiliary before or after the colon and two or more commas after the colon counts as a title fragment and does not answer.

## [0.2.0] - 2026-12-14

### Added

- `qany research <query>` fetches up to 10 pages, one page per host, with lower hit and score bars than search. It lists up to 20 results and prints up to six top-scoring sentences, one per source, with duplicate sentences dropped.
- `LICENSE` adds the MIT license text & `package.json` declares `"license": "MIT"`.
- `CHANGELOG.md` starts this changelog, linked from the README.

### Changed

- Docs mode drops the hard-coded ecosystem host list. It infers the official host for the named ecosystem from search results and probes `llms-full.txt` and `llms.txt` on that host.
- Answer scoring handles ordinal terms (`second`, `2nd`), superlative terms (`tallest`, `best`) & words within one edit of a query term. The bar for a second corroborating sentence drops from 5.0 to 4.0.
- Fetch keeps `[n]` citation markers on non-Wikipedia pages. Citation stripping applies to Wikipedia pages.
- `package.json` version moves to 0.2.0; the v0.1.1 tag shipped 0.1.0 there.

### Fixed

- Docs mode counts bare-name and `<name>lang`/`<name>js` hosts as official hosts. Content sites borrowing the ecosystem name, such as `rustfaq.org` for Rust, do not qualify. Localized subdomains (`ko.ziglang.org`) and community hosts (`users.example.com`, `forum.example.com`) do not qualify.
- Docs mode demotes a versioned official page older than the newest version in the results (Zig 0.11.0 std source with results targeting 0.16.0).
- Docs mode falls back to non-official sources when no official page produces a qualifying sentence, so `docs python 3.11 asyncio gather` answers.
- Fetch preserves indentation in `<pre>` blocks, drops Wikipedia navboxes and Sphinx sidebars & anchors on `role="main"` when present.
- Fetch falls back to the Wayback Machine when a live page extracts to near-empty text (bot walls such as Reddit's JS challenge reply 200 with an empty page and give a failure-based fallback no signal). A fetch that extracts to nothing after the fallback exits nonzero and prints no empty page.
- Fetch reads Reddit post URLs from the keyless Arctic Shift archive (post and comments by ID) and X status URLs from Twitter's keyless syndication endpoint. Both lookups fall through to the live/Wayback path on failure.
- Requests time out after 10 seconds when an origin blackholes the connection (`docs rust tokio ...` hung on tokio.rs). The process exits without waiting for the abandoned connection.
- Errors and usage failures print to stderr and exit nonzero. An empty query prints usage.
- Fetch failures print the HTTP status when the server sent one, as in `qany: could not fetch <url> (HTTP 404)`.
- One-edit matching needs the same first letter ("rather" does not match "gather"). Adjacent transposition counts as one edit ("litre" matches "liter") & long misspellings with a different first letter match ("fotosynthesis"). A misspelled term matches its stem ("orginate" matches "origin").
- Matching skips tokens belonging to another query term ("https" gets no match from "HTTP") & "http" gets no hit inside "HTTPS" when both are query terms.
- A strong pattern ("written by", "founded") can answer a short query and satisfies the last-term gate, so "who wrote the play Hamlet" and `"Romeo and Juliet" author` name Shakespeare.
- Caption fragments under 55 characters from fetched pages or snippets answer nothing.
- Long difference questions ("difference between HTTP and HTTPS...") shed filler terms and get answers. A difference asked by negation ("HTTPS encrypts... & HTTP doesn't") qualifies.
- `who won ...` asks require a win-relation token & "who won the last ..." asks require the newest year in the results. Historical, all-time & definitional sentences about the event do not answer.
- Superlative asks reject past holders ("was the tallest ... until 1874") and superlative-initial definition fragments ("Tallest buildings in the world, the highest-... buildings on the globe..."). "has been the tallest" counts as the predicative pattern, so "tallest building in the world" names the Burj Khalifa.
- Adjacent query terms ("heaviest land", "not have moons") earn a phrase bonus and can satisfy the last-term gate with a definitional pattern. Superlatives and negated queries answer the restricted question.
- Category qualifiers outside the query ("in the sea", "on land", "measured from") do not answer unqualified superlatives.
- List intros ("This is a list of the fastest animals...") do not answer.
- `latest version` asks reject not-yet-released announcements and same-major versions older than the newest version in the results. Terminator-less snippet fragments ("Latest Stable Version (0.17.1)...") can answer.
- Negated queries demote sentences carrying no negation.
- `when` sentences with a month but no year rank below dated sentences, so the moon landing ask answers with 1969.
- Spelled-out and single-digit values ("three sides", "has 3 sides") answer how-many asks beside a query term. Query echoes and incidental digits ("at 0 degrees" on a conversion ask) do not & how-many asks get no causal bonus.
- Length, mass, time & money asks need a digit next to a matching unit. Money asks fail when every amount in the sentence reads `$N off` & duration asks need duration context in the sentence.
- The last-term gate accepts a trailing auxiliary ("...does a triangle have").
- Sentence splitting stops at roman-numeral ends ("World War I. Please note..."), keeping headings out of the next sentence.
- Meta sentences mentioning "my guide" or "my tutorial" do not answer how-to asks. Course-teaser sentences ("Learn who said...") do not answer.
- `invented` asks reject improvement sentences. Color asks reject sentences naming a different color in the opening tokens. Etymology sentences fail unless the query asks about etymology.
- Sentences that restate the query answer nothing (six or more tokens, at least half matching query terms).
- Numeric conversions require a digit-bearing sentence containing the number the user gave, so "convert 100 fahrenheit to celsius" answers 37.78 °C. Digit-bearing formulas with `=` pass the code-span check. Conversion preambles ("we first need to know how many...") do not answer quantity asks.
- A definitional sentence can answer a two-term ask with an intent term last ("... work").
- Single-word queries print no arbitrary-sense answer sentence.
- Displayed answer tails must carry the final query term. Headings cannot lend terms to a return-flight or unrelated sentence.
- Origin asks skip a lone candidate reading "exact origin is a matter of dispute".
- A query with no matches prints "no results found" when a source answered & an unreachable-sources message when none did.

## [0.1.1] - 2026-12-13

### Changed

- Rename the npm package from `qany` to `@qexle/qany` and update the README badge, the README install command & the install commands on the project site.

## [0.1.0] - 2026-12-13

### Added

- In the `main.zig` CLI, bare words start a web search, a URL fetches page text, `docs` starts a docs search, & `qany help` prints usage.
- Web search merges results from DuckDuckGo Lite, Brave, Marginalia, & Wikipedia with reciprocal rank scoring. Marginalia HTML search needs no key & its JSON API needs `MARGINALIA_API_KEY` set.
- The answer block prints exact sentences from fetched pages & the top 8 search snippets, with citations & reports matching salient terms in other sources as "matching terms in N other source(s)".
- Fetch mode strips script, style, nav, header, & footer tags and returns readable text. GitHub repo URLs return the README from `raw.githubusercontent.com`, & `/blob/` URLs return the raw file.
- A live fetch that fails falls back to a Wayback Machine snapshot.
- Docs mode boosts hosts that look official, prefers `/latest/` & `/stable/` paths, & demotes old versioned paths unless the query names a version. It probes `/llms-full.txt` & `/llms.txt` on ecosystem hosts & answers from those files if present.
- `install.sh` for Linux & macOS and `install.ps1` for Windows download the release archive for a version, check the archive against `checksums.txt` with SHA-256 if that file downloads, & install the binary to `~/.local/bin` on Linux & macOS or `%LOCALAPPDATA%\Programs\qany` on Windows. `install.ps1` adds that directory to the user PATH.
- `qany.js`, the npm launcher, downloads the prebuilt binary for the current platform into `vendor/` on first run, checks it against `checksums.txt`, & passes arguments & stdio to the binary.
- `index.html`, the project page, has install commands, usage examples, & source notes plus a demo with sample output. You enter text on the page and the demo runs live Wikipedia searches with it.
- The release workflow in `.github/workflows/release.yml` builds binaries for Linux, macOS, & Windows on x86_64 & aarch64, writes `checksums.txt`, creates a GitHub Release with the archives on `v*` tags, & publishes the npm package if you set `NPM_TOKEN`.

### Fixed

- Packaging in `.github/workflows/release.yml` uses `zip -qr` for Windows targets.

[Unreleased]: https://github.com/QexleOSS/qany/compare/v0.7.0...HEAD
[0.7.0]: https://github.com/QexleOSS/qany/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/QexleOSS/qany/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/QexleOSS/qany/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/QexleOSS/qany/compare/v0.3.1...v0.4.0
[0.3.1]: https://github.com/QexleOSS/qany/compare/v0.2.0...v0.3.1
[0.2.0]: https://github.com/QexleOSS/qany/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/QexleOSS/qany/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/QexleOSS/qany/releases/tag/v0.1.0
