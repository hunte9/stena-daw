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
 * Completed stems are recorded in a local JSON history in the app
 * data folder (stem-history.json) so they can be re-imported into
 * any project from the dialog's history list without re-stemming;
 * stems already sitting in Documents/Stena DAW Stems from before
 * this feature are seeded into the history on first use.
 *
 * The backend's stem endpoints currently accept requests without a
 * token (the old API stays open for old Stena Splitter clients), so
 * login is optional: when the user signs in with their Stena
 * Splitter account the session token is sent as a Bearer header and
 * stored in the app data folder (stena-account.json) so they stay
 * signed in across restarts until they sign out manually. The
 * server token itself lives 30 days; expiry/rejection is reported
 * as sessionExpired instead of pretending to still be signed in.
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
  /** True when a stored session expired/was rejected: sign in again. */
  Q_PROPERTY (bool sessionExpired READ sessionExpired NOTIFY signedInChanged)
  /**
   * Previous stems, newest first. Each entry is a map with id, title,
   * dateText, modeLabel, stemCount, filesPresent and canRedownload.
   */
  Q_PROPERTY (QVariantList history READ history NOTIFY historyChanged)

public:
  explicit StenaStemClient (QObject * parent = nullptr);
  ~StenaStemClient () override;

  bool    busy () const { return busy_; }
  int     percent () const { return percent_; }
  QString stageText () const { return stage_text_; }
  QString songTitle () const { return song_title_; }
  bool    signedIn () const { return !token_.isEmpty (); }
  QString accountEmail () const { return account_email_; }
  bool    sessionExpired () const { return session_expired_; }
  QVariantList history () const;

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

  /**
   * @brief Sign in with a Stena Splitter account (optional).
   *
   * The session is stored in the app data folder and restored on
   * every start: the user stays signed in until they sign out
   * manually, or the server token expires (30 days server-side) or
   * is rejected (401), which surfaces as sessionExpired.
   */
  Q_INVOKABLE void login (const QString &email, const QString &password);

  /** @brief Sign out and forget the stored token. */
  Q_INVOKABLE void logout ();

  /**
   * @brief Re-import a previous stem into the current project.
   *
   * When the local FLAC files are still on disk this emits finished()
   * immediately, without contacting the server. When files are
   * missing but the server job id is known, the stems are downloaded
   * again first (busy/percent/stageText progress, cancel() stops the
   * download without cancelling the finished server job).
   */
  Q_INVOKABLE void importHistoryEntry (const QString &id);

  /** @brief Remove a history record (local files are kept). */
  Q_INVOKABLE void removeHistoryEntry (const QString &id);

  /** @brief Open the local folder holding a history entry's stems. */
  Q_INVOKABLE void openHistoryFolder (const QString &id);

  /**
   * @brief Reload history from disk and re-scan
   * Documents/Stena DAW Stems for stems not recorded yet.
   */
  Q_INVOKABLE void refreshHistory ();

Q_SIGNALS:
  void busyChanged ();
  void percentChanged ();
  void stageTextChanged ();
  void songTitleChanged ();
  void signedInChanged ();
  void historyChanged ();
  void loginSucceeded (const QString &email);
  void sessionExpiredNotice ();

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
  struct HistoryEntry
  {
    QString      id;
    QString      title;
    QString      date_iso; ///< ISO 8601 local date-time of completion.
    QString      mode;     ///< biasa13/clear6/biasa6, or unknown13/6 seeded.
    QString      job_id;   ///< Empty for seeded entries.
    QString      source_url;
    QString      folder;
    QStringList  files;
    QStringList  stem_names;
    QVariantList markers; ///< [{name, time}] songform chapters.
  };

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

  void loadAccount ();
  void saveAccount () const;
  void expireSession ();

  void loadHistory ();
  void saveHistory () const;
  void seedHistoryFromStemsFolder ();
  void recordHistory (const QVariantList &markers);
  void startHistoryRedownload (const HistoryEntry &entry);
  void finishHistoryRedownload ();

  QNetworkAccessManager * nam_ = nullptr;
  QTimer *                poll_timer_ = nullptr;
  QNetworkReply *         active_reply_ = nullptr;

  bool    busy_ = false;
  int     percent_ = 0;
  QString stage_text_;
  QString song_title_;
  QString token_;
  QString account_email_;
  bool    session_expired_ = false;

  QString     job_id_;
  QString     mode_;
  QString     source_url_;
  QStringList stem_ids_;
  QStringList stem_names_;
  QStringList downloaded_paths_;
  int         download_index_ = 0;
  bool        cancel_requested_ = false;

  QList<HistoryEntry> history_entries_;
  // Non-empty while re-downloading a history entry: cancel() then only
  // stops the download, and completion updates that entry instead of
  // recording a new one or fetching the songform again.
  QString      redownload_entry_id_;
  QVariantList redownload_markers_;
};

} // namespace zrythm::frontends::gui
