# Rebrand assets — TO BE SUPPLIED (placeholder)

No icon/splash binary exists yet, and none was invented here. Until
these files are supplied, `apply-rebrand.ps1` warns loudly and
`-Strict` fails — a build without them still carries upstream
branding images and **must not be handed to Andre**.

Drop these exact filenames in this folder:

| File | What | Requirements |
|---|---|---|
| `stena-daw.ico` | Windows app/installer/taskbar icon | Multi-size ICO (16/24/32/48/64/128/256), tight crop, legible at 16 px. Stena taskbar lesson: check pinned-taskbar + Desktop + Start Menu, not only inside the exe. |
| `splash.png` | Startup splash image | Same dimensions as the upstream splash it replaces (check the target path/size in `rebrand-report.txt` discovery output on first CI run). Dark + light safe. |
| `logo.png` | In-app logo (About/header) | Transparent background, same aspect as upstream target. |
| `logo.svg` | Vector logo, if upstream ships one | Only needed if discovery finds an upstream `*logo*.svg`; otherwise skip. |

Design direction: Stena family look (headphone-blob mascot family,
matte graphite, English UI, dark-default + light — see
`additions/05-ui-theme-unslop-notes.md`). Must not resemble or reuse
the Zrythm logo (trademark). Andre judges design by first glance
"enak dilihat" — show him the icon/splash as images before the first
installer that carries them, maximised and at taskbar size.

How they are applied: `apply-rebrand.ps1` copies each asset over
every upstream file under `data/`, `src/`, `packaging/`, `resources/`
whose name matches the branding pattern (icon: `zrythm|icon|logo`
`.ico`; splash/logo by name + extension) and lists every target in
`rebrand-report.txt`. If discovery finds no target, the real upstream
path differs — locate it manually and update the script patterns,
never silently skip.
