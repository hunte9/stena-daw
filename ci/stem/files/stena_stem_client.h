// SPDX-FileCopyrightText: © 2026 Stena DAW contributors
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QtQmlIntegration/qqmlintegration.h>

class QNetworkAccessManager;
class QNetworkReply;
class QTimer;

namespace zrythm::frontends::gui
{

/**
 * @brief Client for the Stena Splitter stem server (stem.stena.my.id).
 *
 * Stena DAW addition (not upstream Zrythm): submits a song link or a
 * local audio file to the Stena Splitter backend, polls the job with
 * stage/percent, supports cancelling the server job, downloads the
 * finished stems (FLAC) plus songform chapters, and reports local
 * file paths so the QML dialog can import them as tracks.
 *
 * The backend's stem endpoints currently accept requests without a
 * token (the old API stays open for old Stena Splitter clients), so
 * login is optional: when the user signs in with their Stena
 * Splitter account the session token is sent as a Bearer header and
 * stored in QSettings only when "keep signed in" was chosen.
 */
class StenaStemClient : public QObject
{
  Q_OBJECT
  QML_ELEMENT

  Q_PROPERTY (bool busy READ busy NOTIFY busyChanged)
  Q_PROPERTY (int percent READ percent NOTIFY percentChanged)
  Q_PROPERTY (QString stageText READ stageText NOTIFY stageTextChanged)
  Q_PROPERTY (QString songTitle READ songTitle NOTIFY songTitleChanged)
  Q_PROPERTY (bool signedIn READ signedIn NOTIFY signedInChanged)
  Q_PROPERTY (QString accountEmail READ accountEmail NOTIFY signedInChanged)

public:
  explicit StenaStemClient (QObject * parent = nullptr);
  ~StenaStemClient () override;

  bool    busy () const { return busy_; }
  int     percent () const { return percent_; }
  QString stageText () const { return stage_text_; }
  QString songTitle () const { return song_title_; }
  bool    signedIn () const { return !token_.isEmpty (); }
  QString accountEmail () const { return account_email_; }

  /**
   * @brief Stem a song from a link (YouTube etc.).
   * @param mode One of "biasa13", "clear6", "biasa6".
   */
  Q_INVOKABLE void startFromLink (const QString &url, const QString &mode);

  /**
   * @brief Stem a local audio file (wav/flac/m4a/mp3, max 200 MB).
   * @param mode One of "biasa13", "clear6", "biasa6".
   */
  Q_INVOKABLE void startFromFile (const QString &path, const QString &mode);

  /** @brief Cancel the running job on the server and locally. */
  Q_INVOKABLE void cancel ();

  /** @brief Sign in with a Stena Splitter account (optional). */
  Q_INVOKABLE void
  login (const QString &email, const QString &password, bool keepSignedIn);

  /** @brief Sign out and forget the stored token. */
  Q_INVOKABLE void logout ();

Q_SIGNALS:
  void busyChanged ();
  void percentChanged ();
  void stageTextChanged ();
  void songTitleChanged ();
  void signedInChanged ();

  /**
   * @brief Stems downloaded and ready to import.
   * @param filePaths Local FLAC paths, in track order.
   * @param stemNames Display names matching @p filePaths.
   * @param markers Songform chapters: [{name, time}] (seconds).
   */
  void finished (
    const QStringList  &filePaths,
    const QStringList  &stemNames,
    const QVariantList &markers);
  void failed (const QString &message);
  void cancelled ();
  void loginFailed (const QString &message);

private:
  void setBusy (bool busy);
  void setProgress (int percent, const QString &stageText);
  void setSongTitle (const QString &title);

  void submitJob (QNetworkReply * reply);
  void pollStatus ();
  void downloadStems ();
  void downloadNextStem ();
  void fetchSongform ();
  void finishWithError (const QString &message);
  void cleanupJob ();

  QNetworkAccessManager * nam_ = nullptr;
  QTimer *                poll_timer_ = nullptr;
  QNetworkReply *         active_reply_ = nullptr;

  bool    busy_ = false;
  int     percent_ = 0;
  QString stage_text_;
  QString song_title_;
  QString token_;
  QString account_email_;
  bool    keep_signed_in_ = false;

  QString     job_id_;
  QString     mode_;
  QString     source_url_;
  QStringList stem_ids_;
  QStringList stem_names_;
  QStringList downloaded_paths_;
  int         download_index_ = 0;
  bool        cancel_requested_ = false;
};

} // namespace zrythm::frontends::gui
