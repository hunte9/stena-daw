# apply-perf.ps1 - Stena DAW performance + taskbar icon fixes.
#
# Andre's verdict on the run #24 installer (31 Dec 2026): Stem works,
# but the app lags badly scrolling the waveform (even Clear 6), and
# the taskbar icon does not show.
#
# Root causes found in the pinned tree:
# 1. Waveform peaks were recomputed by scanning every sample in each
#    pixel column's range, on the render thread, and arranger loaders
#    are viewport-culled/recreated while scrolling - so scrolling
#    rescanned whole multi-minute stems repeatedly. Fixed by the
#    shared peak-pyramid overlay (files/waveform_canvas_renderer.*)
#    plus a 4096-column cap stretched by paint().
# 2. No explicit Qt Quick RHI backend: on Windows Qt defaults to
#    D3D11, but a stray QT_QUICK_BACKEND/QSG_RHI_BACKEND or driver
#    fallback can silently land on software rendering. Default to
#    d3d11 explicitly (user env still wins).
# 3. Runtime window icon came from upstream-rendered Zrythm PNG/SVG
#    resources, not the Stena icon embedded in the exe, and no
#    AppUserModelID was set - taskbar/pinned identity was upstream
#    or blank. First fix (run #30): qrc .ico + process AUMID +
#    UninstallDisplayIcon. Andre's screenshot still showed a
#    generic/blank taskbar icon. Deeper diagnosis:
#    a. The process AUMID (StenaDAW.App) had NO matching shortcut:
#       CPack's INNOSETUP generator cannot emit the [Icons]
#       AppUserModelID parameter, so the Start Menu/pinned shortcut
#       carried no AUMID. Windows treats the running window as a
#       different identity from the pinned shortcut and does not
#       use the shortcut/exe icon for its taskbar button.
#    b. The window icon itself was a lone QIcon(":/stena/*.ico"):
#       decoding .ico needs the qico imageformat plugin, and
#       QIcon::isNull() is FALSE for an unloadable file, so the
#       fallback never fired and Qt set an empty window icon.
#    c. That qrc was registered on the STATIC qml lib, where the
#       resource object can be dropped by the linker without
#       Q_INIT_RESOURCE.
#    Fix: multi-size PNG window icon (PNG decoding is built into
#    QtGui, no plugin) registered on the exe target itself,
#    availableSizes()-checked fallbacks (.ico, then upstream art),
#    and installer shortcuts created by our own Inno extra script
#    (files/stena-icons.iss) with AppUserModelID matching the
#    process. CPACK_PACKAGE_EXECUTABLES / RUN_EXECUTABLES are
#    removed so CPack does not also emit AUMID-less shortcuts.
# 4. Native white Windows title bar atop the dark app (Preferences
#    screenshot): title bar now follows the app theme on every
#    top-level window (main, Preferences, Stem dialog) via
#    DWMWA_USE_IMMERSIVE_DARK_MODE + Win11 caption colors, hooked
#    to AppSettings::themeModeChanged for runtime toggles. Native
#    drag/snap/close are kept (no frameless custom header).
# 5. Editor "No clip selected" placeholder overflowed short panels
#    (fixed-height vertical column, no clipping): overlay
#    PlaceholderPage.qml is horizontal, centered, auto-scaling and
#    clipped at any panel size, dark and light.
#
# Idempotent; fails loudly and writes nothing when an anchor is
# missing. Pinned upstream: 68ebc90c9c7ca2482f94b8853a4a8b31d9e74262
# (v2.0.0-alpha.10). Run AFTER apply-rebrand.ps1, BEFORE configure.

