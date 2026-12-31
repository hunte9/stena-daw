// SPDX-FileCopyrightText: © 2026 Stena DAW contributors
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

#pragma once

#include <QObject>
#include <QWindow>
#include <QtQmlIntegration/qqmlintegration.h>

namespace zrythm::frontends::gui
{

/**
 * @brief Integrated (Logic Pro style) title bar support on Windows.
 *
 * Stena DAW addition (not upstream Zrythm): the project window draws
 * its own header (Stena logo menu + menus + window controls) merged
 * with the app, instead of a native title bar above a separate menu
 * bar. The window keeps its native frame styles
 * (WS_CAPTION | WS_THICKFRAME); a native event filter answers
 * WM_NCCALCSIZE so the client area covers the whole window, and
 * WM_NCHITTEST so the outer few pixels still resize. That keeps
 * Aero snap, drop shadow, taskbar identity and maximize behavior
 * native, unlike Qt::FramelessWindowHint. Dragging is done from QML
 * via Window.startSystemMove(), which also gives edge snapping.
 *
 * Set STENA_NATIVE_TITLEBAR=1 to opt out (native title bar plus the
 * separate menu bar, as before) if the integrated header ever
 * misbehaves on a given machine.
 */
class StenaWindowChrome : public QObject
{
  Q_OBJECT
  QML_ELEMENT
  QML_SINGLETON

  Q_PROPERTY (bool integrated READ integrated CONSTANT)

public:
  explicit StenaWindowChrome (QObject * parent = nullptr);

  /** True when the integrated header should be used. */
  bool integrated () const;

  /**
   * Registers @p window for the integrated chrome. Safe to call
   * repeatedly and on non-Windows platforms (no-op there).
   */
  Q_INVOKABLE void install (QWindow * window);
};

} // namespace zrythm::frontends::gui
