# Stena DAW — GitHub Actions Windows CI (overlay repo)

Status: **repo exists, overlay not yet pushed.** The public repo is
`hunte9/stena-daw` (branch `main`, currently README only). Andre
approved the GitHub Actions Windows CI route (Conan, ~60 packages
incl. Qt built from source) and running the build incl. Conan.
First CI run goal: a **verified vanilla-but-rebranded build** —
upstream pinned commit + rebrand only, no additions. Additions land
in later runs and must not block the first build.

- Pin: `68ebc90c9c7ca2482f94b8853a4a8b31d9e74262` (v2.0.0-alpha.10)
- Product: **Stena DAW** (display), `StenaDAW` (exe/folders/files);
  About credit exactly: "Stena DAW is a modified version of the
  Zrythm DAW (zrythm.org). Not affiliated with or endorsed by the
  Zrythm project."
- Audit basis: `../audit/AUDIT.md`; additions specs: `../additions/`;
  rebrand: `rebrand/README.md`; repo shape: `REPO-LAYOUT.md`.

## 1. Overlay repo — CI + patches only, source fetched in CI

`hunte9/stena-daw` contains **only the CI overlay**:

```
.github/workflows/build-windows.yml
ci/            (scripts, rebrand, this README, REPO-LAYOUT.md)
README.md      (overlay README with the factual credit line)
```

The full upstream Zrythm tree (~170 MB + binaries) is **not** in the
repo — a snapshot push cannot upload it, and it does not need to be
there: the workflow's "Fetch pinned upstream Zrythm source" step
clones `https://github.com/zrythm/zrythm.git` in CI, checks out the
exact pinned commit, inits submodules recursively (incl.
`ext/conan-center-index`, the Qt-recipe fork), and merges the tree
into the workspace root alongside `ci/` and `.github/`. Overlay files
win collisions: our `README.md` stays, upstream's becomes
`UPSTREAM-README.md`; upstream `.github/`/`ci/` (if any) become
`UPSTREAM-.github`/`UPSTREAM-ci`. The upstream `.git` replaces the
overlay `.git` in the build tree (overlay SHA recorded first), so the
ancestry check and the AGPL source archive see the real source.

Why public: GitHub-hosted Windows minutes are free for public repos
(private Windows minutes bill at 2×; a Qt-from-source build burns
hours per cold run), and AGPL-3.0 corresponding source stays
permanently available — the public overlay repo (exact build scripts
+ rebrand patches) plus the per-build source archive artifact (§5)
plus the pinned upstream commit. Trade-off accepted: overlay commits
are world-readable. **No secrets ever in the repo or workflow** (no
tokens, feed credentials, signing keys — CI needs none;
`permissions: contents: read`, `persist-credentials: false`).

Why not the GitHub Fork button / full-tree push: fork keeps the
upstream name/identity (trademark) and invites accidental PRs
upstream; pushing the full tree is not possible via snapshot upload
and would duplicate upstream. Pin + overlay is the corresponding
source, reproducibly.

## 2. What gets pushed (parent does this, once)

Copy from the staging folder `~/workspace/zrythm-daw/ci/`:

- `ci/.github/workflows/build-windows.yml` →
  `.github/workflows/build-windows.yml` (repo root)
- `ci/` → `ci/` (scripts incl. `audit-allowlist.txt`, rebrand,
  README, REPO-LAYOUT) — without the nested `.github/`
- overlay `README.md` at root (factual credit, build status)

Push to `main` triggers the first build (§3). Never commit build
outputs, Conan caches, or credentials.

## 3. Workflow behaviour

Triggers: **push to `main`**, **push of tag `v*`** (release), and
**workflow_dispatch** (manual, with inputs). Push events carry no
inputs, so defaults apply: runner `windows-2025`, version `0.1.0`
(tag name on tag pushes), rebrand required, rebrand strict **off**
(forced **on** for tags; icon assets/About credit not final yet),
`patch_profile_to_runner` **on**, tests on.

`patch_profile_to_runner` default-on (2026-12-30): the Conan profile
wants MSVC `compiler.version=195` (VS 2026) but GitHub
`windows-2025` ships VS 2022 (194). With patching on, the MSVC check
step logs the real `cl.exe` version, warns loudly, patches the
profile down to the runner version (UNTESTED upstream), and the
build actually attempts instead of failing in minute 2. Turn it off
in a manual run once a VS 2026 image exists.