[CmdletBinding()]
param(
    [string]$SourceRoot = '.',
    [string]$FilesDir,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if (-not $FilesDir) { $FilesDir = Join-Path $PSScriptRoot 'files' }
$root = (Resolve-Path $SourceRoot).Path
$assetsDir = Join-Path $PSScriptRoot '..\rebrand\assets'
# Window-icon artwork: multi-size PNGs extracted from stena-daw.ico
# (same artwork; PNG needs no qico plugin) plus the .ico itself as
# fallback. Committed as .b64 beside the binaries; the workflow
# decode step materializes them before this script runs.
$iconFiles = @('stena-daw.ico', 'stena-16.png', 'stena-24.png',
    'stena-32.png', 'stena-48.png', 'stena-64.png', 'stena-128.png',
    'stena-256.png')

# --- file copies: overlay file -> destination in upstream tree ---
$copies = @(
    @{ Src = 'waveform_canvas_renderer.cpp'; Dst = 'src/frontends/gui/qquick/waveform_canvas_renderer.cpp' },
    @{ Src = 'waveform_canvas_renderer.h';   Dst = 'src/frontends/gui/qquick/waveform_canvas_renderer.h' },
    @{ Src = 'stena-icons.iss';             Dst = 'stena-icons.iss' },
    # Horizontal auto-scaling/clipping placeholder (Editor "No clip
    # selected" overflowed short panels); see overlay header.
    @{ Src = 'PlaceholderPage.qml';         Dst = 'src/frontends/gui/qml/components/basic/PlaceholderPage.qml' }
)

# --- anchored text patches ---
$patches = @(
    @{
        Name = 'main-rhi-backend-and-aumid'
        File = 'src/main.cpp'
        Anchor = '  // GLib integration causes issues so disable (but honor env variable if set)'
        Insert = @'
  // Stena DAW: default to the D3D11 Qt Quick backend on Windows so a
  // driver/env fallback cannot silently land on software rendering
  // (waveform scroll lag). An explicit user env var still wins.
#if defined(Q_OS_WIN)
  if (!qEnvironmentVariableIsSet ("QSG_RHI_BACKEND"))
    {
      qputenv ("QSG_RHI_BACKEND", "d3d11");
    }
  // Stable taskbar/pinned identity matching the installer shortcut.
  SetCurrentProcessExplicitAppUserModelID (L"StenaDAW.App");
#endif

  // GLib integration causes issues so disable (but honor env variable if set)
'@
        Marker = 'StenaDAW.App'
    },
    @{
        Name = 'main-windows-include'
        File = 'src/main.cpp'
        Anchor = '#include <QtGlobal>'
        Insert = @'
#include <QtGlobal>

#if defined(Q_OS_WIN)
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  include <windows.h>
#  include <shobjidl_core.h>
#endif
'@
        Marker = 'shobjidl_core.h'
    },
    @{
        # Whole-block replacement of the upstream window-icon code.
        # Multi-size PNGs first (built-in QtGui PNG decoding, no qico
        # plugin dependency); availableSizes() is the real emptiness
        # test - QIcon::isNull() stays false for an unloadable file,
        # which is why the run #30 .ico-only icon silently produced
        # an empty window icon. Fallbacks: the .ico, then upstream.
        Name = 'app-icon-stena-png'
        File = 'src/frontends/gui/backend/zrythm_application.cpp'
        Anchor = @'
  // Baked PNG sizes serve the sizes title bars and task bars request; the
  // SVG covers any other size
  QIcon app_icon;
  for (const int size : { 16, 22, 24, 32, 48, 64, 128, 256 })
    {
      app_icon.addFile (
        QStringLiteral (":/qt/qml/Zrythm/icons/zrythm-dark/png/zrythm-%1.png")
          .arg (size));
    }
  app_icon.addFile (
    QStringLiteral (":/qt/qml/Zrythm/icons/zrythm-dark/zrythm.svg"));
  setWindowIcon (app_icon);
'@
        Insert = @'
  // Stena DAW taskbar/title icon: multi-size PNGs from our own qrc
  // (same artwork as the exe RT_GROUP_ICON resource). PNG decoding
  // is built into QtGui; a lone .ico QIcon silently stays empty
  // when the qico imageformat plugin is not deployed, and
  // QIcon::isNull() does not detect that - availableSizes() does.
  QIcon app_icon;
  for (const int size : { 16, 24, 32, 48, 64, 128, 256 })
    {
      app_icon.addFile (
        QStringLiteral (":/stena/stena-%1.png").arg (size));
    }
  if (app_icon.availableSizes ().isEmpty ())
    {
      app_icon.addFile (QStringLiteral (":/stena/stena-daw.ico"));
    }
  if (app_icon.availableSizes ().isEmpty ())
    {
      for (const int size : { 16, 22, 24, 32, 48, 64, 128, 256 })
        {
          app_icon.addFile (
            QStringLiteral (
              ":/qt/qml/Zrythm/icons/zrythm-dark/png/zrythm-%1.png")
              .arg (size));
        }
      app_icon.addFile (
        QStringLiteral (":/qt/qml/Zrythm/icons/zrythm-dark/zrythm.svg"));
    }
  setWindowIcon (app_icon);
'@
        Marker = ':/stena/stena-%1.png'
    },
    @{
        # Register the icon qrc on the EXE target, not the static
        # qml lib: resources in a static library can be dropped by
        # the linker when nothing references the initializer.
        Name = 'gui-cmake-icon-resource'
        File = 'src/frontends/gui/CMakeLists.txt'
        Anchor = 'qt_add_resources(zrythm_frontends_gui_qml_lib "rendered_window_icons"'
        Insert = @'
# Stena DAW taskbar/title icon resources (see zrythm_application.cpp).
# On the exe target so the resource object is always linked in.
qt_add_resources(zrythm "stena_window_icon"
  PREFIX "/stena"
  BASE "${CMAKE_CURRENT_SOURCE_DIR}/resources"
  FILES
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-daw.ico"
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-16.png"
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-24.png"
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-32.png"
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-48.png"
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-64.png"
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-128.png"
    "${CMAKE_CURRENT_SOURCE_DIR}/resources/stena-256.png"
)
qt_add_resources(zrythm_frontends_gui_qml_lib "rendered_window_icons"
'@
        Marker = 'stena_window_icon'
    },
    @{
        # Shortcut AppUserModelID must match the process AUMID set in
        # main.cpp, or Windows shows the running app under a generic
        # taskbar icon separate from the pinned shortcut. CPack's
        # INNOSETUP generator has no AppUserModelID variable, so our
        # own extra script creates the shortcuts (and the [Run]
        # entry) and CPack must not emit its AUMID-less ones.
        # Anchors are the POST-REBRAND lines: apply-rebrand.ps1 runs
        # before this script in CI.
        Name = 'innosetup-shortcut-aumid'
        File = 'CMakeLists.txt'
        Anchor = 'set(CPACK_PACKAGE_EXECUTABLES "StenaDAW;Stena DAW")'
        Insert = @'
# Stena DAW: no CPACK_PACKAGE_EXECUTABLES - CPack would emit Start
# Menu/desktop shortcuts without AppUserModelID, mismatching the
# process AUMID (StenaDAW.App, main.cpp) and giving a generic
# taskbar icon. stena-icons.iss creates them with the AUMID.
set(CPACK_INNOSETUP_EXTRA_SCRIPTS "${CMAKE_CURRENT_SOURCE_DIR}/stena-icons.iss")
'@
        Marker = 'CPACK_INNOSETUP_EXTRA_SCRIPTS'
    },
    @{
        Name = 'innosetup-run-executables-own'
        File = 'CMakeLists.txt'
        Anchor = 'set(CPACK_INNOSETUP_RUN_EXECUTABLES "StenaDAW")'
        Insert = '# Stena DAW: post-install launch is the own [Run] entry in stena-icons.iss (CPACK_INNOSETUP_RUN_EXECUTABLES needs CPACK_PACKAGE_EXECUTABLES).'
        Marker = 'own [Run] entry in stena-icons.iss'
    },
    @{
        Name = 'innosetup-uninstall-display-icon'
        File = 'CMakeLists.txt'
        Anchor = 'set(CPACK_INNOSETUP_ICON_FILE "${ZRYTHM_ICO_FILE}")'
        Insert = @'
set(CPACK_INNOSETUP_ICON_FILE "${ZRYTHM_ICO_FILE}")
# Stena DAW: uninstall entry + shortcut icon identity (was empty
# DisplayIcon in verify logs; taskbar icon did not show for Andre)
set(CPACK_INNOSETUP_SETUP_UninstallDisplayIcon "{app}/bin/StenaDAW.exe")
'@
        Marker = 'UninstallDisplayIcon'
    },
    @{
        # Native title bar follows the app theme (Andre: dark theme
        # -> dark title bar, light theme -> light title bar; the
        # white native bar atop the dark Preferences/Stem dialogs
        # looked disjointed). DWM attributes keep native drag, snap
        # and close buttons. Declared directly so windows.h does not
        # pollute this translation unit.
        Name = 'titlebar-dwm-decl'
        File = 'src/frontends/gui/backend/zrythm_application.cpp'
        Anchor = '#include <QWindow>'
        Insert = @'
#include <QWindow>

#if defined(Q_OS_WIN)
extern "C" __declspec (dllimport) long __stdcall DwmSetWindowAttribute (
  void * hwnd, unsigned long attribute, const void * value,
  unsigned long size);
#  pragma comment(lib, "dwmapi.lib")
#endif
'@
        Marker = 'pragma comment(lib, "dwmapi.lib")'
    },
    @{
        Name = 'titlebar-filter-class'
        File = 'src/frontends/gui/backend/zrythm_application.cpp'
        Anchor = @'
constexpr auto kQuitWaitLimit = std::chrono::seconds{ 30 };

} // namespace
'@
        Insert = @'
constexpr auto kQuitWaitLimit = std::chrono::seconds{ 30 };

#if defined(Q_OS_WIN)
// Applies the app theme to native Windows title bars of every
// top-level window (main window, Preferences, Stem dialog, ...):
// DWMWA_USE_IMMERSIVE_DARK_MODE on/off per ThemeMode, plus the
// Windows 11 caption/text/border colors matching the theme card
// surface (ignored with an error return on Windows 10). Re-applies
// when the theme toggles at runtime and when windows are created.
class StenaTitleBarFilter : public QObject
{
public:
  explicit StenaTitleBarFilter (
    utils::AppSettings &settings, QObject * parent)
      : QObject (parent), settings_ (settings)
  {
    connect (
      &settings_, &utils::AppSettings::themeModeChanged, this,
      [this] (utils::AppSettings::ThemeMode) { apply_to_all (); });
  }

  static void apply (QWindow * window, bool dark)
  {
    if (window == nullptr || window->parent () != nullptr)
      {
        return;
      }
    const auto type = window->type ();
    if (
      type != Qt::Window && type != Qt::Dialog && type != Qt::Sheet)
      {
        return;
      }
    // Never force platform-window creation from an event filter:
    // winId() on a window without a handle creates the native
    // window reentrantly (inside Show/WinIdChange delivery),
    // which can recurse or corrupt Qt's window state. Run #45
    // did not open on Andre's PC; only touch windows that
    // already have a native handle.
    if (window->handle () == nullptr)
      {
        return;
      }
    const auto hwnd = reinterpret_cast<void *> (window->winId ());
    if (hwnd == nullptr)
      {
        return;
      }
    const int immersive_dark = dark ? 1 : 0;
    DwmSetWindowAttribute (
      hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &immersive_dark,
      sizeof (immersive_dark));
    // COLORREF is 0x00BBGGRR; both caption colors are gray, so the
    // byte order does not matter here. Dark matches the theme card
    // color #212121, light matches #EDEDED.
    const unsigned long caption = dark ? 0x00212121UL : 0x00EDEDEDUL;
    const unsigned long text = dark ? 0x00FFFFFFUL : 0x00000000UL;
    DwmSetWindowAttribute (
      hwnd, 35 /* DWMWA_CAPTION_COLOR */, &caption, sizeof (caption));
    DwmSetWindowAttribute (
      hwnd, 36 /* DWMWA_TEXT_COLOR */, &text, sizeof (text));
    DwmSetWindowAttribute (
      hwnd, 34 /* DWMWA_BORDER_COLOR */, &caption, sizeof (caption));
  }

  void apply_to_all ()
  {
    const bool dark =
      settings_.themeMode () == utils::AppSettings::ThemeMode::Dark;
    for (QWindow * window : QGuiApplication::topLevelWindows ())
      {
        apply (window, dark);
      }
  }

protected:
  bool eventFilter (QObject * watched, QEvent * event) override
  {
    // Show only, never WinIdChange: reacting to WinIdChange by
    // calling winId() can recreate the platform window that is
    // being torn down and recurse. The caption color only needs
    // to be right when the window becomes visible.
    if (event->type () == QEvent::Show)
      {
        if (auto * window = qobject_cast<QWindow *> (watched))
          {
            apply (
              window, settings_.themeMode ()
                        == utils::AppSettings::ThemeMode::Dark);
          }
      }
    return QObject::eventFilter (watched, event);
  }

private:
  utils::AppSettings &settings_;
};
#endif

} // namespace
'@
        Marker = 'class StenaTitleBarFilter'
    },
    @{
        Name = 'titlebar-install-filter'
        File = 'src/frontends/gui/backend/zrythm_application.cpp'
        Anchor = '  apply_command_line (request);'
        Insert = @'
  apply_command_line (request);
#if defined(Q_OS_WIN)
  // Native title bars follow the app theme (see StenaTitleBarFilter).
  auto * title_bar_filter = new StenaTitleBarFilter (
    impl_->application_core_->app_settings (), this);
  installEventFilter (title_bar_filter);
  title_bar_filter->apply_to_all ();
#endif
'@
        Marker = 'title_bar_filter->apply_to_all'
    }
)

