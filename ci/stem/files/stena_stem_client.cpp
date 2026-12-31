// SPDX-FileCopyrightText: © 2026 Stena DAW contributors
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

#include "stena_stem_client.h"

#include <algorithm>

#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHttpMultiPart>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QList>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QRegularExpression>
#include <QSettings>
#include <QStandardPaths>
#include <QTimer>
#include <QUrl>
#include <QUuid>
#include <QVariantMap>

namespace zrythm::frontends::gui
{

namespace
{

constexpr auto kApiBase = "https://stem.stena.my.id/stem-splitter/api";
constexpr qint64 kMaxUploadBytes = 200LL * 1024 * 1024;

struct StemDef
{
  const char * id;
  const char * name;
};

// Stem ids/names/order mirror the Stena Splitter backend
// (STEMS13 / STEMS in its server.py).
const QList<StemDef> &
stems_for_mode (const QString &mode)
{
  static const QList<StemDef> k13 = {
    { "lead", "Lead Vocal" },   { "backing", "Backing Vocal" },
    { "kick", "Kick" },         { "snare", "Snare" },
    { "hihat", "Hi-Hat" },      { "toms", "Toms" },
    { "crash", "Crash" },       { "bass", "Bass" },
    { "guitar", "Guitar" },     { "piano", "Piano" },
    { "strings", "Strings" },   { "wind", "Wind" },
    { "synth", "Synth" },
  };
  static const QList<StemDef> k6 = {
    { "vocals", "Vocals" }, { "drums", "Drums" },   { "bass", "Bass" },
    { "other", "Other" },   { "guitar", "Guitar" }, { "piano", "Piano" },
  };
  return mode == QStringLiteral ("biasa13") ? k13 : k6;
}

// Backend contract: stem_mode "13"/"6" + quality "standar"/"clear".
void
mode_params (const QString &mode, QString &stemMode, QString &quality)
{
  if (mode == QStringLiteral ("biasa13"))
    {
      stemMode = QStringLiteral ("13");
      quality = QStringLiteral ("standar");
    }
  else if (mode == QStringLiteral ("clear6"))
    {
      stemMode = QStringLiteral ("6");
      quality = QStringLiteral ("clear");
    }
  else
    {
      stemMode = QStringLiteral ("6");
      quality = QStringLiteral ("standar");
    }
}

QString
stage_label (const QString &stage)
{
  if (stage == QStringLiteral ("queued"))
    return QStringLiteral ("Waiting in queue on the stem server…");
  if (stage == QStringLiteral ("uploading"))
    return QStringLiteral ("Uploading to the stem server…");
  if (stage == QStringLiteral ("running"))
    return QStringLiteral ("Separating stems on the server…");
  if (stage == QStringLiteral ("downloading"))
    return QStringLiteral ("Collecting stems on the server…");
  if (stage == QStringLiteral ("converting"))
    return QStringLiteral ("Converting stems…");
  return QStringLiteral ("Working on the stem server…");
}

QJsonObject
parse_json (QNetworkReply * reply, bool &ok)
{
  const auto doc = QJsonDocument::fromJson (reply->readAll ());
  ok = doc.isObject ();
  return ok ? doc.object () : QJsonObject{};
}

QString
error_message (const QJsonObject &obj, const QString &fallback)
{
  const auto msg = obj.value (QStringLiteral ("error")).toString ();
  return msg.isEmpty () ? fallback : msg;
}

QString
stems_root_dir ()
{
  const auto base =
    QStandardPaths::writableLocation (QStandardPaths::DocumentsLocation);
  return base + QStringLiteral ("/Stena DAW Stems");
}

QString
account_file_path ()
{
  const auto base =
    QStandardPaths::writableLocation (QStandardPaths::AppDataLocation);
  return base + QStringLiteral ("/stena-account.json");
}

QString
history_file_path ()
{
  const auto base =
    QStandardPaths::writableLocation (QStandardPaths::AppDataLocation);
  return base + QStringLiteral ("/stem-history.json");
}

QString
mode_label (const QString &mode)
{
  if (mode == QStringLiteral ("biasa13"))
    return QStringLiteral ("Standard 13");
  if (mode == QStringLiteral ("clear6"))
    return QStringLiteral ("Clear 6");
  if (mode == QStringLiteral ("biasa6"))
    return QStringLiteral ("Standard 6");
  if (mode == QStringLiteral ("unknown13"))
    return QStringLiteral ("13 stems");
  return QStringLiteral ("6 stems");
}

// Stem display name from a downloaded file name
// ("<Title> - 03 Kick.flac" -> "Kick"); falls back to the base name.
QString
stem_name_from_file_name (const QString &fileName)
{
  static const QRegularExpression re (
    QStringLiteral (R"( - \d{2} (.+)\.flac$)"),
    QRegularExpression::CaseInsensitiveOption);
  const auto match = re.match (fileName);
  return match.hasMatch () ? match.captured (1)
                           : QFileInfo (fileName).completeBaseName ();
}

} // namespace

StenaStemClient::StenaStemClient (QObject * parent)
    : QObject (parent), nam_ (new QNetworkAccessManager (this)),
      poll_timer_ (new QTimer (this))
{
  poll_timer_->setInterval (3000);
  connect (
    poll_timer_, &QTimer::timeout, this, &StenaStemClient::pollStatus);

  loadAccount ();
  loadHistory ();
}

StenaStemClient::~StenaStemClient () = default;

void
StenaStemClient::setBusy (bool busy)
{
  if (busy_ == busy)
    return;
  busy_ = busy;
  Q_EMIT busyChanged ();
}

void
StenaStemClient::setProgress (int percent, const QString &stageText)
{
  percent = qBound (0, percent, 100);
  if (percent_ != percent)
    {
      percent_ = percent;
      Q_EMIT percentChanged ();
    }
  if (stage_text_ != stageText)
    {
      stage_text_ = stageText;
      Q_EMIT stageTextChanged ();
    }
}

void
StenaStemClient::setSongTitle (const QString &title)
{
  if (song_title_ == title)
    return;
  song_title_ = title;
  Q_EMIT songTitleChanged ();
}

namespace
{
QNetworkRequest
make_request (const QString &path, const QString &token)
{
  QNetworkRequest req{ QUrl (QString::fromLatin1 (kApiBase) + path) };
  req.setHeader (
    QNetworkRequest::UserAgentHeader, QStringLiteral ("StenaDAW/0.1"));
  if (!token.isEmpty ())
    req.setRawHeader ("Authorization", ("Bearer " + token).toUtf8 ());
  return req;
}
} // namespace

void
StenaStemClient::startFromLink (const QString &url, const QString &mode)
{
  if (busy_)
    return;
  const auto trimmed = url.trimmed ();
  if (!trimmed.startsWith (QStringLiteral ("http://"))
      && !trimmed.startsWith (QStringLiteral ("https://")))
    {
      Q_EMIT failed (QStringLiteral (
        "Paste a valid song link starting with http:// or https://"));
      return;
    }
  mode_ = mode;
  source_url_ = trimmed;
  cancel_requested_ = false;
  setSongTitle (QString{});
  setBusy (true);
  setProgress (2, QStringLiteral ("Sending link to the stem server…"));

  QString stemMode;
  QString quality;
  mode_params (mode, stemMode, quality);
  const QJsonObject payload{
    { QStringLiteral ("url"), trimmed },
    { QStringLiteral ("format"), QStringLiteral ("flac") },
    { QStringLiteral ("stem_mode"), stemMode },
    { QStringLiteral ("quality"), quality },
  };
  auto req = make_request (QStringLiteral ("/import-url"), token_);
  req.setHeader (QNetworkRequest::ContentTypeHeader, "application/json");
  active_reply_ = nam_->post (
    req, QJsonDocument (payload).toJson (QJsonDocument::Compact));
  connect (active_reply_, &QNetworkReply::finished, this, [this] () {
    auto * reply = active_reply_;
    active_reply_ = nullptr;
    submitJob (reply);
  });
}

void
StenaStemClient::startFromFile (const QString &path, const QString &mode)
{
  if (busy_)
    return;
  const QFileInfo info (path);
  if (!info.isFile ())
    {
      Q_EMIT failed (QStringLiteral ("That audio file could not be found."));
      return;
    }
  if (info.size () > kMaxUploadBytes)
    {
      Q_EMIT failed (QStringLiteral (
        "That file is larger than 200 MB, the stem server limit."));
      return;
    }
  mode_ = mode;
  source_url_.clear ();
  cancel_requested_ = false;
  setSongTitle (info.completeBaseName ());
  setBusy (true);
  setProgress (2, QStringLiteral ("Uploading song to the stem server…"));

  QString stemMode;
  QString quality;
  mode_params (mode, stemMode, quality);

  auto * multi = new QHttpMultiPart (QHttpMultiPart::FormDataType);
  const auto add_field = [multi] (const QString &name, const QString &value) {
    QHttpPart part;
    part.setHeader (
      QNetworkRequest::ContentDispositionHeader,
      QStringLiteral ("form-data; name=\"%1\"").arg (name));
    part.setBody (value.toUtf8 ());
    multi->append (part);
  };
  add_field (QStringLiteral ("format"), QStringLiteral ("flac"));
  add_field (QStringLiteral ("stem_mode"), stemMode);
  add_field (QStringLiteral ("quality"), quality);

  auto * file = new QFile (path, multi);
  if (!file->open (QIODevice::ReadOnly))
    {
      multi->deleteLater ();
      setBusy (false);
      Q_EMIT failed (QStringLiteral ("That audio file could not be opened."));
      return;
    }
  QHttpPart filePart;
  filePart.setHeader (
    QNetworkRequest::ContentDispositionHeader,
    QStringLiteral ("form-data; name=\"file\"; filename=\"%1\"")
      .arg (info.fileName ()));
  filePart.setBodyDevice (file);
  multi->append (filePart);

  auto req = make_request (QStringLiteral ("/upload"), token_);
  active_reply_ = nam_->post (req, multi);
  multi->setParent (active_reply_);
  connect (
    active_reply_, &QNetworkReply::uploadProgress, this,
    [this] (qint64 sent, qint64 total) {
      if (total > 0)
        setProgress (
          2 + static_cast<int> (sent * 13 / total),
          QStringLiteral ("Uploading song to the stem server…"));
    });
  connect (active_reply_, &QNetworkReply::finished, this, [this] () {
    auto * reply = active_reply_;
    active_reply_ = nullptr;
    submitJob (reply);
  });
}

void
StenaStemClient::submitJob (QNetworkReply * reply)
{
  reply->deleteLater ();
  if (!busy_)
    return; // cancel() already reported the cancellation
  if (cancel_requested_)
    {
      cleanupJob ();
      Q_EMIT cancelled ();
      return;
    }
  bool       ok = false;
  const auto obj = parse_json (reply, ok);
  const int  status =
    reply->attribute (QNetworkRequest::HttpStatusCodeAttribute).toInt ();
  if (status == 401)
    {
      expireSession ();
      finishWithError (QStringLiteral (
        "Your Stena Splitter session expired. Sign in again, then "
        "retry — stemming also works without signing in."));
      return;
    }
  if (!ok || (status != 200 && status != 201))
    {
      finishWithError (error_message (
        obj,
        QStringLiteral (
          "The stem server did not accept the song. Check your "
          "connection and try again.")));
      return;
    }
  job_id_ = obj.value (QStringLiteral ("job_id")).toString ();
  const auto song = obj.value (QStringLiteral ("song")).toString ();
  if (!song.isEmpty ())
    setSongTitle (song);
  if (job_id_.isEmpty ())
    {
      finishWithError (
        QStringLiteral ("The stem server returned no job id."));
      return;
    }
  if (obj.value (QStringLiteral ("status")).toString ()
      == QStringLiteral ("done"))
    {
      // Duplicate of an already-finished job: stems are ready now.
      setProgress (90, QStringLiteral ("Stems already on the server…"));
      downloadStems ();
      return;
    }
  setProgress (5, stage_label (QStringLiteral ("queued")));
  poll_timer_->start ();
  pollStatus ();
}

void
StenaStemClient::pollStatus ()
{
  if (job_id_.isEmpty () || cancel_requested_)
    return;
  auto * reply = nam_->get (
    make_request (QStringLiteral ("/jobs/") + job_id_, token_));
  connect (reply, &QNetworkReply::finished, this, [this, reply] () {
    reply->deleteLater ();
    if (cancel_requested_ || job_id_.isEmpty ())
      return;
    const int status =
      reply->attribute (QNetworkRequest::HttpStatusCodeAttribute).toInt ();
    if (status == 401)
      {
        poll_timer_->stop ();
        expireSession ();
        finishWithError (QStringLiteral (
          "Your Stena Splitter session expired. Sign in again, then "
          "retry — stemming also works without signing in."));
        return;
      }
    bool       ok = false;
    const auto obj = parse_json (reply, ok);
    if (!ok)
      return; // transient: keep polling
    const auto stage = obj.value (QStringLiteral ("stage")).toString ();
    const auto song = obj.value (QStringLiteral ("song")).toString ();
    if (!song.isEmpty ())
      setSongTitle (song);
    if (stage == QStringLiteral ("done"))
      {
        poll_timer_->stop ();
        setProgress (90, QStringLiteral ("Downloading stems…"));
        downloadStems ();
      }
    else if (stage == QStringLiteral ("error"))
      {
        poll_timer_->stop ();
        finishWithError (error_message (
          obj,
          obj.value (QStringLiteral ("message")).toString ().isEmpty ()
            ? QStringLiteral ("Stemming failed on the server.")
            : obj.value (QStringLiteral ("message")).toString ()));
      }
    else if (stage == QStringLiteral ("cancelled"))
      {
        poll_timer_->stop ();
        cleanupJob ();
        Q_EMIT cancelled ();
      }
    else
      {
        const int percent =
          obj.value (QStringLiteral ("percent")).toInt (10);
        // Server percent tops out at 100; keep headroom for download.
        setProgress (qMin (percent, 88), stage_label (stage));
      }
  });
}

void
StenaStemClient::downloadStems ()
{
  stem_ids_.clear ();
  stem_names_.clear ();
  for (const auto &def : stems_for_mode (mode_))
    {
      stem_ids_.append (QString::fromLatin1 (def.id));
      stem_names_.append (QString::fromLatin1 (def.name));
    }
  downloaded_paths_.clear ();
  download_index_ = 0;
  downloadNextStem ();
}

void
StenaStemClient::downloadNextStem ()
{
  if (cancel_requested_)
    {
      cleanupJob ();
      Q_EMIT cancelled ();
      return;
    }
  if (download_index_ >= stem_ids_.size ())
    {
      fetchSongform ();
      return;
    }
  const int total = static_cast<int> (stem_ids_.size ());
  setProgress (
    90 + download_index_ * 9 / qMax (total, 1),
    QStringLiteral ("Downloading stem %1 of %2…")
      .arg (download_index_ + 1)
      .arg (total));

  const auto stemId = stem_ids_.at (download_index_);
  auto *     reply = nam_->get (make_request (
    QStringLiteral ("/jobs/%1/stems/%2.flac").arg (job_id_, stemId),
    token_));
  active_reply_ = reply;
  connect (reply, &QNetworkReply::finished, this, [this, reply, stemId] () {
    reply->deleteLater ();
    if (active_reply_ == reply)
      active_reply_ = nullptr;
    if (!busy_)
      return; // cancel() already reported the cancellation
    if (cancel_requested_)
      {
        cleanupJob ();
        Q_EMIT cancelled ();
        return;
      }
    const int status =
      reply->attribute (QNetworkRequest::HttpStatusCodeAttribute).toInt ();
    const auto data = reply->readAll ();
    if (status == 401)
      {
        expireSession ();
        finishWithError (QStringLiteral (
          "Your Stena Splitter session expired while downloading. "
          "Sign in again, then import from Previous stems to retry "
          "the download."));
        return;
      }
    if (status != 200 || data.isEmpty ())
      {
        finishWithError (QStringLiteral (
                           "Downloading the %1 stem failed. The job is "
                           "still on the server; try again.")
                           .arg (stemId));
        return;
      }
    QDir dir (stems_root_dir ());
    if (!dir.exists ())
      dir.mkpath (QStringLiteral ("."));
    QString safeTitle = song_title_.isEmpty ()
                          ? QStringLiteral ("Song")
                          : song_title_;
    safeTitle.replace (
      QRegularExpression (QStringLiteral ("[^A-Za-z0-9 _-]")),
      QStringLiteral ("_"));
    const auto fileName =
      QStringLiteral ("%1 - %2 %3.flac")
        .arg (safeTitle.left (60))
        .arg (download_index_ + 1, 2, 10, QLatin1Char ('0'))
        .arg (stem_names_.at (download_index_));
    const auto path = dir.filePath (fileName);
    QFile      out (path);
    if (!out.open (QIODevice::WriteOnly) || out.write (data) != data.size ())
      {
        finishWithError (QStringLiteral (
          "Could not save stems into Documents/Stena DAW Stems."));
        return;
      }
    out.close ();
    downloaded_paths_.append (path);
    ++download_index_;
    downloadNextStem ();
  });
}

void
StenaStemClient::fetchSongform ()
{
  if (!redownload_entry_id_.isEmpty ())
    {
      finishHistoryRedownload ();
      return;
    }
  setProgress (99, QStringLiteral ("Looking up song sections…"));
  const QJsonObject payload{
    { QStringLiteral ("title"), song_title_ },
    { QStringLiteral ("url"), source_url_ },
  };
  auto req = make_request (QStringLiteral ("/songform"), token_);
  req.setHeader (QNetworkRequest::ContentTypeHeader, "application/json");
  auto * reply = nam_->post (
    req, QJsonDocument (payload).toJson (QJsonDocument::Compact));
  connect (reply, &QNetworkReply::finished, this, [this, reply] () {
    reply->deleteLater ();
    if (!busy_ || cancel_requested_)
      return; // cancelled while looking up sections: do not import
    if (reply->attribute (QNetworkRequest::HttpStatusCodeAttribute).toInt ()
        == 401)
      expireSession (); // stems are already here; still import them
    QVariantList markers;
    bool         ok = false;
    const auto   obj = parse_json (reply, ok);
    if (ok && obj.value (QStringLiteral ("found")).toBool ())
      {
        for (const auto &ch :
             obj.value (QStringLiteral ("chapters")).toArray ())
          {
            const auto c = ch.toObject ();
            const auto name = c.value (QStringLiteral ("name")).toString ();
            const double time = c.value (QStringLiteral ("time")).toDouble (-1);
            if (!name.isEmpty () && time >= 0)
              markers.append (QVariantMap{
                { QStringLiteral ("name"), name },
                { QStringLiteral ("time"), time } });
          }
      }
    const auto paths = downloaded_paths_;
    const auto names = stem_names_;
    recordHistory (markers);
    cleanupJob ();
    setProgress (100, QStringLiteral ("Stems added to the project."));
    Q_EMIT finished (paths, names, markers);
  });
}

void
StenaStemClient::cancel ()
{
  if (!busy_)
    return;
  cancel_requested_ = true;
  poll_timer_->stop ();
  if (active_reply_ != nullptr)
    active_reply_->abort ();
  // Re-downloading a history entry must not cancel the (already
  // finished) server job; only a live stemming job is cancelled.
  if (!job_id_.isEmpty () && redownload_entry_id_.isEmpty ())
    {
      // Batal must really cancel the server job (Andre's rule).
      auto * reply = nam_->post (
        make_request (
          QStringLiteral ("/jobs/%1/cancel").arg (job_id_), token_),
        QByteArray{});
      connect (reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
    }
  cleanupJob ();
  Q_EMIT cancelled ();
}

void
StenaStemClient::login (const QString &email, const QString &password)
{
  // Always request the long-lived (30 day) server session: the user
  // stays signed in until they sign out manually.
  const QJsonObject payload{
    { QStringLiteral ("email"), email.trimmed () },
    { QStringLiteral ("password"), password },
    { QStringLiteral ("keep_signed_in"), true },
  };
  auto req = make_request (QStringLiteral ("/auth/login"), QString{});
  req.setHeader (QNetworkRequest::ContentTypeHeader, "application/json");
  auto * reply = nam_->post (
    req, QJsonDocument (payload).toJson (QJsonDocument::Compact));
  connect (reply, &QNetworkReply::finished, this, [this, reply, email] () {
    reply->deleteLater ();
    bool       ok = false;
    const auto obj = parse_json (reply, ok);
    const auto token = obj.value (QStringLiteral ("token")).toString ();
    if (!ok || token.isEmpty ())
      {
        Q_EMIT loginFailed (error_message (
          obj, QStringLiteral ("Sign-in failed. Check email and password.")));
        return;
      }
    token_ = token;
    account_email_ = email.trimmed ();
    session_expired_ = false;
    saveAccount ();
    Q_EMIT signedInChanged ();
    Q_EMIT loginSucceeded (account_email_);
  });
}

void
StenaStemClient::logout ()
{
  if (!token_.isEmpty ())
    {
      auto * reply = nam_->post (
        make_request (QStringLiteral ("/auth/logout"), token_),
        QByteArray{});
      connect (reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
    }
  token_.clear ();
  account_email_.clear ();
  session_expired_ = false;
  QFile::remove (account_file_path ());
  QSettings settings; // legacy storage from before app-data account file
  settings.remove (QStringLiteral ("stenaStem/token"));
  settings.remove (QStringLiteral ("stenaStem/email"));
  Q_EMIT signedInChanged ();
}

void
StenaStemClient::finishWithError (const QString &message)
{
  cleanupJob ();
  Q_EMIT failed (message);
}

void
StenaStemClient::cleanupJob ()
{
  poll_timer_->stop ();
  job_id_.clear ();
  active_reply_ = nullptr;
  redownload_entry_id_.clear ();
  redownload_markers_.clear ();
  setBusy (false);
}


// ------------------------------------------------------------------
// Account session (app data, permanent until manual sign-out)
// ------------------------------------------------------------------

void
StenaStemClient::loadAccount ()
{
  QFile file (account_file_path ());
  if (file.open (QIODevice::ReadOnly))
    {
      const auto obj =
        QJsonDocument::fromJson (file.readAll ()).object ();
      account_email_ = obj.value (QStringLiteral ("email")).toString ();
      token_ = obj.value (QStringLiteral ("token")).toString ();
      const auto expires = QDateTime::fromString (
        obj.value (QStringLiteral ("expires_at")).toString (), Qt::ISODate);
      if (!token_.isEmpty () && expires.isValid ()
          && QDateTime::currentDateTime () > expires)
        {
          // Past the server token's 30 day lifetime: do not pretend
          // to still be signed in.
          token_.clear ();
          session_expired_ = true;
          saveAccount ();
        }
      return;
    }
  // Migrate a session stored by older builds in QSettings.
  QSettings settings;
  token_ = settings.value (QStringLiteral ("stenaStem/token")).toString ();
  account_email_ =
    settings.value (QStringLiteral ("stenaStem/email")).toString ();
  if (!token_.isEmpty ())
    {
      saveAccount ();
      settings.remove (QStringLiteral ("stenaStem/token"));
      settings.remove (QStringLiteral ("stenaStem/email"));
    }
}

void
StenaStemClient::saveAccount () const
{
  const auto path = account_file_path ();
  QDir ().mkpath (QFileInfo (path).absolutePath ());
  const QJsonObject obj{
    { QStringLiteral ("email"), account_email_ },
    { QStringLiteral ("token"), token_ },
    // Server keep-signed-in tokens live 30 days; recorded so an
    // expired session is detected on start, not only on a 401.
    { QStringLiteral ("expires_at"),
      token_.isEmpty ()
        ? QString{}
        : QDateTime::currentDateTime ()
            .addDays (30)
            .toString (Qt::ISODate) },
  };
  QFile out (path + QStringLiteral (".tmp"));
  if (!out.open (QIODevice::WriteOnly))
    return;
  out.write (QJsonDocument (obj).toJson (QJsonDocument::Compact));
  out.close ();
  QFile::remove (path);
  QFile::rename (path + QStringLiteral (".tmp"), path);
}

void
StenaStemClient::expireSession ()
{
  if (token_.isEmpty () && session_expired_)
    return;
  token_.clear ();
  session_expired_ = true;
  saveAccount (); // keeps the email for prefill, drops the dead token
  Q_EMIT signedInChanged ();
  Q_EMIT sessionExpiredNotice ();
}

// ------------------------------------------------------------------
// Stem history (local JSON in the app data folder)
// ------------------------------------------------------------------

QVariantList
StenaStemClient::history () const
{
  QVariantList list;
  for (const auto &entry : history_entries_)
    {
      bool files_present = !entry.files.isEmpty ();
      for (const auto &file : entry.files)
        if (!QFileInfo::exists (file))
          files_present = false;
      const auto date =
        QDateTime::fromString (entry.date_iso, Qt::ISODate);
      list.append (QVariantMap{
        { QStringLiteral ("id"), entry.id },
        { QStringLiteral ("title"), entry.title },
        { QStringLiteral ("dateText"),
          date.isValid ()
            ? date.toString (QStringLiteral ("d MMM yyyy, HH:mm"))
            : QString{} },
        { QStringLiteral ("modeLabel"), mode_label (entry.mode) },
        { QStringLiteral ("stemCount"),
          static_cast<int> (entry.files.size ()) },
        { QStringLiteral ("filesPresent"), files_present },
        { QStringLiteral ("canRedownload"), !entry.job_id.isEmpty () },
      });
    }
  return list;
}

void
StenaStemClient::loadHistory ()
{
  history_entries_.clear ();
  QFile file (history_file_path ());
  if (file.open (QIODevice::ReadOnly))
    {
      const auto doc = QJsonDocument::fromJson (file.readAll ());
      const auto entries =
        doc.object ().value (QStringLiteral ("entries")).toArray ();
      for (const auto &value : entries)
        {
          const auto obj = value.toObject ();
          HistoryEntry entry;
          entry.id = obj.value (QStringLiteral ("id")).toString ();
          entry.title = obj.value (QStringLiteral ("title")).toString ();
          entry.date_iso = obj.value (QStringLiteral ("date")).toString ();
          entry.mode = obj.value (QStringLiteral ("mode")).toString ();
          entry.job_id = obj.value (QStringLiteral ("job_id")).toString ();
          entry.source_url =
            obj.value (QStringLiteral ("source_url")).toString ();
          entry.folder = obj.value (QStringLiteral ("folder")).toString ();
          for (const auto &f :
               obj.value (QStringLiteral ("files")).toArray ())
            entry.files.append (f.toString ());
          for (const auto &n :
               obj.value (QStringLiteral ("stem_names")).toArray ())
            entry.stem_names.append (n.toString ());
          for (const auto &m :
               obj.value (QStringLiteral ("markers")).toArray ())
            {
              const auto marker = m.toObject ();
              entry.markers.append (QVariantMap{
                { QStringLiteral ("name"),
                  marker.value (QStringLiteral ("name")).toString () },
                { QStringLiteral ("time"),
                  marker.value (QStringLiteral ("time")).toDouble () } });
            }
          if (!entry.id.isEmpty () && !entry.files.isEmpty ())
            history_entries_.append (entry);
        }
    }
  seedHistoryFromStemsFolder ();
  Q_EMIT historyChanged ();
}

void
StenaStemClient::saveHistory () const
{
  const auto path = history_file_path ();
  QDir ().mkpath (QFileInfo (path).absolutePath ());
  QJsonArray entries;
  for (const auto &entry : history_entries_)
    {
      QJsonArray files;
      for (const auto &f : entry.files)
        files.append (f);
      QJsonArray names;
      for (const auto &n : entry.stem_names)
        names.append (n);
      QJsonArray markers;
      for (const auto &m : entry.markers)
        {
          const auto marker = m.toMap ();
          markers.append (QJsonObject{
            { QStringLiteral ("name"),
              marker.value (QStringLiteral ("name")).toString () },
            { QStringLiteral ("time"),
              marker.value (QStringLiteral ("time")).toDouble () } });
        }
      entries.append (QJsonObject{
        { QStringLiteral ("id"), entry.id },
        { QStringLiteral ("title"), entry.title },
        { QStringLiteral ("date"), entry.date_iso },
        { QStringLiteral ("mode"), entry.mode },
        { QStringLiteral ("job_id"), entry.job_id },
        { QStringLiteral ("source_url"), entry.source_url },
        { QStringLiteral ("folder"), entry.folder },
        { QStringLiteral ("files"), files },
        { QStringLiteral ("stem_names"), names },
        { QStringLiteral ("markers"), markers },
      });
    }
  const QJsonObject root{
    { QStringLiteral ("version"), 1 },
    { QStringLiteral ("entries"), entries },
  };
  // Write to a temp file then replace, so a crash mid-write cannot
  // truncate the history.
  QFile out (path + QStringLiteral (".tmp"));
  if (!out.open (QIODevice::WriteOnly))
    return;
  out.write (QJsonDocument (root).toJson (QJsonDocument::Indented));
  out.close ();
  QFile::remove (path);
  QFile::rename (path + QStringLiteral (".tmp"), path);
}

void
StenaStemClient::seedHistoryFromStemsFolder ()
{
  // Stems downloaded before the history feature (or copied in by
  // hand) sit in Documents/Stena DAW Stems, either flat with
  // "<Title> - NN <Stem>.flac" names or in one subfolder per song.
  // Seed any group whose files are not recorded yet. Seeded entries
  // have no server job id, so they cannot be re-downloaded.
  const QDir root (stems_root_dir ());
  if (!root.exists ())
    return;

  QStringList known_files;
  for (const auto &entry : history_entries_)
    known_files += entry.files;

  struct Group
  {
    QString     title;
    QString     folder;
    QStringList files;
    QDateTime   newest;
  };
  QList<Group> groups;
  const auto   add_file = [&groups] (
                            const QString &title, const QString &folder,
                            const QFileInfo &info) {
    for (auto &group : groups)
      if (group.title == title && group.folder == folder)
        {
          group.files.append (info.absoluteFilePath ());
          if (info.lastModified () > group.newest)
            group.newest = info.lastModified ();
          return;
        }
    groups.append (Group{
      title, folder, { info.absoluteFilePath () }, info.lastModified () });
  };

  static const QRegularExpression flat_re (
    QStringLiteral (R"(^(.+) - \d{2} .+\.flac$)"),
    QRegularExpression::CaseInsensitiveOption);
  const auto flat = root.entryInfoList (
    { QStringLiteral ("*.flac") }, QDir::Files, QDir::Name);
  for (const auto &info : flat)
    {
      const auto match = flat_re.match (info.fileName ());
      if (match.hasMatch ())
        add_file (match.captured (1), root.absolutePath (), info);
    }
  const auto subdirs = root.entryInfoList (
    QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
  for (const auto &subdir : subdirs)
    {
      const QDir dir (subdir.absoluteFilePath ());
      const auto files = dir.entryInfoList (
        { QStringLiteral ("*.flac") }, QDir::Files, QDir::Name);
      for (const auto &info : files)
        add_file (subdir.fileName (), dir.absolutePath (), info);
    }

  bool changed = false;
  for (auto &group : groups)
    {
      bool known = false;
      for (const auto &file : group.files)
        if (known_files.contains (file))
          known = true;
      if (known || group.files.isEmpty ())
        continue;
      group.files.sort ();
      HistoryEntry entry;
      entry.id = QUuid::createUuid ().toString (QUuid::WithoutBraces);
      entry.title = group.title;
      entry.date_iso = group.newest.toString (Qt::ISODate);
      entry.mode = group.files.size () > 6
                     ? QStringLiteral ("unknown13")
                     : QStringLiteral ("unknown6");
      entry.folder = group.folder;
      entry.files = group.files;
      for (const auto &file : group.files)
        entry.stem_names.append (
          stem_name_from_file_name (QFileInfo (file).fileName ()));
      history_entries_.append (entry);
      changed = true;
    }
  if (changed)
    {
      std::sort (
        history_entries_.begin (), history_entries_.end (),
        [] (const HistoryEntry &a, const HistoryEntry &b) {
          return a.date_iso > b.date_iso;
        });
      saveHistory ();
    }
}

void
StenaStemClient::recordHistory (const QVariantList &markers)
{
  HistoryEntry entry;
  entry.id = QUuid::createUuid ().toString (QUuid::WithoutBraces);
  entry.title = song_title_.isEmpty () ? QStringLiteral ("Song") : song_title_;
  entry.date_iso = QDateTime::currentDateTime ().toString (Qt::ISODate);
  entry.mode = mode_;
  entry.job_id = job_id_;
  entry.source_url = source_url_;
  entry.folder = stems_root_dir ();
  entry.files = downloaded_paths_;
  entry.stem_names = stem_names_;
  entry.markers = markers;

  // Re-stemming the same song returns the same server job (dedup):
  // refresh that entry instead of piling up duplicates.
  for (int i = 0; i < history_entries_.size (); ++i)
    if (!job_id_.isEmpty () && history_entries_.at (i).job_id == job_id_)
      {
        entry.id = history_entries_.at (i).id;
        history_entries_.removeAt (i);
        break;
      }
  history_entries_.prepend (entry);
  while (history_entries_.size () > 200)
    history_entries_.removeLast ();
  saveHistory ();
  Q_EMIT historyChanged ();
}

void
StenaStemClient::refreshHistory ()
{
  loadHistory ();
}

void
StenaStemClient::removeHistoryEntry (const QString &id)
{
  for (int i = 0; i < history_entries_.size (); ++i)
    if (history_entries_.at (i).id == id)
      {
        history_entries_.removeAt (i);
        saveHistory ();
        Q_EMIT historyChanged ();
        return;
      }
}

void
StenaStemClient::openHistoryFolder (const QString &id)
{
  for (const auto &entry : history_entries_)
    if (entry.id == id)
      {
        QDesktopServices::openUrl (
          QUrl::fromLocalFile (entry.folder));
        return;
      }
}

void
StenaStemClient::importHistoryEntry (const QString &id)
{
  if (busy_)
    return;
  for (const auto &entry : history_entries_)
    {
      if (entry.id != id)
        continue;
      bool files_present = !entry.files.isEmpty ();
      for (const auto &file : entry.files)
        if (!QFileInfo::exists (file))
          files_present = false;
      if (files_present)
        {
          // Straight from disk: no server, no re-stemming.
          setSongTitle (entry.title);
          setProgress (100, QStringLiteral ("Stems added to the project."));
          Q_EMIT finished (entry.files, entry.stem_names, entry.markers);
          return;
        }
      if (entry.job_id.isEmpty ())
        {
          Q_EMIT failed (QStringLiteral (
            "The local stem files for \"%1\" are missing and this "
            "entry has no server job to download from. Stem the "
            "song again to recreate them.")
                           .arg (entry.title));
          return;
        }
      startHistoryRedownload (entry);
      return;
    }
}

void
StenaStemClient::startHistoryRedownload (const HistoryEntry &entry)
{
  mode_ = entry.mode;
  job_id_ = entry.job_id;
  source_url_ = entry.source_url;
  redownload_entry_id_ = entry.id;
  redownload_markers_ = entry.markers;
  cancel_requested_ = false;
  setSongTitle (entry.title);
  setBusy (true);
  setProgress (
    5, QStringLiteral ("Checking the stem server for \"%1\"…")
         .arg (entry.title));

  auto * reply = nam_->get (
    make_request (QStringLiteral ("/jobs/") + job_id_, token_));
  active_reply_ = reply;
  connect (reply, &QNetworkReply::finished, this, [this, reply] () {
    reply->deleteLater ();
    if (active_reply_ == reply)
      active_reply_ = nullptr;
    if (!busy_)
      return; // cancel() already reported the cancellation
    if (cancel_requested_)
      {
        cleanupJob ();
        Q_EMIT cancelled ();
        return;
      }
    bool       ok = false;
    const auto obj = parse_json (reply, ok);
    const int  status =
      reply->attribute (QNetworkRequest::HttpStatusCodeAttribute).toInt ();
    const auto stage = obj.value (QStringLiteral ("stage")).toString ();
    if (status == 401)
      {
        expireSession ();
        finishWithError (QStringLiteral (
          "Your Stena Splitter session expired. Sign in again, then "
          "use Import to retry the download."));
        return;
      }
    if (!ok || status == 404 || stage == QStringLiteral ("error")
        || stage == QStringLiteral ("cancelled"))
      {
        finishWithError (QStringLiteral (
          "Those stems are no longer on the stem server. Stem the "
          "song again to recreate them."));
        return;
      }
    if (stage == QStringLiteral ("done"))
      {
        setProgress (90, QStringLiteral ("Downloading stems…"));
        downloadStems ();
        return;
      }
    // Job is somehow still running: follow it like a fresh stem.
    setProgress (qMin (obj.value (QStringLiteral ("percent")).toInt (10), 88),
                 stage_label (stage));
    poll_timer_->start ();
  });
}

void
StenaStemClient::finishHistoryRedownload ()
{
  const auto paths = downloaded_paths_;
  const auto names = stem_names_;
  const auto markers = redownload_markers_;
  for (auto &entry : history_entries_)
    if (entry.id == redownload_entry_id_)
      {
        entry.files = paths;
        entry.stem_names = names;
        entry.folder = stems_root_dir ();
        break;
      }
  saveHistory ();
  Q_EMIT historyChanged ();
  cleanupJob ();
  setProgress (100, QStringLiteral ("Stems added to the project."));
  Q_EMIT finished (paths, names, markers);
}

} // namespace zrythm::frontends::gui
