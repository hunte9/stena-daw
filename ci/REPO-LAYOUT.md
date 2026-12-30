# Repository layout — `hunte9/stena-daw` (public, overlay repo)

The repo contains **only the CI overlay** (workflow + `ci/` +
README). The upstream Zrythm source is not in the repo; CI fetches
it at the pinned commit `68ebc90c9c7ca2482f94b8853a4a8b31d9e74262`
(v2.0.0-alpha.10) and merges it into the build workspace.
Rationale in `README.md` §1. Items marked *(later)* arrive with the
additions runs.

## In the repo (what gets pushed to `main`)

```
stena-daw/                              <- PUBLIC repo hunte9/stena-daw, branch main
|
|-- .github/
|   `-- workflows/
|       `-- build-windows.yml           <- push main + tags v* + workflow_dispatch;
|                                          fetches pinned upstream in CI (below)
|
|-- ci/                                 <- OURS, copied from ~/workspace/zrythm-daw/ci/
|   |-- README.md                       <- CI sequence, risks, additions order
|   |-- REPO-LAYOUT.md                  <- this file
|   |-- scripts/
|   |   |-- common.ps1                  <- logging helpers for workflow steps
|   |   |-- audit-conan-recipes.ps1     <- AUDIT GATE: static recipe scan
|   |   |-- audit-allowlist.txt         <- justified exceptions (2026-12-30 pre-audit)
|   |   |-- package.ps1                 <- CPack installer + portable ZIP + hashes
|   |   |-- verify-installer.ps1        <- silent install/uninstall smoke checks
|   |   `-- make-source-archive.ps1     <- AGPL corresponding-source archive
|   `-- rebrand/
|       |-- README.md                   <- patch-set plan, surfaces, rebase strategy
|       |-- apply-rebrand.ps1           <- run in CI before configure; -Strict on tags
|       |-- assets/
|       |   |-- README.md               <- placeholder: assets to be supplied
|       |   |-- stena-daw.ico           <- (later) multi-size, tight crop
|       |   |-- splash.png              <- (later)
|       |   |-- logo.png                <- (later)
|       |   `-- logo.svg                <- (later, only if upstream ships one)
|       `-- patches/
|           |-- README.md               <- script-only decision + freeze procedure
|           `-- 0001-rebrand-68ebc90c.patch  <- (later) frozen record after 1st green run
|
`-- README.md                           <- overlay README: factual credit
                                           ("Stena DAW is a modified version of
                                           the Zrythm DAW... not affiliated"),
                                           build status; NO Zrythm branding
```

In the staging folder the workflow lives at
`ci/.github/workflows/build-windows.yml`; it is copied to
`.github/workflows/` at the repo root on push (the nested
`ci/.github/` is not pushed).

## In the CI build workspace (after "Fetch pinned upstream" step)

```
<workspace>/                            <- overlay checkout, then merged
|-- .github/workflows/build-windows.yml <- OURS (overlay wins collisions)
|-- ci/                                 <- OURS
|-- README.md                           <- OURS (overlay README)
|-- UPSTREAM-README.md                  <- upstream README, renamed
|-- UPSTREAM-.github/                   <- upstream .github, if it had one
|-- .git/                               <- UPSTREAM repo at the pin
|                                          (overlay SHA recorded in env +
|                                          SOURCE-INFO.txt; submodule
|                                          gitlinks under .git/modules)
|-- CMakeLists.txt                      <- upstream pinned tree starts here
|-- VERSION.txt                         <- 2.0.0-alpha.10; untouched by rebrand
|-- conanfile.py / conan.lock           <- ~60 deps incl. Qt 6.12; lockfile pins revisions
|-- conan/                              <- profiles (msvc_release, compiler 195), global.conf
|-- package-lock.cmake                  <- CPM pins: JUCE 9.0.4, VST3 SDK, CLAP, ...
|-- src/                                <- C++23 + QML app source
|-- data/                               <- icons/splash/themes (rebrand asset targets)
|-- ext/                                <- vendored libs + conan-center-index submodule
|   `-- conan-center-index/             <- SUBMODULE (upstream fork, Qt recipe);
|                                          AUDIT GATE scans recipes before conan install
|-- doc/                                <- upstream docs (not shipped in Windows build)
|-- scripts/                            <- upstream scripts; deploy/codesign ones
|                                          NEVER run in our CI (credentials by design)
|-- tools/                              <- export_conan_recipes.py, generate_attributions.py
|-- COPYING                             <- AGPL-3.0-or-later + trademark terms; NEVER edited
|-- LICENSES/                           <- all license texts; NEVER edited, shipped in installer
|-- TRADEMARKS.md                       <- upstream policy we comply with; NEVER edited
`-- .gitmodules                         <- upstream submodule pointers, unchanged
```

## Rules that keep this layout honest

- **Corresponding source (AGPL)** = pinned upstream commit
  `68ebc90c…` + this public overlay repo at the built overlay
  commit (scripts + rebrand) + the per-build source archive
  artifact (`StenaDAW-<version>-source.zip`, full tree as built
  incl. `patches.patch` and `SOURCE-INFO.txt` naming both
  commits). Attach the archive to each GitHub Release; hand it
  over with every binary.
- **Rebrand is applied in CI, not committed** (first phase): the
  fetched tree stays a faithful pinned copy, so upstream rebases
  stay clean and every build's exact changes are in
  `rebrand-report.txt` + `patches.patch`. Feature additions
  (multi-drag, Free Plugins, template, updater) are committed to
  the overlay as patches applied in CI — they are source, and
  AGPL wants them visible anyway.
- **Nothing secret, nothing built:** no tokens/keys/credentials,
  no `dist/`, no Conan cache, no installer binaries in git, no
  `secrets.*` references in the workflow. Artifacts live in
  Actions artifacts → manual verified publish to
  `stem.stena.my.id/updates/` (file first, then
  `zrythm-latest.json`; `daw-latest.json` untouched).
- **Names:** `StenaDAW` everywhere (exe, folders, app-data,
  installer filenames); repo/product never contain "Zrythm" as
  branding — the word appears only in factual credit,
  license/copyright notices, upstream file contents, and the
  already-decided feed filename.
- **Pin changes are deliberate:** bumping `UPSTREAM_PIN` in the
  workflow requires a new audit (recipes re-scanned by the gate;
  allowlist re-reviewed) — never a drive-by edit.
