# Stena DAW

Stena DAW is a modified version of the Zrythm DAW (zrythm.org). Not affiliated with or endorsed by the Zrythm project.

This repository contains the CI overlay (GitHub Actions workflow, build/audit/package scripts, and rebrand tooling) used to build Stena DAW for Windows. The workflow fetches the pinned upstream Zrythm source (commit `68ebc90c9c7ca2482f94b8853a4a8b31d9e74262`, v2.0.0-alpha.10), applies the Stena DAW rebrand, and builds with MSVC + Conan on GitHub Actions Windows runners.

Licensed under AGPL-3.0-or-later, same as upstream. Each build publishes a corresponding-source archive artifact alongside the installer. See `ci/README.md` for build details.
