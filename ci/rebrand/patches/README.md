# patches/ — script-only for now (decision + rationale)

**Decision: no `.patch` files yet. `../apply-rebrand.ps1` is the only
rebrand mechanism for the first CI build.**

Why:

1. **No verified source context locally.** The pinned checkout is on
   orange; this patch set was written from the audit, not from reading
   the tree line by line. A `.patch` file needs exact context lines —
   guessed context simply fails to apply, with a worse error message
   than the script's named-rule failure.
2. **Anchors fail louder than patches.** Each script rule names the
   surface, verifies its anchor, checks idempotency, and reports
   before/after lines. When alpha upstream moves a string, CI says
   exactly which rule broke. `git apply` says "patch does not apply".
3. **Branding strings are the wrong shape for patches.** CPack lines,
   Qt identity calls, icon copies — small, scattered, mechanical.
   Structural code (About credit insertion, multi-select drag,
   updater) is the opposite: that belongs in reviewed fork commits,
   not in either patches or string swaps.

What goes where, permanently:

| Change kind | Mechanism |
|---|---|
| Branding string swaps, asset copies | `apply-rebrand.ps1` rules |
| Structural/feature code | Normal commits in the fork repo, one feature per commit |
| Frozen record of a shipped rebrand | `patches/0001-rebrand-<pin>.patch`, generated after the fact (below) |

## Freezing the record after the first successful CI run

In the CI checkout (or a local clone at the pin), after
`apply-rebrand.ps1` succeeds:

```powershell
git diff --stat
git diff > ci/rebrand/patches/0001-rebrand-68ebc90c.patch
```

Commit that file with the pin in its name. It is provenance for the
AGPL corresponding-source offer ("exact pinned commit + our changes")
and a reviewable snapshot — not an input to the build. If the script
and the frozen patch ever disagree, the script + `rebrand-report.txt`
from the actual build win; regenerate the record.

When to revisit: if a future rebrand step needs multi-line structural
edits that are still purely branding (e.g. rewriting an About QML
block), add it as a numbered patch applied by CI *after* the script,
with the same fail-loudly rule (`git apply --check` first, non-zero
exit stops the build). Until then, script-only keeps the surface
small and reviewable.
