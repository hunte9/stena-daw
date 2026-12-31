// SPDX-FileCopyrightText: © 2026 Stena DAW contributors
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

#include "frontends/gui/backend/stena_window_chrome.h"

#include <QAbstractNativeEventFilter>
#include <QCoreApplication>
#include <QDebug>
#include <QGuiApplication>
#include <QPointer>
#include <QSet>
#include <QTimer>
#include <QWindow>

#if defined(Q_OS_WIN)
#  ifndef WIN32_LEAN_AND_MEAN
#    define WIN32_LEAN_AND_MEAN
#  endif
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  include <windows.h>
#  include <windowsx.h>
#  include <dwmapi.h>
#  pragma comment(lib, "dwmapi.lib")
#endif

namespace zrythm::frontends::gui
{

#if defined(Q_OS_WIN)
namespace
{

/**
 * Native filter implementing the integrated title bar for the
 * registered windows: client area covers the whole window
 * (WM_NCCALCSIZE), the outer border pixels resize
 * (WM_NCHITTEST), everything else stays client so QML receives
 * the input (logo menu, menus, window controls, drag area).
 */
class ChromeFilter : public QAbstractNativeEventFilter
{
public:
  QSet<HWND> windows;

  bool nativeEventFilter (
    const QByteArray &event_type, void * message, qintptr * result) override
  {
    if (event_type != "windows_generic_MSG" || message == nullptr)
      {
        return false;
      }
    auto * msg = static_cast<MSG *> (message);
    if (!windows.contains (msg->hwnd))
      {
        return false;
      }

    switch (msg->message)
      {
      case WM_NCCALCSIZE:
        {
          if (msg->wParam == TRUE)
            {
              auto * params =
                reinterpret_cast<NCCALCSIZE_PARAMS *> (msg->lParam);
              if (IsZoomed (msg->hwnd))
                {
                  // Maximized: inset by the frame thickness so the
                  // window does not cover the taskbar and content
                  // is not clipped by the screen edges.
                  const int frame_x = GetSystemMetrics (SM_CXFRAME)
                                      + GetSystemMetrics (SM_CXPADDEDBORDER);
                  const int frame_y = GetSystemMetrics (SM_CYFRAME)
                                      + GetSystemMetrics (SM_CXPADDEDBORDER);
                  params->rgrc[0].left += frame_x;
                  params->rgrc[0].right -= frame_x;
                  params->rgrc[0].top += frame_y;
                  params->rgrc[0].bottom -= frame_y;
                }
              *result = 0;
              return true;
            }
          return false;
        }
      case WM_NCHITTEST:
        {
          if (IsZoomed (msg->hwnd))
            {
              return false;
            }
          RECT rect{};
          if (!GetWindowRect (msg->hwnd, &rect))
            {
              return false;
            }
          const int x = GET_X_LPARAM (msg->lParam);
          const int y = GET_Y_LPARAM (msg->lParam);
          const int border = 6;
          const bool left = x < rect.left + border;
          const bool right = x >= rect.right - border;
          const bool top = y < rect.top + border;
          const bool bottom = y >= rect.bottom - border;
          qintptr hit = HTCLIENT;
          if (top && left)
            hit = HTTOPLEFT;
          else if (top && right)
            hit = HTTOPRIGHT;
          else if (bottom && left)
            hit = HTBOTTOMLEFT;
          else if (bottom && right)
            hit = HTBOTTOMRIGHT;
          else if (left)
            hit = HTLEFT;
          else if (right)
            hit = HTRIGHT;
          else if (top)
            hit = HTTOP;
          else if (bottom)
            hit = HTBOTTOM;
          // Answer HTCLIENT explicitly too: letting DefWindowProc
          // decide would report HTCAPTION over the top strip (the
          // window still has WS_CAPTION), so the logo/menu/window
          // controls would drag the window instead of receiving
          // clicks. Dragging is QML's startSystemMove() job.
          *result = hit;
          return true;
        }
      default:
        return false;
      }
  }
};

ChromeFilter * chrome_filter ()
{
  static ChromeFilter filter;
  return &filter;
}

bool integrated_enabled ()
{
  return qEnvironmentVariableIsEmpty ("STENA_NATIVE_TITLEBAR");
}

} // namespace
#endif // Q_OS_WIN

StenaWindowChrome::StenaWindowChrome (QObject * parent) : QObject (parent)
{
}

bool
StenaWindowChrome::integrated () const
{
#if defined(Q_OS_WIN)
  return integrated_enabled ();
#else
  return false;
#endif
}

void
StenaWindowChrome::install (QWindow * window)
{
#if defined(Q_OS_WIN)
  if (window == nullptr || !integrated_enabled ())
    {
      return;
    }
  // Defer until the window is actually shown and has a platform
  // handle. install() is called from StenaTitleBar's
  // Component.onCompleted, i.e. while the ProjectWindow QML is
  // still being created and before show(): calling winId() there
  // forces early platform-window creation and SetWindowPos(
  // SWP_FRAMECHANGED) then runs WM_NCCALCSIZE reentrantly inside
  // QML object creation. Run #45 did not open on Andre's PC at
  // all; never touch the native window before it exists on
  // screen. If it never gets a handle, the native title bar
  // simply stays and the app still opens.
  QPointer<QWindow> guard (window);

  auto apply = [guard] {
    if (guard == nullptr || !integrated_enabled ()
        || guard->handle () == nullptr)
      {
        return;
      }
    static const bool filter_installed = [] {
      QCoreApplication::instance ()->installNativeEventFilter (
        chrome_filter ());
      return true;
    }();
    Q_UNUSED (filter_installed);

    const auto hwnd = reinterpret_cast<HWND> (guard->winId ());
    if (hwnd == nullptr || chrome_filter ()->windows.contains (hwnd))
      {
        return;
      }
    chrome_filter ()->windows.insert (hwnd);
    qInfo ("StenaWindowChrome: integrated title bar installed");

    // Keep the DWM drop shadow with the client area covering the
    // whole window.
    const MARGINS margins{ 0, 0, 1, 0 };
    DwmExtendFrameIntoClientArea (hwnd, &margins);

    // Recompute the frame so WM_NCCALCSIZE takes effect.
    SetWindowPos (
      hwnd, nullptr, 0, 0, 0, 0,
      SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
  };

  if (window->isVisible () && window->handle () != nullptr)
    {
      // Already on screen: apply on the next event-loop turn, not
      // reentrantly inside QML creation.
      QTimer::singleShot (0, window, apply);
    }
  else
    {
      QObject::connect (
        window, &QWindow::visibleChanged, window,
        [apply] (bool visible) {
          if (visible)
            {
              QTimer::singleShot (0, apply);
            }
        },
        Qt::SingleShotConnection);
    }
#else
  Q_UNUSED (window);
#endif
}

} // namespace zrythm::frontends::gui
