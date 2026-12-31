// SPDX-FileCopyrightText: © 2024-2026 Alexandros Theodotou <alex@zrythm.org>
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl
import QtQuick.Layouts
import ZrythmStyle

// Stena DAW overlay of upstream PlaceholderPage.qml (pinned
// 68ebc90c): horizontal, centered placeholder that auto-scales and
// clips inside its panel at any height/width. The upstream vertical
// column (fixed 128px icon + title + description, no clipping)
// poked through the panel edges when the bottom Editor panel was
// dragged shorter than the column (Andre's light-theme screenshot,
// "No clip selected"). Colors come from the palette, so dark and
// light themes both match. Keep the public API (action, buttonText,
// description, icon, title, tintIcon) identical to upstream.
Item {
  id: root

  property alias action: actionButton.action
  property alias buttonText: actionButton.text
  property alias description: descriptionLabel.text
  property alias icon: placeholderIcon
  property alias title: titleLabel.text
  // Whether to tint the icon with the text color. Leave off for
  // full-color icons (e.g. the logo); symbolic icons want it on.
  property bool tintIcon: true

  // Icon shrinks with the panel and disappears before it can push
  // the text out; text sizes step down on short panels.
  readonly property real iconSize: Math.max(0, Math.min(112, root.height - 40, root.width * 0.28))
  readonly property bool showIcon: iconSize >= 24 && placeholderIcon.status === Image.Ready
  readonly property bool showDescription: descriptionLabel.text !== "" && root.height >= 84
  readonly property bool showButton: (actionButton.action || actionButton.text !== "") && root.height >= 128

  clip: true
  // Fill the parent when placed as a plain child; layout parents (e.g.
  // StackLayout) override these sizes where they manage the item.
  height: parent?.height ?? 0
  implicitHeight: 120
  implicitWidth: 360
  width: parent?.width ?? 0

  RowLayout {
    id: row

    anchors.centerIn: root
    clip: true
    height: Math.max(0, Math.min(root.height - 16, implicitHeight))
    spacing: 18
    width: Math.max(0, Math.min(root.width - 32, 560))

    IconImage {
      id: placeholderIcon

      Layout.alignment: Qt.AlignVCenter
      Layout.preferredHeight: root.iconSize
      Layout.preferredWidth: root.iconSize
      color: root.tintIcon ? root.palette.buttonText : "transparent"
      fillMode: Image.PreserveAspectFit
      sourceSize.height: Math.max(1, Math.ceil(root.iconSize))
      // these ensure SVGs are scaled and not stretched
      sourceSize.width: Math.max(1, Math.ceil(root.iconSize))
      visible: root.showIcon
    }

    ColumnLayout {
      Layout.alignment: Qt.AlignVCenter
      Layout.fillWidth: true
      clip: true
      spacing: 6

      Label {
        id: titleLabel

        Layout.fillWidth: true
        elide: Text.ElideRight
        font.bold: true
        font.pointSize: root.height >= 170 ? 20 : (root.height >= 110 ? 16 : 13)
        horizontalAlignment: Text.AlignLeft
        maximumLineCount: root.height >= 110 ? 2 : 1
        wrapMode: Text.WordWrap
      }

      Label {
        id: descriptionLabel

        Layout.fillWidth: true
        elide: Text.ElideRight
        font.pointSize: 10.5
        horizontalAlignment: Text.AlignLeft
        maximumLineCount: 3
        text: ""
        visible: root.showDescription
        wrapMode: Text.WordWrap

        onLinkActivated: link => {
          console.log("Link clicked:", link);
          Qt.openUrlExternally(link);
        }

        MouseArea {
          acceptedButtons: Qt.NoButton
          anchors.fill: parent
          cursorShape: parent.hoveredLink ? Qt.PointingHandCursor : Qt.ArrowCursor
        }
      }

      Button {
        id: actionButton

        Layout.alignment: Qt.AlignLeft
        Layout.topMargin: 6
        highlighted: true
        visible: root.showButton
      }
    }
  }
}
