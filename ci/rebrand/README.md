# Rebrand patch set — Zrythm (pinned) → Stena DAW

Status: **plan + script, not yet run against real source.** The pinned
checkout lives on orange (`/data/zrythm-daw/src`); the first real run is
the first GitHub Actions build (see `../README.md`). Every replacement
anchor is verified at run time and the script fails loudly if an anchor
is missing — expect the first CI run to surface anchor misses to fix.
That is by design: upstream is alpha and moving fast.

- Pinned upstream: `68ebc90c9c7ca2482f94b8853a4a8b31d9e74262`
  (v2.0.0-alpha.10), https://github.com/zrythm/zrythm
- Product name: **Stena DAW** (display), `StenaDAW` (exe / folders /
  package name — no space, avoids path-quoting pain).
- License basis: AGPL-3.0-or-later + Zrythm trademark terms
  (`audit/AUDIT.md`). A modified copy must remove the Zrythm name/logo
  from product branding (no written consent), keep copyright/AGPL
  notices, and ship corresponding source. This patch set is the
  trademark-removal half; the source half is the public repo itself
  (see `../README.md`, `../REPO-LAYOUT.md`).

Safe About credit, exactly this wording (factual, nominative):

> Stena DAW is a modified version of the Zrythm DAW (zrythm.org). Not affiliated with or endorsed by the Zrythm project.

Never "Stena DAW — based on Zrythm" as product name, tagline, installer
title, splash, or About header. The word Zrythm may appear only in
factual credit text like the line above, in license/copyright notices,
and in the corresponding-source offer.

## Naming decisions (one name everywhere)

| Thing | Value |
|---|---|
| Display name | `Stena DAW` |
| Executable | `StenaDAW.exe` |
| Install dir (per-user default) | `%LOCALAPPDATA%\Programs\StenaDAW` (InnoSetup default; verify CPack behaviour on first build) |
| Settings / logs / cache root | `%LOCALAPPDATA%\StenaDAW\` (`logs\`, `cache\`, `Plugins\` under it) |
| CPack package name / vendor | `StenaDAW` / `Stena` |
| Qt organization / application name | `StenaDAW` / `StenaDAW`, display name `Stena DAW` |
| Fork version | `0.1.0` for first Andre build, independent of upstream version; About shows both |
| Update feed | `https://stem.stena.my.id/updates/zrythm-latest.json` (later run; never touch `daw-latest.json`) |