Step order (`.github/workflows/build-windows.yml`):

1. Checkout overlay (`persist-credentials: false`), resolve version.
2. Fetch pinned upstream source + submodules, merge into workspace.
3. Verify pin is ancestor of HEAD; record versions/disk.
4. **AUDIT GATE**: `ci/scripts/audit-conan-recipes.ps1` statically
   scans the 15 exported conan-center-index recipes before any
   recipe Python can run. Pre-audited 2026-12-30 against the real
   `zrythm_fixes` recipes: only xkbcommon flagged (Linux-only
   pkg-config probe + Meson path strings; its `validate()` excludes
   Windows), allowlisted snippet-by-snippet with justification in
   `ci/scripts/audit-allowlist.txt`. Any new hard flag (credential
   env access, raw network, encoded blobs, shell fetchers, dynamic
   exec) fails the build until a human reads and allowlists it.
5. MSVC check vs profile (+ vcvars import), rebrand early so anchor
   misses fail in minutes (`rebrand-report.txt` uploaded always).
6. Python venv + `pip install conan==2.34.0` only (never the full
   `requirements.txt` — boto3/PyGithub/Sphinx have no place in a
   build). Dedicated `CONAN_HOME` in the workspace.
7. `conan config install conan`, local index remote,
   `python tools/export_conan_recipes.py`,
   `conan install . -pr:h msvc_release -pr:b msvc_release
   --build=missing --lockfile=conan.lock`. Conan package cache is
   restored before and saved right after this step (keyed on
   lockfile + profiles + workflow), even if later steps fail.
8. `cmake --preset default -DZRYTHM_TESTS=OFF` (upstream tests are
   not built in release CI: run #7 failed only in a unit-test target,
   `golden_image.h` `predict_paeth` constexpr error C3615 on MSVC 194,
   while app targets reached 1510/1512; `ZRYTHM_TESTS` defaults OFF
   upstream but the `_base` preset forces it ON, CLI `-D` overrides),
   build Release, Inno Setup ensured, package installer + portable
   ZIP (`StenaDAW-<version>-Setup.exe`,
   `StenaDAW-<version>-portable.zip`, `SHA256SUMS.txt`).
9. AGPL corresponding-source archive
   (`StenaDAW-<version>-source.zip`: full tree as built incl.
   rebrand changes, submodule sources, `patches.patch` vs upstream
   HEAD, `SOURCE-INFO.txt` with upstream pin + overlay commit,
   `LICENSES/`, `ci/` + `.github/` from the overlay).
10. Tests-skipped note (not a pass), installer verification (silent install into a path with
    spaces, pre-created empty folder, shortcuts, uninstall entry,
    silent uninstall), artifact uploads (installer/ZIP/hashes,
    source archive, logs; 30-day retention), job summary.

Environment hygiene: **no AWS/GitHub/Apple credentials in the build
env**, never run upstream `scripts/deploy_*`,
`create_github_release.py`, or codesign scripts.

## 4. First run — expectations

- Pushing the overlay to `main` starts it. **Expect hours** on a
  cold cache (Qt 6.12 + ~60 Conan packages from source); warm runs
  reuse the cache. Do not cancel a healthy first run for slowness.
- Likely first-run failures, in order: rebrand anchor misses (fix
  the rule, keep the ID), MSVC 194-vs-195 recipe friction (profile
  patch is untested upstream), Conan recipe friction, 6-hour job
  limit if Qt is slower than hoped, cache exceeding the 10 GB/repo
  limit and evicting itself. Each failure: read the log +
  `rebrand-report.txt`/`audit-report.txt`, fix one thing, re-run;
  the Conan cache warms across failed runs when the save step ran.
- Success = green run + artifacts. That is a *build*, not yet a
  product: no final icon assets, no About credit insertion, no
  additions yet, installer unsigned.

## 5. Download + verify + Andre's manual first install

1. Download artifacts from the run page (they expire in 30 days).
   Verify SHA-256 against `SHA256SUMS.txt` before anything touches
   Andre's PC: `Get-FileHash .\StenaDAW-*.exe -Algorithm SHA256`.
2. Only after icon assets + About credit + `-Strict` rebrand pass
   does a build go to Andre. First install is manual, once.
3. Installer is **unsigned** → SmartScreen: **More info → Run
   anyway**. Say this plainly with the file; no surprises.