$failures = @()
$planned = @()

foreach ($c in $copies) {
    $src = Join-Path $FilesDir $c.Src
    if (-not (Test-Path $src)) { $failures += "overlay file missing: $src"; continue }
    $planned += "COPY $($c.Src) -> $($c.Dst)"
}
# Overlay guard: refuse to overwrite a PlaceholderPage whose API
# moved upstream (the overlay must keep title/description/icon/
# action/buttonText/tintIcon). Already-overlaid trees pass.
$placeholderDst = Join-Path $root 'src/frontends/gui/qml/components/basic/PlaceholderPage.qml'
if (-not (Test-Path $placeholderDst)) {
    $failures += "PlaceholderPage.qml not found at $placeholderDst - upstream moved it, review the overlay."
} else {
    $placeholderText = [IO.File]::ReadAllText($placeholderDst)
    foreach ($apiMarker in @('property alias title', 'property alias description',
            'property alias icon', 'property alias action',
            'property alias buttonText', 'property bool tintIcon')) {
        if (-not $placeholderText.Contains($apiMarker)) {
            $failures += "PlaceholderPage.qml API marker missing: '$apiMarker' - upstream changed, review ci/perf/files/PlaceholderPage.qml before shipping."
        }
    }
}
foreach ($iconFile in $iconFiles) {
    $iconPath = Join-Path $assetsDir $iconFile
    if (-not (Test-Path $iconPath)) {
        $failures += "Stena icon file missing: $iconPath (workflow .b64 decode step must run first)"
    } else {
        $planned += "COPY ci/rebrand/assets/$iconFile -> src/frontends/gui/resources/$iconFile"
    }
}

