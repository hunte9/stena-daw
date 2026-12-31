// SPDX-FileCopyrightText: © 2026 Stena DAW contributors
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Zrythm
import ZrythmStyle

/**
 * Integrated title bar (Logic Pro style), Stena DAW addition.
 *
 * One merged header row: clickable Stena logo at the top-left
 * (About / Preferences / account / Quit, like the Apple menu in
 * Logic Pro), then the regular menus (File Edit View Devices
 * Tools Stem Help, supplied by the caller as the default
 * content), a drag area with the project title, and the window
 * controls at the right. Colors follow the app theme: light
 * theme, light bar; dark theme, dark bar.
 *
 * Only used on Windows (see StenaWindowChrome); elsewhere the
 * native title bar and the separate menu bar stay.
 */
Rectangle {
  id: root

  required property AboutDialog aboutDialog
  // The window this bar belongs to (for drag/maximize/close)
  required property Window appWindow
  required property PreferencesDialog preferencesDialog
  required property StemDialog stemDialog
  required property string titleText

  default property alias menuContent: menuRow.data

  readonly property bool maximized: root.appWindow.visibility === Window.Maximized

  color: ZrythmTheme.cardColor
  implicitHeight: 36

  // Reads the stored Stena account so the logo menu can show the
  // signed-in state. The Stem dialog owns its own client; this
  // one only reads the same stored session and can sign out.
  StenaStemClient {
    id: accountClient
  }

  RowLayout {
    anchors.fill: parent
    spacing: 2

    // Stena logo, top-left, opens the app menu
    ToolButton {
      id: logoButton

      Layout.fillHeight: true
      Layout.preferredWidth: 44
      ToolTip.text: qsTr("Stena DAW")
      ToolTip.visible: hovered

      background: Rectangle {
        color: logoButton.hovered || logoMenu.visible ? ZrythmTheme.buttonBackgroundColor : "transparent"
      }
      contentItem: Image {
        fillMode: Image.PreserveAspectFit
        source: "qrc:/stena/stena-32.png"
        sourceSize.height: 22
        sourceSize.width: 22
      }

      onClicked: logoMenu.open()

      Menu {
        id: logoMenu

        y: logoButton.height

        MenuItem {
          text: qsTr("About Stena DAW")

          onTriggered: root.aboutDialog.open()
        }

        MenuItem {
          text: qsTr("Preferences…")

          onTriggered: root.preferencesDialog.open()
        }

        MenuSeparator {
        }

        MenuItem {
          enabled: false
          text: accountClient.signedIn ? qsTr("Signed in as %1").arg(accountClient.accountEmail) : qsTr("Not signed in")
        }

        MenuItem {
          text: accountClient.signedIn ? qsTr("Sign Out") : qsTr("Sign In…")

          onTriggered: {
            if (accountClient.signedIn)
              accountClient.logout();
            else
              root.stemDialog.open();
          }
        }

        MenuSeparator {
        }

        // Action, not MenuItem: MenuItem has no shortcut property
        // (assigning one is a QML load error that killed startup
        // in run #45/#48); Action inside a Menu becomes a MenuItem
        // and the style shows the shortcut via action.shortcut.
        Action {
          shortcut: StandardKey.Quit
          text: qsTr("Quit Stena DAW")

          onTriggered: root.appWindow.close()
        }
      }
    }

    // File Edit View Devices Tools Stem Help (caller's MainMenuBar)
    RowLayout {
      id: menuRow

      Layout.alignment: Qt.AlignVCenter
      Layout.fillHeight: true
      spacing: 0
    }

    // Drag area with the project title in the middle
    Item {
      id: dragArea

      Layout.fillHeight: true
      Layout.fillWidth: true

      Label {
        anchors.centerIn: parent
        color: palette.text
        elide: Text.ElideMiddle
        opacity: 0.75
        text: root.titleText
        width: Math.min(implicitWidth, parent.width)
      }

      DragHandler {
        target: null

        onActiveChanged: {
          if (active)
            root.appWindow.startSystemMove();
        }
      }

      TapHandler {
        onDoubleTapped: root.toggleMaximized()
      }
    }

    // Window controls
    ToolButton {
      id: minimizeButton

      Layout.fillHeight: true
      Layout.preferredWidth: 46
      text: "─"

      background: Rectangle {
        color: minimizeButton.hovered ? ZrythmTheme.buttonBackgroundColor : "transparent"
      }
      contentItem: Label {
        color: palette.text
        horizontalAlignment: Text.AlignHCenter
        text: minimizeButton.text
        verticalAlignment: Text.AlignVCenter
      }

      onClicked: root.appWindow.showMinimized()
    }

    ToolButton {
      id: maximizeButton

      Layout.fillHeight: true
      Layout.preferredWidth: 46
      text: root.maximized ? "❐" : "□"

      background: Rectangle {
        color: maximizeButton.hovered ? ZrythmTheme.buttonBackgroundColor : "transparent"
      }
      contentItem: Label {
        color: palette.text
        horizontalAlignment: Text.AlignHCenter
        text: maximizeButton.text
        verticalAlignment: Text.AlignVCenter
      }

      onClicked: root.toggleMaximized()
    }

    ToolButton {
      id: closeButton

      Layout.fillHeight: true
      Layout.preferredWidth: 46
      text: "✕"

      background: Rectangle {
        color: closeButton.hovered ? "#E81123" : "transparent"
      }
      contentItem: Label {
        color: closeButton.hovered ? "#FFFFFF" : palette.text
        horizontalAlignment: Text.AlignHCenter
        text: closeButton.text
        verticalAlignment: Text.AlignVCenter
      }

      onClicked: root.appWindow.close()
    }
  }

  function toggleMaximized() {
    if (root.maximized)
      root.appWindow.showNormal();
    else
      root.appWindow.showMaximized();
  }

  Component.onCompleted: StenaWindowChrome.install(root.appWindow)
}