4. Test checklist on his real machine (one build, verdict on each):
   installs into a path with spaces (profile
   `C:\Users\ADMIN WAREHOUSE\…`), first install + shortcuts/icon
   incl. taskbar; app opens as "Stena DAW", About credit correct,
   settings/logs under `%LOCALAPPDATA%\StenaDAW\`; demo project
   plays sound (WASAPI), record a few seconds; plugin scan with
   progress, **Waves/WaveShell scan** (individual Waves plugins
   listed? unproven until then); save/reopen a project, `.zpj`
   association must not hijack an existing upstream install.
5. Record verdicts before any addition is declared done. Alpha
   honesty: no plugin sandboxing (a crashing plugin can take the
   DAW down — autosave on), missing v1 features per the audit.

AGPL: every binary handed over ships with the source archive
artifact from the same run (or a link to it + the public overlay
repo at the recorded overlay commit + pinned upstream commit).
Keep `LICENSES/` + attributions inside the installer.

## 6. Publish update feed + source (later, after updater exists)

Only once the in-app updater is integrated and Andre approved the
first manual install: upload installer (+ portable ZIP) to
`https://stem.stena.my.id/updates/` **first**, verify live download
+ SHA-256, **then** write
`https://stem.stena.my.id/updates/zrythm-latest.json`
(`{version, url, size, sha256, notes}`; filenames standardised to
`StenaDAW-…`). Verify feed live. **Never feed-first, never break
`daw-latest.json`** (existing Stena DAW feed stays untouched).
Attach the source archive + SHA256SUMS to a GitHub Release for the
version as well.

## 7. Additions integration order (later runs, one verified build each)

| Order | Addition | Why here |
|---|---|---|
| 1 | Multi-select drag several plugins into a chain (one undo step) | Andre's explicit request; core workflow, touches plugin browser QML/C++ |
| 2 | Free Plugins manager + catalog | Depends on scan paths settled; download-on-demand from official sources only, never bundled/mirrored |
| 3 | Worship template + immediately-playing demo | Must be generated by the pinned build itself (project format breaks between alphas); needs 1–2 stable |
| 4 | Auto-update in-app + installer hardening | Last because it freezes the release machinery (feed, silent install, rollback, anti-loop) |

Standing-rule note: Andre's rule is auto-update from version one.
The first CI build is an internal verification build, not a
delivered product. **The first build Andre installs must either
include the updater (order 4 pulled forward) or be explicitly the
one-time manual install** that the updater version later replaces —
decide with him before §5.

Additions are committed to the overlay as patches applied in CI
(or, if they grow large, as a deliberate repo-shape change) — each
with a feature-by-feature audit against the previous build, CI
green, Andre verdict on his machine before the next starts.

## 8. Risks

- **Alpha pin.** v2.0.0-alpha.10; upstream moves fast, project
  format already broke between alphas, features missing vs v1 (no
  stem export, no plugin sandboxing/bridging, no bounce). Pin stays
  until a deliberate rebase + re-audit.
- **VS2026 / profile 195 vs runner 194.** Mitigated for run #1 by
  `patch_profile_to_runner` default-on (untested upstream — expect
  possible recipe friction, e.g. Qt requiring newer MSVC features).
- **6-hour job limit / 10 GB cache limit.** Cold Qt build could
  approach the job cap; a full Conan cache may evict itself.
  Mitigations: cache saved right after `conan install`, keyed by
  lockfile; split dependency build into its own cached job if the
  timeout hits during `conan install` repeatedly.
- **Unsigned installer.** SmartScreen warning on first install; no
  code-signing certificate budgeted. Honest wording + SHA-256.
- **WaveShell unproven.** Verified only on Andre's laptop with his
  Waves install. Do not promise Waves works before §5.
- **No plugin sandboxing.** A crashing plugin can kill the DAW
  mid-service. Mitigations: autosave, scanner isolation/blacklist,
  honest release notes, save-before-experiment habit.
- **Conan recipes are arbitrary Python.** The 15 exported recipes
  were pre-audited 2026-12-30 (see §3 step 4); the gate re-scans
  every run and fails on new hard flags. Pin + `conan.lock`
  thereafter; no credentials in the build env ever. The remaining
  ~45 ConanCenter packages and CPM fetches (JUCE, VST3 SDK, …) are
  pinned by lockfile/commit per AUDIT.md but not line-audited.
- **Translations still say Zrythm.** Rebrand doesn't touch
  `.ts`/`.po`. Ship English-only first build or do a reviewed
  translation pass — decide before Andre's install.
