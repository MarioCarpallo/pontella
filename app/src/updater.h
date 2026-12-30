#pragma once
// Checks for new versions and installs them. Trusts the package signature, not its host: see signature.h and ../../docs/building.md
#include <QCryptographicHash>
#include <QFile>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QObject>
#include <QPointer>
#include <QTimer>
#include <functional>
class QNetworkReply;

class Updater : public QObject
{
    Q_OBJECT
public:
    enum class State { Idle, Available, Downloading, Installing };
    enum class Error { None, Network, Signature, Install };
    enum class CheckResult { UpToDate, Found, Failed };
    static constexpr int RestartExitCode = 85;
    static constexpr qint64 MaxBytes = 500 << 20;
    explicit Updater(const QString &system = installedPackage(), QObject *parent = nullptr);
    static QString installedPackage(); // package kind: windows, ubuntu24.04, ubuntu26.04, arch; empty if not installed from a package
    bool available() const { return !m_system.isEmpty(); }
    void setEnabled(bool on); // now and daily
    void checkIfEnabled();
    void checkNow(); // even if disabled; always ends in checked(), unless already updating
    void install();
    void cancel();
    State state() const { return m_state; }
    Error error() const { return m_error; }
    QString version() const { return m_version; }
    qint64 received() const { return m_received; }
    qint64 totalBytes() const { return m_totalBytes; }
Q_SIGNALS:
    void changed();
    void checked(Updater::CheckResult r);
private:
    void check(bool manual = false);
    CheckResult onManifest(const QByteArray &d);
    void onDownloaded();
    void runInstaller();
    void onInstalled(bool ok);
    void fail(Error e);
    void setState(State s) { m_state = s; Q_EMIT changed(); }
    QNetworkReply *request(const QString &path);
    static QString cacheDir();

    const QString m_system;
    QString m_baseUrl = QStringLiteral(PONTELLA_RELEASES_URL), m_current = QStringLiteral(PONTELLA_VERSION);
    QNetworkAccessManager m_net;
    QPointer<QNetworkReply> m_reply;
    QFile m_file;
    QCryptographicHash m_hash{QCryptographicHash::Sha256};
    QTimer m_daily, m_retry;
    int m_failures = 0;
    State m_state = State::Idle;
    Error m_error = Error::None;
    QString m_version, m_filename, m_sha, m_sig;
    qint64 m_totalBytes = 0, m_received = 0;
    std::function<void(const QString &path)> m_installHook;
    friend class Tests;
};