Name standard (resolved 2026-12-30): **`StenaDAW`** everywhere in
`ci/` — exe, folders, app-data (`%LOCALAPPDATA%\StenaDAW\`), installer
filenames (`StenaDAW-<version>-Setup.exe`). An earlier draft name in
`additions/04-…-spec.md` and the example feed is superseded; when the
updater is integrated (later run), use `StenaDAW` consistently in spec,
feed payload, and installer filename — one name, no aliases. The feed URL
itself keeps `zrythm-latest.json` (already decided; it is a URL path,
not product branding, and renaming it later would break shipped
updaters).

## Surfaces to change

Script rule IDs refer to `apply-rebrand.ps1`. **Required** rules fail
the build if their anchor is not found (and not already applied).
**Optional** rules warn loudly in console + report; `-Strict` turns
warnings into failures and is mandatory for any build handed to Andre.

| # | Surface | Change | Rule | Req? |
|---|---|---|---|---|
| 1 | CPack package name / vendor / install directory / executables shortcut name in `CMakeLists.txt` (~line 1428) | Any `CPACK_*` line containing `Zrythm` → `StenaDAW` (line-scoped, so exact variable set can drift) | `cmake-cpack` | Required |
| 2 | InnoSetup branding (AppName/AppPublisher/AppId, wizard images, license page title) | Comes mostly from CPack vars above; script discovery-reports any remaining `INNOSETUP`/`InnoSetup` lines containing `Zrythm` in `CMakeLists.txt` for manual review | `discover-innosetup` | Report |
| 3 | Executable file name | `OUTPUT_NAME` property if an anchor exists → `StenaDAW`. If no anchor: warning + manual patch (add `set_target_properties(<target> PROPERTIES OUTPUT_NAME "StenaDAW")`) before shipping — `zrythm.exe` must not reach Andre | `exe-output-name` | Optional → Strict |
| 4 | App identity in code (`main.cpp` etc.) | `setApplicationName("Zrythm")` → `"StenaDAW"`, `setApplicationDisplayName(...)` → `"Stena DAW"`, `setOrganizationName("Zrythm")` → `"StenaDAW"`, organization domain `zrythm.org` → `stena.my.id` | `qt-identity` | Required (name), Optional (domain) |
| 5 | Window title | Follows display name in Qt/QML in most cases; script discovery-reports QML/C++ `title:`/`setWindowTitle` strings containing `Zrythm` | `discover-window-title` | Report |
| 6 | Settings/log/cache folders | Follow Qt org/app name → `%LOCALAPPDATA%\StenaDAW\…`. Any hard-coded `zrythm` path string in `src/` is discovery-reported; hard-coded paths get a manual patch, never a blind replace (could be a format/plugin path) | `discover-hardcoded-paths` | Report |
| 7 | Icon / `.ico` | Copy `assets/stena-daw.ico` over every upstream `.ico` under `data/`, `src/`, `packaging/`, `resources/` whose name matches `zrythm\|icon\|logo`. No asset supplied yet → loud warning; `-Strict` fails. Multi-size ICO, tight crop (Stena taskbar lesson) | `icon-ico` | Optional → Strict |
| 8 | Splash / logo images | Copy `assets/splash.png` / `assets/logo.png` / `assets/logo.svg` over matching upstream files (name contains `splash`/`logo`, same extension, same dirs as icon). Discovery list always printed so nothing is silently missed | `splash-logo` | Optional → Strict |
| 9 | About dialog | App name via rules 4–5; **credit line inserted manually** (exact wording above) — blind QML insertion is too fragile for alpha UI. Script checks whether the exact credit string exists anywhere in `src/`; absent = loud `MANUAL ACTION REQUIRED` warning, `-Strict` fails | `about-credit-check` | Optional → Strict |
| 10 | User-facing `zrythm.org` links (menus, help) | Discovery-report only. Decision: keep the single factual credit link in About; remove/replace other menu/help links in a manual patch before shipping | `discover-urls` | Report |
| 11 | File association `.zpj` | **Decision: keep the `.zpj` extension** (project-format compatibility is factual, not branding), rebrand ProgID/display to `StenaDAW.Project` / "Stena DAW Project", register per-user, InnoSetup task **unchecked by default** so an existing upstream Zrythm install is never hijacked. Script discovery-reports `zpj` mentions in `CMakeLists.txt`; actual registration change is a manual installer patch (later run, with updater/installer hardening) | `discover-file-assoc` | Report |
| 12 | Translations (`.ts`/`.po`) | **Not touched by the script** (huge diff, format-string risk). Consequence: non-English UI would still say "Zrythm" — trademark exposure. Decision for first Andre build: ship English only (disable/hide other locales) **or** run a reviewed translation pass first. Builder picks, documents in release notes | — | Decision |
| 13 | Docs/manual, `.desktop`, AppImage, DMG | Not in the Windows build path. Must be rebranded or excluded before any Linux/macOS build; script does not touch them | — | Later |
| 14 | Version strings | Upstream `VERSION.txt` untouched (About shows upstream version + commit next to fork version). Installer filename carrying the alpha version on the first CI build is acceptable internally; fork version `0.1.0` naming lands with the updater run | — | Decision |

## What must NOT change

- Copyright notices and per-file license headers, anywhere.
- `LICENSES/` (all of it), `COPYING`, `TRADEMARKS.md`, REUSE metadata.
- Upstream attribution: author names, the factual About credit, the
  corresponding-source offer, attributions/SBOM output
  (`tools/generate_attributions.py` at packaging time).
- Internal identifiers that are not user-facing branding: CMake
  project/target names (`zrythm` target), C++ namespaces, plugin
  format IDs, project file format internals, `ext/` vendored code,
  Conan/CPM dependency names. Renaming these buys nothing legally and
  breaks rebases.
- The script enforces this: explicit per-rule file allowlists, a
  global denylist (`LICENSES/`, `COPYING`, `TRADEMARKS.md`, `ext/`),
  and an assertion that no rule pattern mentions `Copyright`/`LICENSE`.
  It refuses to run on a tree that does not look like the pinned
  checkout (no `CMakeLists.txt` + `VERSION.txt`).

## How patches are kept minimal and reviewable

- **Script-only for string swaps** (`apply-rebrand.ps1`), no `.patch`
  files yet — see `patches/README.md` for the decision and rationale.
- Each rule is one anchored regex with a stable ID, a description, and
  a required/optional flag. The script is **idempotent**: already
  applied = reported as such, not an error; anchor missing *and*
  replacement missing = loud failure (required) — that is the alpha
  drift alarm.
- Every run writes `rebrand-report.txt`: per rule, file, occurrence
  count, before/after line. CI uploads it as an artifact; the diff of
  the checkout (`git diff`) is the reviewable patch. After the first
  successful CI run, freeze that diff as
  `patches/0001-rebrand-<pin>.patch` for provenance (commands in
  `patches/README.md`) — the script stays the mechanism, the frozen
  patch is the record.
- Structural changes (About credit insertion, `OUTPUT_NAME` if no
  anchor, multi-select drag, updater code) are **not** script string
  swaps: they become normal commits in the fork repo, one feature per
  commit, reviewed as diffs. The script only ever does branding
  strings + asset copies.
- `-DryRun` prints everything it would do and writes nothing.
  `-Check` verifies anchors/replacements and exits non-zero on missing
  required anchors — use it on a new upstream pin before rebasing.
  `-Strict` additionally fails on any optional-rule warning (missing
  icon, missing About credit, …) — mandatory for release builds.

## Upstream rebase strategy (when the pin moves)

1. Fetch new upstream tag/commit; note version + project-format
   changes (format already broke between alphas — templates/demo must
   be regenerated by the new build, never hand-carried).
2. Run `apply-rebrand.ps1 -Check` against the new tree. Every failed
   anchor is a deliberate review point: find the moved/renamed string,
   update the rule, keep the rule ID stable.
3. Re-apply feature commits (multi-drag, updater, …) one at a time;
   build + smoke test after each. Never bulk-merge alpha jumps.
4. Re-run with `-Strict`, verify `rebrand-report.txt` + `git diff`
   line by line, regenerate the frozen patch record, update the pin
   in `../README.md` and this file in the same commit.
5. Only then bump fork version and publish (file first, then feed —
   see `../README.md`).

## First-run expectations (honest)

- The script has never run against the real tree. Required anchors are
  written from the audit (`CMakeLists.txt` CPack block ~1428, Qt
  identity calls) with whitespace-tolerant regexes; some may still
  miss. A loud failure with the rule ID + file is the intended
  outcome, not a silent half-rebrand.
- Icon/splash assets do not exist yet (`assets/README.md`). First CI
  build will warn; it must not be handed to Andre until assets +
  About credit + `-Strict` pass.
