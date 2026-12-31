// SPDX-FileCopyrightText: © 2026 Stena DAW contributors
// SPDX-License-Identifier: LicenseRef-ZrythmLicense

#include "stena_stem_client.h"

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

} // namespace

StenaStemClient::StenaStemClient (QObject * parent)
    : QObject (parent), nam_ (new QNetworkAccessManager (this)),
      poll_timer_ (new QTimer (this))
{
  poll_timer_->setInterval (3000);
  connect (
    poll_timer_, &QTimer::timeout, this, &StenaStemClient::pollStatus);

  QSettings settings;
  token_ = settings.value (QStringLiteral ("stenaStem/token")).toString ();
  account_email_ =
    settings.value (QStringLiteral ("stenaStem/email")).toString ();
  keep_signed_in_ = !token_.isEmpty ();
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
    if (cancel_requested_)
      {
        cleanupJob ();
        Q_EMIT cancelled ();
        return;
      }
    const int status =
      reply->attribute (QNetworkRequest::HttpStatusCodeAttribute).toInt ();
    const auto data = reply->readAll ();
    if (status != 200 || data.isEmpty ())
      {
        finishWithError (QStringLiteral (
                           "Downloading the %1 stem failed. The job is "
                           "still on the server; try again.")
                           .arg (stemId));
        return;
      }
    const auto base = QStandardPaths::writableLocation (
      QStandardPaths::DocumentsLocation);
    QDir dir (base + QStringLiteral ("/Stena DAW Stems"));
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
  if (!job_id_.isEmpty ())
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
StenaStemClient::login (
  const QString &email,
  const QString &password,
  bool           keepSignedIn)
{
  const QJsonObject payload{
    { QStringLiteral ("email"), email.trimmed () },
    { QStringLiteral ("password"), password },
    { QStringLiteral ("keep_signed_in"), keepSignedIn },
  };
  auto req = make_request (QStringLiteral ("/auth/login"), QString{});
  req.setHeader (QNetworkRequest::ContentTypeHeader, "application/json");
  auto * reply = nam_->post (
    req, QJsonDocument (payload).toJson (QJsonDocument::Compact));
  connect (reply, &QNetworkReply::finished, this, [this, reply, email, keepSignedIn] () {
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
    keep_signed_in_ = keepSignedIn;
    QSettings settings;
    if (keepSignedIn)
      {
        settings.setValue (QStringLiteral ("stenaStem/token"), token_);
        settings.setValue (
          QStringLiteral ("stenaStem/email"), account_email_);
      }
    else
      {
        settings.remove (QStringLiteral ("stenaStem/token"));
        settings.remove (QStringLiteral ("stenaStem/email"));
      }
    Q_EMIT signedInChanged ();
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
  keep_signed_in_ = false;
  QSettings settings;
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
  setBusy (false);
}

} // namespace zrythm::frontends::gui