$texts = @{}
foreach ($p in $patches) {
    $path = Join-Path $root $p.File
    if (-not $texts.ContainsKey($path)) {
        if (-not (Test-Path $path)) { $failures += "patch target missing: $($p.File)"; continue }
        $texts[$path] = [IO.File]::ReadAllText($path)
    }
    $text = $texts[$path]
    if ($text.Contains($p.Marker)) {
        Write-Host "ALREADY-APPLIED $($p.Name)"
        continue
    }
    $anchorLf = $p.Anchor.Replace('`n', "`n")
    $idx = $text.IndexOf($anchorLf)
    $eol = "`n"
    if ($idx -lt 0) {
        $anchorCrLf = $anchorLf.Replace("`n", "`r`n")
        $idx = $text.IndexOf($anchorCrLf)
        if ($idx -ge 0) { $anchorLf = $anchorCrLf; $eol = "`r`n" }
    }
    if ($idx -lt 0) {
        $failures += "anchor missing for $($p.Name) in $($p.File)"
        continue
    }
    # Here-strings above use real newlines; normalize to target EOL.
    $insert = $p.Insert.Replace("`r`n", "`n").Replace("`n", $eol)
    $texts[$path] = $text.Substring(0, $idx) + $insert + $text.Substring($idx + $anchorLf.Length)
    $planned += "PATCH $($p.Name) in $($p.File)"
}

if ($failures.Count -gt 0) {
    Write-Host '::error::apply-perf failed; nothing written.'
    $failures | ForEach-Object { Write-Host "  FAIL: $_" }
    exit 1
}

$planned | ForEach-Object { Write-Host $_ }
if ($DryRun) { Write-Host 'DryRun: nothing written.'; exit 0 }

foreach ($c in $copies) {
    $dst = Join-Path $root $c.Dst
    Copy-Item (Join-Path $FilesDir $c.Src) $dst -Force
}
foreach ($iconFile in $iconFiles) {
    Copy-Item (Join-Path $assetsDir $iconFile) `
        (Join-Path $root "src/frontends/gui/resources/$iconFile") -Force
}
foreach ($path in $texts.Keys) {
    [IO.File]::WriteAllText($path, $texts[$path])
}
Write-Host 'apply-perf: OK'
