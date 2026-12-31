// SPDX-FileCopyrightText: © 2026 Stena DAW contributors
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import Zrythm
import ZrythmStyle

// Stena DAW addition (not upstream Zrythm): Stem menu dialog.
// Paste a link or pick a file, the Stena Splitter server separates
// the stems, and the finished stems land in this project as tracks.
// Previous stems are listed from the local history and can be
// imported into any project without re-stemming.
Dialog {
  id: root

  required property ProjectSession session
  readonly property Project project: session.project

  property string statusMessage: ""
  property bool statusIsError: false
  // True while the running/last job came from the history list, so
  // cancel/finish messages do not claim a server job was cancelled.
  property bool lastWasHistoryImport: false

  readonly property var modeValues: ["biasa13", "clear6", "biasa6"]
  readonly property var trackColors: ["#e5484d", "#f76b15", "#ffb224", "#46a758", "#12a594", "#0090ff", "#6e56cf", "#d6409f", "#8e4ec6", "#30a46c", "#e93d82", "#f5d90a", "#52a9ff"]

  function selectedMode() {
    return root.modeValues[modeCombo.currentIndex];
  }

  function importStems(filePaths, stemNames, markers) {
    const collection = root.project.tracklist.collection;
    const before = collection.rowCount();
    root.session.fileImporter.importFiles(filePaths, 0, null);
    // Color the newly created tracks (best effort; names come from
    // the downloaded file names).
    try {
      const after = collection.rowCount();
      for (let i = before; i < after; ++i) {
        const idx = collection.index(i, 0);
        const track = idx.data(TrackCollection.TrackPtrRole);
        if (track)
          track.color = root.trackColors[(i - before) % root.trackColors.length];
      }
    } catch (e) {
      console.log("Stem track coloring skipped:", e);
    }
    // Songform markers (seconds -> ticks at the project tempo).
    try {
      const markerTrack = root.project.tracklist.singletonTracks.markerTrack;
      const bpm = root.project.tempoMap.baseBpm;
      const ppq = root.project.tempoMap.getPpq();
      if (markerTrack && markers) {
        for (const m of markers) {
          const ticks = Math.round(m.time * bpm / 60 * ppq);
          root.session.arrangerObjectCreator.addMarker(markerTrack, m.name, ticks);
        }
      }
    } catch (e) {
      console.log("Stem markers skipped:", e);
    }
    root.statusIsError = false;
    root.statusMessage = qsTr("Done — %1 stems added as tracks at bar 1. Set the project tempo to the song BPM so the ruler lines up.").arg(filePaths.length);
    if (stemClient.sessionExpired)
      root.statusMessage += " " + qsTr("Your Stena Splitter session expired — sign in again below.");
  }

  implicitHeight: 680
  implicitWidth: 600
  modal: true
  popupType: Popup.Window
  title: qsTr("Stem Song (Stena Splitter)")

  onOpened: {
    stemClient.refreshHistory();
    if (stemClient.sessionExpired && !stemClient.signedIn) {
      root.statusIsError = true;
      root.statusMessage = qsTr("Your Stena Splitter session expired. Sign in again below — stemming also works without signing in.");
    }
  }

  StenaStemClient {
    id: stemClient

    onCancelled: {
      root.statusIsError = false;
      root.statusMessage = root.lastWasHistoryImport ? qsTr("Download cancelled. The stems stay in Previous stems; Import retries the download.") : qsTr("Cancelled. The server job was stopped too.");
    }
    onFailed: message => {
      root.statusIsError = true;
      root.statusMessage = message;
    }
    onFinished: (filePaths, stemNames, markers) => root.importStems(filePaths, stemNames, markers)
    onLoginFailed: message => {
      root.statusIsError = true;
      root.statusMessage = message;
    }
    onLoginSucceeded: email => {
      root.statusIsError = false;
      root.statusMessage = qsTr("Signed in as %1. You stay signed in until you sign out.").arg(email);
      passwordField.text = "";
    }
    onSessionExpiredNotice: {
      root.statusIsError = true;
      root.statusMessage = qsTr("Your Stena Splitter session expired. Sign in again below — stemming also works without signing in.");
    }
  }

  FileDialog {
    id: stemFileDialog

    fileMode: FileDialog.OpenFile
    nameFilters: [qsTr("Audio files (%1)").arg("*.wav *.flac *.m4a *.mp3"), qsTr("All files (%1)").arg("*")]
    title: qsTr("Choose Song File")

    onAccepted: {
      root.statusMessage = "";
      root.lastWasHistoryImport = false;
      stemClient.startFromFile(QmlUtils.toPathString(selectedFile), root.selectedMode());
    }
  }

  ColumnLayout {
    anchors.fill: parent
    spacing: ZrythmTheme.buttonPadding

    Label {
      Layout.fillWidth: true
      text: qsTr("Paste a song link or choose an audio file. Stemming runs on the Stena Splitter server; when it finishes, the stems are added here as tracks.")
      wrapMode: Text.WordWrap
    }

    RowLayout {
      Layout.fillWidth: true

      TextField {
        id: linkField

        Layout.fillWidth: true
        enabled: !stemClient.busy
        placeholderText: qsTr("Paste YouTube / song link…")
      }

      Button {
        enabled: !stemClient.busy && linkField.text.trim().length > 0
        text: qsTr("Stem Link")

        onClicked: {
          root.statusMessage = "";
          root.lastWasHistoryImport = false;
          stemClient.startFromLink(linkField.text, root.selectedMode());
        }
      }
    }

    RowLayout {
      Layout.fillWidth: true

      Label {
        text: qsTr("Stems:")
      }

      ComboBox {
        id: modeCombo

        Layout.fillWidth: true
        enabled: !stemClient.busy
        model: [qsTr("Standard 13 stems"), qsTr("Clear 6 stems"), qsTr("Standard 6 stems")]
      }

      Button {
        enabled: !stemClient.busy
        text: qsTr("Choose File…")

        onClicked: stemFileDialog.open()
      }
    }

    ColumnLayout {
      Layout.fillWidth: true
      visible: stemClient.busy

      Label {
        Layout.fillWidth: true
        elide: Text.ElideRight
        text: stemClient.songTitle.length > 0 ? stemClient.songTitle : qsTr("Stemming…")
      }

      ProgressBar {
        Layout.fillWidth: true
        from: 0
        to: 100
        value: stemClient.percent
      }

      RowLayout {
        Layout.fillWidth: true

        Label {
          Layout.fillWidth: true
          text: stemClient.stageText + "  " + stemClient.percent + "%"
          wrapMode: Text.WordWrap
        }

        Button {
          text: qsTr("Cancel")

          onClicked: stemClient.cancel()
        }
      }
    }

    Label {
      Layout.fillWidth: true
      color: root.statusIsError ? "#e5484d" : palette.text
      text: root.statusMessage
      visible: root.statusMessage.length > 0
      wrapMode: Text.WordWrap
    }

    GroupBox {
      Layout.fillHeight: true
      Layout.fillWidth: true
      title: qsTr("Previous stems")

      ColumnLayout {
        anchors.fill: parent
        spacing: ZrythmTheme.buttonPadding

        Label {
          Layout.fillWidth: true
          text: qsTr("No previous stems yet. Songs you stem will appear here and can be imported into any project without stemming again.")
          visible: historyList.count === 0
          wrapMode: Text.WordWrap
        }

        ListView {
          id: historyList

          Layout.fillHeight: true
          Layout.fillWidth: true
          boundsBehavior: Flickable.StopAtBounds
          clip: true
          model: stemClient.history
          spacing: ZrythmTheme.buttonPadding
          visible: count > 0

          delegate: Rectangle {
            id: historyRow

            required property var modelData

            border.color: palette.mid
            color: palette.base
            height: historyRowLayout.implicitHeight + 16
            radius: 4
            width: historyList.width

            RowLayout {
              id: historyRowLayout

              anchors.fill: parent
              anchors.margins: 8
              spacing: ZrythmTheme.buttonPadding

              ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Label {
                  Layout.fillWidth: true
                  elide: Text.ElideRight
                  font.bold: true
                  text: historyRow.modelData.title
                }

                Label {
                  Layout.fillWidth: true
                  color: palette.placeholderText
                  elide: Text.ElideRight
                  text: {
                    let parts = [historyRow.modelData.dateText, historyRow.modelData.modeLabel, qsTr("%1 stems").arg(historyRow.modelData.stemCount)];
                    if (!historyRow.modelData.filesPresent)
                      parts.push(historyRow.modelData.canRedownload ? qsTr("local files missing — Import downloads again") : qsTr("local files missing"));
                    return parts.filter(p => p.length > 0).join("  •  ");
                  }
                }
              }

              Button {
                enabled: !stemClient.busy
                text: qsTr("Import")

                onClicked: {
                  root.statusMessage = "";
                  root.lastWasHistoryImport = true;
                  stemClient.importHistoryEntry(historyRow.modelData.id);
                }
              }

              Button {
                enabled: !stemClient.busy
                text: qsTr("Folder")

                onClicked: stemClient.openHistoryFolder(historyRow.modelData.id)
              }

              Button {
                enabled: !stemClient.busy
                text: qsTr("Remove")

                onClicked: stemClient.removeHistoryEntry(historyRow.modelData.id)
              }
            }
          }
        }

        Label {
          Layout.fillWidth: true
          color: palette.placeholderText
          text: qsTr("Remove only deletes the history entry; the stem files stay in Documents/Stena DAW Stems.")
          visible: historyList.count > 0
          wrapMode: Text.WordWrap
        }
      }
    }

    GroupBox {
      Layout.fillWidth: true
      title: qsTr("Stena Splitter account (optional)")

      ColumnLayout {
        anchors.fill: parent
        spacing: ZrythmTheme.buttonPadding

        // Signed in: confirmation + account + sign out only. The
        // email/password fields are not shown at all.
        RowLayout {
          Layout.fillWidth: true
          visible: stemClient.signedIn

          Label {
            Layout.fillWidth: true
            elide: Text.ElideRight
            text: qsTr("✓ Signed in as %1").arg(stemClient.accountEmail)
          }

          Button {
            text: qsTr("Sign Out")

            onClicked: {
              stemClient.logout();
              root.statusIsError = false;
              root.statusMessage = qsTr("Signed out. Stemming still works without signing in.");
            }
          }
        }

        // Signed out / session expired: sign-in form.
        Label {
          Layout.fillWidth: true
          text: stemClient.sessionExpired ? qsTr("Session expired — sign in again. Stemming also works without signing in.") : qsTr("Stemming works without signing in. Sign in only if you want jobs tied to your account. You stay signed in until you sign out.")
          visible: !stemClient.signedIn
          wrapMode: Text.WordWrap
        }

        RowLayout {
          Layout.fillWidth: true
          visible: !stemClient.signedIn

          TextField {
            id: emailField

            Layout.fillWidth: true
            placeholderText: qsTr("Email")
            text: stemClient.accountEmail
          }

          TextField {
            id: passwordField

            Layout.fillWidth: true
            echoMode: TextInput.Password
            placeholderText: qsTr("Password")

            onAccepted: {
              if (emailField.text.trim().length > 0 && passwordField.text.length > 0)
                stemClient.login(emailField.text, passwordField.text);
            }
          }

          Button {
            enabled: emailField.text.trim().length > 0 && passwordField.text.length > 0
            text: qsTr("Sign In")

            onClicked: stemClient.login(emailField.text, passwordField.text)
          }
        }
      }
    }
  }

  footer: DialogButtonBox {
    Button {
      DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
      text: qsTr("Close")
    }
  }
}
