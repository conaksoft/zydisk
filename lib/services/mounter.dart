import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/remote_config.dart';
import 'config_builder.dart';
import 'daemon_client.dart';
import 'keychain_service.dart';
import 'link_tuner.dart';

enum MountErrorKind { auth, network, daemon, busy, other }

/// Bir birimin anlık sağlığı. Denetçi rclone'un rc arayüzünü yoklayarak belirler.
enum MountHealth {
  /// rclone yanıt veriyor.
  ok,

  /// rclone rc birkaç yoklamadır yanıt vermiyor; macOS birimi düşürmek üzere olabilir.
  degraded,

  /// Sunucu yeniden başlatıldı / birim yeniden bağlanıyor.
  recovering,
}

extension MountHealthExt on MountHealth {
  String get label {
    switch (this) {
      case MountHealth.ok:
        return 'Bağlı';
      case MountHealth.degraded:
        return 'Yanıt vermiyor';
      case MountHealth.recovering:
        return 'Toparlanıyor…';
    }
  }
}

class MountResult {
  final bool success;
  final String? error;
  final MountErrorKind? kind;
  final String? mountPoint;

  MountResult.ok(this.mountPoint)
      : success = true,
        error = null,
        kind = null;

  MountResult.fail(this.error, [this.kind = MountErrorKind.other])
      : success = false,
        mountPoint = null;
}

/// Bir uzak için canlı aktarım bilgisi (rclone rc üzerinden).
class TransferStats {
  final int uploadsInProgress;
  final int uploadsQueued;
  final double speed; // bayt/sn
  final int erroredFiles;

  const TransferStats({
    this.uploadsInProgress = 0,
    this.uploadsQueued = 0,
    this.speed = 0,
    this.erroredFiles = 0,
  });

  int get pendingUploads => uploadsInProgress + uploadsQueued;
  bool get idle => pendingUploads == 0;

  @override
  bool operator ==(Object other) =>
      other is TransferStats &&
      other.uploadsInProgress == uploadsInProgress &&
      other.uploadsQueued == uploadsQueued &&
      other.erroredFiles == erroredFiles &&
      (other.speed - speed).abs() < 1024;

  @override
  int get hashCode => Object.hash(uploadsInProgress, uploadsQueued, erroredFiles);
}

/// Çalışan bir rclone NFS sunucusu. Süreç uygulamadan bağımsız (detached) çalışır; uygulama
/// yeniden açıldığında durum dosyasından geri alınır.
class _Session {
  final String remoteId;
  final String mountPoint;
  final String fs; // rclone fs dizgesi, ör. "zd123:/var/www"
  final int port;
  final int rcPort;
  final String rcPass;
  final String logFile;
  int pid;
  /// Birim ayrıldı, bekleyen yüklemeler bitince süreç sonlandırılacak.
  bool draining;
  int logOffset;
  int restarts = 0;
  DateTime? lastRestart;

  /// Bu sunucu için ölçülmüş/öğrenilmiş eşzamanlılık ayarları. Çalışırken AIMD ile güncellenir.
  LinkProfile profile;

  /// Bağlanırken kullanılan NFS seçenekleri (yeniden bağlamada aynısı kullanılır).
  int timeoDs;
  int retrans;
  bool noBrowse;

  // --- Denetçi / AIMD durumu (kalıcı değil) ---
  final LatencyWindow latency = LatencyWindow();
  MountHealth health = MountHealth.ok;
  int rcFailures = 0;
  DateTime? degradedSince;
  DateTime? lastAdapt;
  DateTime? lastConcurrencyRestart;
  int lastErrorCount = -1;
  int badPeriods = 0;
  int cleanPeriods = 0;
  /// Bir önceki yoklamadaki aktarımların bayt sayıları (takılan aktarımı bulmak için).
  Map<String, int> lastTransferBytes = {};
  int stuckStreak = 0;
  /// Kullanıcı ayırmayı kendisi istedi: denetçi otomatik yeniden bağlamasın.
  bool userUnmounting = false;
  DateTime? lastRemount;
  int remountAttempts = 0;
  DateTime? lastProfileSave;

  // --- Veri yolu yoklaması (tıkanma dedektörü) ---
  /// Arka uca giden gerçek listeleme sürelerinin penceresi; p95'i ve timeo'yu bu besler.
  final LatencyWindow probeLatency = LatencyWindow(capacity: 30);
  DateTime? lastProbe;
  /// Önceki yoklama hâlâ takılıysa üstüne yenisini bindirme.
  bool probeRunning = false;
  int probeFailures = 0;
  DateTime? lastProbeFailure;
  bool restarting = false;
  /// "Toparlama kapalı" notu günlüğe bir kez yazılsın.
  bool interventionNoted = false;
  /// Son yoklamada rclone'un taşıdığı toplam bayt; ilerleme olup olmadığını buradan anlarız.
  int lastProgressBytes = -1;

  _Session({
    required this.remoteId,
    required this.mountPoint,
    required this.fs,
    required this.port,
    required this.rcPort,
    required this.rcPass,
    required this.logFile,
    required this.pid,
    required this.profile,
    required this.timeoDs,
    required this.retrans,
    required this.noBrowse,
    this.draining = false,
  }) : logOffset = 0;

  Map<String, dynamic> toJson() => {
        'remoteId': remoteId,
        'mountPoint': mountPoint,
        'fs': fs,
        'port': port,
        'rcPort': rcPort,
        'rcPass': rcPass,
        'logFile': logFile,
        'pid': pid,
        'draining': draining,
        'profile': profile.toJson(),
        'timeoDs': timeoDs,
        'retrans': retrans,
        'noBrowse': noBrowse,
      };

  factory _Session.fromJson(Map<String, dynamic> j) => _Session(
        remoteId: j['remoteId'] as String,
        mountPoint: j['mountPoint'] as String,
        fs: j['fs'] as String,
        port: j['port'] as int,
        rcPort: j['rcPort'] as int? ?? 0,
        rcPass: j['rcPass'] as String? ?? '',
        logFile: j['logFile'] as String,
        pid: j['pid'] as int,
        draining: j['draining'] as bool? ?? false,
        profile: j['profile'] == null
            ? LinkProfile.safeDefault()
            : LinkProfile.fromJson(j['profile'] as Map<String, dynamic>),
        timeoDs: (j['timeoDs'] as num?)?.toInt() ?? 600,
        retrans: (j['retrans'] as num?)?.toInt() ?? 3,
        noBrowse: j['noBrowse'] as bool? ?? false,
      );
}

/// Bağlama motoru: rclone `serve nfs` + root servis üzerinden `mount_nfs`.
class Mounter {
  Mounter._();
  static final Mounter instance = Mounter._();

  final Map<String, _Session> _sessions = {};
  final Map<String, TransferStats> _stats = {};
  final Map<String, RemoteConfig> _configs = {};
  Timer? _supervisor;
  bool _ticking = false;
  Directory? _supportDir;

  /// Bağlantı durumu dışarıdan değiştiğinde (Finder'dan çıkarma, yeniden bağlanma vb.) çağrılır.
  void Function(String remoteId, bool mounted, String? message)? onStateChanged;
  void Function()? onStatsChanged;

  /// AppleDouble (._*) ve .DS_Store dosyalarını sunucudan otomatik temizle.
  bool cleanAppleDouble = true;

  /// Bağlandıktan sonra birimde Spotlight dizinlemesini kapat.
  bool disableSpotlight = true;

  /// Birimi Finder kenar çubuğunda gösterme (NFS `nobrowse`).
  bool noBrowse = false;

  /// Watchdog'un ETKİN müdahalesi: tıkanan rclone'u yeniden başlatma ve düşen birimi
  /// otomatik geri bağlama. Kapalıyken watchdog yalnızca gözlemler: birimi "yanıt vermiyor"
  /// olarak işaretler ve günlüğe yazar, hiçbir şeyi yeniden başlatmaz.
  ///
  /// Yeniden başlatmak yıkıcı bir işlemdir (açık dosya tutamaçlarını koparır), bu yüzden
  /// gerçek bir tıkanmada işe yaradığı ölçülene kadar varsayılan olarak kapalıdır.
  bool watchdogRecovery = false;

  /// Sağlık durumu değiştiğinde (bozuk/toparlandı) çağrılır.
  void Function(String remoteId, MountHealth health)? onHealthChanged;

  static String get rcloneBin {
    final home = Platform.environment['HOME'] ?? '';
    return '$home/bin/rclone_official';
  }

  static String getMountPoint(RemoteConfig config) => '/Volumes/${config.name}';

  TransferStats statsFor(String remoteId) => _stats[remoteId] ?? const TransferStats();

  MountHealth healthFor(String remoteId) => _sessions[remoteId]?.health ?? MountHealth.ok;

  /// Bu birim için kullanılan ayarların okunabilir özeti (arayüzde gösterilir).
  String? tuningSummaryFor(String remoteId) => _sessions[remoteId]?.profile.summary;

  bool hasSession(String remoteId) => _sessions.containsKey(remoteId);

  int get drainingCount => _sessions.values.where((s) => s.draining).length;

  int get pendingUploadsTotal => _stats.values.fold(0, (a, s) => a + s.pendingUploads);

  // ---------------------------------------------------------------------------
  // Kalıcı durum
  // ---------------------------------------------------------------------------

  Future<Directory> _dir() async {
    if (_supportDir != null) return _supportDir!;
    final d = await getApplicationSupportDirectory();
    await d.create(recursive: true);
    return _supportDir = d;
  }

  Future<File> _stateFile() async => File('${(await _dir()).path}/sessions.json');

  Future<void> _saveState() async {
    final f = await _stateFile();
    await f.writeAsString(json.encode(_sessions.values.map((s) => s.toJson()).toList()));
    await Process.run('chmod', ['600', f.path]);
  }

  Future<List<_Session>> _loadState() async {
    try {
      final f = await _stateFile();
      if (!await f.exists()) return [];
      final raw = json.decode(await f.readAsString()) as List<dynamic>;
      return raw.map((e) => _Session.fromJson(e as Map<String, dynamic>)).toList();
    } catch (e) {
      debugPrint('Oturum durumu okunamadı: $e');
      return [];
    }
  }

  // ---------------------------------------------------------------------------
  // Başlatma: önceki çalıştırmadan kalan bağlantıları sahiplen
  // ---------------------------------------------------------------------------

  /// Uygulama açılışında çağrılır. Bağlı kalan sürücüleri ve arkada çalışan rclone süreçlerini
  /// devralır; süreç ölmüşse aynı portla yeniden başlatır (Finder bağlantısı kopmaz).
  Future<void> restore(List<RemoteConfig> remotes) async {
    for (final r in remotes) {
      _configs[r.id] = r;
    }
    await LinkTuner.instance.ensureLoaded();
    final mounted = await mountedNfsPoints();
    final saved = await _loadState();

    for (final s in saved) {
      final config = _configs[s.remoteId];
      if (config == null) {
        // Silinmiş bir uzak: süreci sonlandır.
        await _killPid(s.pid);
        continue;
      }
      final alive = await _isRclone(s.pid);
      final isMounted = mounted.contains(s.mountPoint);
      if (!isMounted && !s.draining) {
        if (alive) await _killPid(s.pid);
        continue;
      }
      _sessions[s.remoteId] = s;
      s.logOffset = await _fileLength(s.logFile);
      if (!alive && isMounted) {
        await _restartServer(s, reason: 'Uygulama yeniden açıldı');
      } else if (!alive) {
        _sessions.remove(s.remoteId);
      }
    }

    // Eski sürümden kalan (durum dosyasında olmayan) bağlantılar.
    for (final r in remotes) {
      final mp = getMountPoint(r);
      if (_sessions.containsKey(r.id) || !mounted.contains(mp)) continue;
      final port = await _portFromNfsstat(mp);
      if (port == null) continue;
      final pid = await _pidForPort(port);
      final session = _Session(
        remoteId: r.id,
        mountPoint: mp,
        fs: _fsFor(r),
        port: port,
        rcPort: 0,
        rcPass: '',
        logFile: await _logPath(r),
        pid: pid ?? 0,
        profile: LinkTuner.instance.cached(r) ?? LinkProfile.safeDefault(),
        timeoDs: 600,
        retrans: 3,
        noBrowse: noBrowse,
      );
      _sessions[r.id] = session;
      if (pid == null) {
        await _restartServer(session, reason: 'Eski oturum devralındı');
      }
    }

    await _saveState();
    _ensureSupervisor();
  }

  // ---------------------------------------------------------------------------
  // Bağlama / ayırma
  // ---------------------------------------------------------------------------

  Future<MountResult> mount(RemoteConfig config) async {
    _configs[config.id] = config;
    final mountPoint = getMountPoint(config);

    if ((await mountedNfsPoints()).contains(mountPoint)) {
      return MountResult.fail('$mountPoint zaten bağlı.', MountErrorKind.busy);
    }
    if (await _isForeignVolume(mountPoint)) {
      return MountResult.fail(
        '"${config.name}" adında başka bir birim zaten var. Bağlantıya farklı bir ad verin.',
        MountErrorKind.busy,
      );
    }

    if (!await DaemonClient.ensureReady()) {
      return MountResult.fail(
        'Arka plan servisi kurulamadı. Ayarlar > Arka Plan Servisi bölümünden yeniden deneyin.',
        MountErrorKind.daemon,
      );
    }

    // Ayrılmış ama yüklemesi süren bir sunucu varsa onu yeniden kullan.
    var session = _sessions[config.id];
    if (session != null && (!session.draining || session.fs != _fsFor(config) || !await _isRclone(session.pid))) {
      await _stopSession(session);
      session = null;
    }

    if (session == null) {
      // Bağlanma anı kalibrasyonu: kontrol bağlantısı RTT'si, sunucu karşılaması/FEAT ve
      // kademeli eşzamanlılık merdiveni. Birkaç saniyeyi geçmez; başarısız olursa güvenli
      // varsayılana düşer.
      final profile = await LinkTuner.instance.calibrate(config);
      // Kayıttan gelen profil de dahil, her bağlanış düşük eşzamanlılıkla başlar.
      profile.resetToColdStart();
      final started = await _startServer(config, profile);
      if (started.error != null) return started.error!;
      session = started.session!;
    }

    try {
      await DaemonClient.mount(
        port: session.port,
        mountPoint: mountPoint,
        timeoDs: session.timeoDs,
        retrans: session.retrans,
        noBrowse: session.noBrowse,
      );
    } catch (e) {
      await _stopSession(session);
      final msg = e is Exception ? _platformMessage(e) : e.toString();
      return MountResult.fail('Bağlama başarısız: $msg', MountErrorKind.daemon);
    }

    session.draining = false;
    session.userUnmounting = false;
    session.health = MountHealth.ok;
    _sessions[config.id] = session;
    await _saveState();
    await _applySpotlightSetting(session);
    await LinkTuner.instance.log('${config.name} · bağlandı: $mountPoint · '
        'nfs timeo=${session.timeoDs} retrans=${session.retrans} '
        'nobrowse=${session.noBrowse} · otomatik toparlama='
        '${watchdogRecovery ? 'AÇIK' : 'kapalı (yalnızca gözlem)'}');
    _ensureSupervisor();
    return MountResult.ok(mountPoint);
  }

  /// Birimde Spotlight dizinlemesini ayara göre açar/kapatır.
  Future<void> _applySpotlightSetting(_Session s) async {
    if (!disableSpotlight) return;
    final err = await DaemonClient.setSpotlightIndexing(mountPoint: s.mountPoint, enabled: false);
    await LinkTuner.instance.log(err == null
        ? '${s.mountPoint} · Spotlight dizinlemesi kapatıldı'
        : '${s.mountPoint} · Spotlight kapatılamadı: $err');
  }

  /// Birimi ayırır. Parola sormaz. Bekleyen yüklemeler varsa rclone arka planda
  /// bunları bitirene kadar çalışmaya devam eder.
  Future<MountResult> unmount(RemoteConfig config, {bool force = true}) async {
    final mountPoint = getMountPoint(config);
    final session = _sessions[config.id];
    // Denetçi bunu "sistem birimi düşürdü" sanıp yeniden bağlamasın.
    session?.userUnmounting = true;

    if ((await mountedNfsPoints()).contains(mountPoint)) {
      if (!await DaemonClient.ensureReady()) {
        return MountResult.fail('Arka plan servisi kullanılamıyor.', MountErrorKind.daemon);
      }
      try {
        await DaemonClient.unmount(mountPoint: mountPoint, force: force);
      } catch (e) {
        final msg = e is Exception ? _platformMessage(e) : e.toString();
        return MountResult.fail(msg, MountErrorKind.busy);
      }
    }

    if (session != null) {
      final stats = await _fetchStats(session);
      if (stats != null && !stats.idle) {
        session.draining = true;
        await _saveState();
      } else {
        await _stopSession(session);
      }
    }
    return MountResult.ok(null);
  }

  /// Tüm sürücüleri ayırır ve (en fazla [uploadTimeout] kadar) bekleyen yüklemeleri bekler.
  Future<void> unmountAll(List<RemoteConfig> remotes, {Duration uploadTimeout = const Duration(minutes: 2)}) async {
    for (final r in remotes) {
      if (_sessions.containsKey(r.id) || (await mountedNfsPoints()).contains(getMountPoint(r))) {
        await unmount(r);
      }
    }
    final deadline = DateTime.now().add(uploadTimeout);
    while (_sessions.values.any((s) => s.draining) && DateTime.now().isBefore(deadline)) {
      await _tick();
      await Future.delayed(const Duration(seconds: 1));
    }
  }

  /// Uzak silindiğinde: süreci durdur, önbellekleri temizle.
  Future<void> forget(RemoteConfig config) async {
    final s = _sessions[config.id];
    if (s != null) await _stopSession(s);
    _configs.remove(config.id);
    _stats.remove(config.id);
    await LinkTuner.instance.forget(config);
    final dir = await _dir();
    final handles = Directory('${dir.path}/nfs-handles/${config.rcloneName}');
    if (await handles.exists()) await handles.delete(recursive: true);
  }

  void updateConfig(RemoteConfig config) => _configs[config.id] = config;

  /// Dizin önbelleğini yeniler (sunucuda başka yerden yapılan değişiklikler hemen görünür).
  Future<bool> refresh(RemoteConfig config) async {
    final s = _sessions[config.id];
    if (s == null || s.rcPort == 0) return false;
    final r = await _rc(s, 'vfs/forget', {});
    return r != null;
  }

  /// Sunucudaki mevcut ._* ve .DS_Store dosyalarını tarar ve siler.
  Future<String> cleanRemoteJunk(RemoteConfig config) async {
    final password = config.authMethod == AuthMethod.password || config.type == RemoteType.s3
        ? await KeychainService.getPassword(config.id)
        : null;
    final env = await ConfigBuilder.buildEnvironment(config, password);
    final result = await Process.run(
      rcloneBin,
      [
        'delete', _fsFor(config),
        '--include', '._*',
        '--include', '.DS_Store',
        '--include', '.apdisk',
        '-v',
        '--stats', '0',
      ],
      environment: env,
    );
    final out = '${result.stdout}\n${result.stderr}';
    final deleted = RegExp(r': Deleted').allMatches(out).length;
    if (result.exitCode != 0) {
      return 'Temizlik tamamlanamadı: ${_lastError(out) ?? 'bilinmeyen hata'}';
    }
    return deleted == 0 ? 'Temizlenecek dosya bulunamadı.' : '$deleted gereksiz dosya silindi.';
  }

  /// Kaydetmeden önce bağlantıyı dener. Başarılıysa null, değilse hata mesajı döner.
  static Future<String?> testConnection(RemoteConfig config, String? password) async {
    final env = await ConfigBuilder.buildEnvironment(config, password);
    final path = config.path.trim();
    final fs = path.isEmpty || path == '/' ? '${config.rcloneName}:' : '${config.rcloneName}:$path';
    try {
      final result = await Process.run(
        rcloneBin,
        ['lsf', fs, '--max-depth', '1', '--dirs-only', '--contimeout', '10s', '--timeout', '20s',
          '--low-level-retries', '1', '--retries', '1'],
        environment: env,
      ).timeout(const Duration(seconds: 30));
      if (result.exitCode == 0) return null;
      final err = _lastError('${result.stderr}') ?? 'Bağlantı başarısız (${result.exitCode})';
      return _classify(err).error;
    } on TimeoutException {
      return 'Sunucu 30 saniye içinde yanıt vermedi.';
    }
  }

  // ---------------------------------------------------------------------------
  // rclone sunucusu
  // ---------------------------------------------------------------------------

  String _fsFor(RemoteConfig c) {
    final path = c.path.trim();
    return path.isEmpty || path == '/' ? '${c.rcloneName}:' : '${c.rcloneName}:$path';
  }

  Future<String> _logPath(RemoteConfig c) async {
    final logs = Directory('${(await _dir()).path}/logs');
    await logs.create(recursive: true);
    return '${logs.path}/${c.rcloneName}.log';
  }

  Future<({_Session? session, MountResult? error})> _startServer(RemoteConfig config, LinkProfile profile) async {
    String? password;
    if (config.type == RemoteType.s3 || config.authMethod == AuthMethod.password) {
      password = await KeychainService.getPassword(config.id);
      if (password == null || password.isEmpty) {
        return (session: null, error: MountResult.fail('Parola gerekli.', MountErrorKind.auth));
      }
    }

    final env = await ConfigBuilder.buildEnvironment(config, password, ftpConcurrency: profile.ftpConcurrency);
    final port = await _freePort();
    final rcPort = await _freePort();
    final rcPass = _randomToken();
    final logFile = await _logPath(config);
    await _rotateLog(logFile);

    final session = _Session(
      remoteId: config.id,
      mountPoint: getMountPoint(config),
      fs: _fsFor(config),
      port: port,
      rcPort: rcPort,
      rcPass: rcPass,
      logFile: logFile,
      pid: 0,
      profile: profile,
      timeoDs: profile.nfsTimeoDs,
      retrans: profile.nfsRetrans,
      noBrowse: noBrowse,
    );

    // Günlüğün ZATEN var olan kısmını okuma. Aksi halde AppleDouble temizliği, geçmişteki
    // her "Copied" satırı için yeniden silme isteği yollar: bu tur 64 `operations/deletefile`
    // çağrısı bağlanır bağlanmaz aynı anda gidiyor, FTP bağlantı havuzunu dolduruyor ve
    // kullanıcı tam da ilk dosyayı indirmeye kalktığında birim düşüyordu.
    session.logOffset = await _fileLength(logFile);

    final err = await _spawn(session, config, env);
    if (err != null) return (session: null, error: err);

    // Kimlik/erişim kontrolü + veri yolu kalibrasyonu. İlk adım aynı zamanda oturum açma
    // denemesidir: başarısız olursa Finder'da boş klasör yerine anlamlı bir hata gösterilir.
    final ladder = await _dataLadder(session, profile);
    if (ladder.reached == 0) {
      final logErr = await _readLogError(session);
      final msg = ladder.error ?? logErr ?? 'Sunucuya bağlanılamadı.';
      await _killPid(session.pid);
      return (session: null, error: _classify(msg));
    }

    // NFS timeo'yu besleyen p95: ölçülen gerçek listeleme süresi.
    if (ladder.p95Ms > 0) profile.p95Ms = ladder.p95Ms;
    session.timeoDs = profile.nfsTimeoDs;
    session.retrans = profile.nfsRetrans;

    // Ölçülen veri eşzamanlılığına göre ayarları daralt ve canlı uygula. Havuz (ftp
    // concurrency) yalnızca üst sınırdır; rclone transfers+checkers kadarını kullanır,
    // bu yüzden süreci yeniden başlatmaya gerek yok — değer bir sonraki bağlanışa yazılır.
    // Merdiven kendi tavanının ALTINDA durduysa sunucu gerçekten sınıra çarpmış demektir.
    if (ladder.reached < _ladderCap) {
      profile.maxConnections = ladder.reached;
    }

    // **Her durumda düşükten başla.** Ölçülen tavanı ilk saniyeden uygulamak, altı FTP
    // bağlantısının aynı anda açılmasına yol açıyordu; sunucu her giriş için süreç çatallayıp
    // ~2 sn kimlik doğrulama yaptığı için sondaki bağlantılar zaman aşımına uğruyor ve
    // birim düşüyordu. Kararlı durumdaki eşzamanlılık değil, soğuk başlangıçtaki ani
    // patlama sorundu: AIMD temiz periyotlarda tavana kendisi tırmanır.
    profile.transfers = 1;
    profile.checkers = 1;
    await _applyConcurrency(session);
    await LinkTuner.instance.log('${config.name} · veri yolu ölçümü: ${ladder.reached} eşzamanlı '
        'listeleme taşındı${ladder.error == null ? '' : ' (durduran hata: ${ladder.error})'} '
        '→ ${profile.summary}');
    await LinkTuner.instance.remember(config, profile);

    return (session: session, error: null);
  }

  /// Ölçüm merdiveninin tavanı. Ölçümün kendisi de bir patlama olduğu için düşük tutulur.
  static const _ladderCap = 3;

  /// rclone ayağa kalktıktan sonra, bağlamadan önce gerçek veri yolunu ölçer: 1, 2, 3…
  /// eşzamanlı listeleme isteği gönderir ve ilk zaman aşımı/hatada durur.
  ///
  /// FTP'de her listeleme ayrı bir pasif veri bağlantısı açar; sorunun çıktığı yer tam olarak
  /// burasıdır (günlüklerdeki `dial tcp …:39915: connect: operation timed out`). Kontrol portuna
  /// açılan TCP merdiveni bunu göremez, çünkü sunucu kontrol bağlantılarını cömertçe kabul eder.
  Future<({int reached, String? error, double p95Ms})> _dataLadder(_Session s, LinkProfile profile) async {
    final ceiling = profile.maxConnections.clamp(1, _ladderCap);
    final opTimeout = Duration(
      milliseconds: (profile.rttMs * 20).round().clamp(6000, 12000),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 20));

    var reached = 0;
    String? error;
    // Gerçek arka uç gecikmesi: bu istekler FTP üzerinden sunucuya gidiyor, rc'nin
    // localhost gidiş-dönüşü değil. NFS `timeo` bu ölçümden türetilir.
    final samples = LatencyWindow(capacity: 32);
    for (var n = 1; n <= ceiling; n++) {
      if (n > 1 && DateTime.now().isAfter(deadline)) break;
      final results = await Future.wait(List.generate(n, (_) async {
        final sw = Stopwatch()..start();
        final r = await _rc(s, 'operations/list', {
          'fs': s.fs,
          'remote': '',
          'opt': {'dirsOnly': true, 'noModTime': true, 'noMimeType': true},
        }, timeout: n == 1 ? const Duration(seconds: 30) : opTimeout);
        sw.stop();
        if (r != null && r['error'] == null) samples.add(sw.elapsedMicroseconds / 1000.0);
        return r;
      }));
      final failures = results.where((r) => r == null || r['error'] != null).toList();
      if (failures.isNotEmpty) {
        error = (failures.first?['error'] as String?) ??
            '$n eşzamanlı istekte ${opTimeout.inSeconds} sn içinde yanıt gelmedi';
        break;
      }
      reached = n;
    }
    return (reached: reached, error: error, p95Ms: samples.p95);
  }

  /// rclone'u başlatır ve NFS portu dinlemeye başlayana kadar bekler.
  Future<MountResult?> _spawn(_Session s, RemoteConfig config, Map<String, String> env) async {
    final handlesDir = Directory('${(await _dir()).path}/nfs-handles/${config.rcloneName}');
    await handlesDir.create(recursive: true);

    final args = [
      'serve', 'nfs', s.fs,
      '--addr', '127.0.0.1:${s.port}',
      // Disk tabanlı NFS tutamaç önbelleği: rclone yeniden başlasa da Finder "stale handle" görmez.
      '--nfs-cache-type', 'disk',
      '--nfs-cache-dir', handlesDir.path,
      '--vfs-cache-mode', 'full',
      '--vfs-cache-max-size', '2G',
      '--vfs-cache-max-age', '24h',
      '--vfs-write-back', '3s',
      '--dir-cache-time', '30s',
      '--no-checksum',
      // Eşzamanlılık ölçümden gelir; çalışırken AIMD ile rc üzerinden değiştirilir.
      '--transfers', '${s.profile.transfers}',
      '--checkers', '${s.profile.checkers}',
      '--contimeout', '${s.profile.contimeoutSeconds}s',
      // Takılan veri bağlantısında rclone'un pes etme süresi. macOS'un sunucuyu ölü sayma
      // süresinden kısa olmalı; aksi halde rclone hâlâ beklerken birim düşer.
      '--timeout', '${s.profile.timeoutSeconds}s',
      // Az deneme bilinçli: okuma macOS pes etmeden önce bitmeli. Bkz. LinkProfile.lowLevelRetries.
      '--low-level-retries', '${s.profile.lowLevelRetries}',
      '--rc',
      '--rc-addr', '127.0.0.1:${s.rcPort}',
      '--log-level', 'INFO',
      '--log-file', s.logFile,
      '--exclude', '._*',
      '--exclude', '.DS_Store',
      '--exclude', '.Trashes/**',
      '--exclude', '.TemporaryItems/**',
      '--exclude', '.Spotlight-V100/**',
      '--exclude', '.fseventsd/**',
      '--exclude', '.apdisk',
    ];

    final Process proc;
    try {
      proc = await Process.start(
        rcloneBin,
        args,
        environment: {
          ...env,
          'RCLONE_RC_USER': 'zydisk',
          'RCLONE_RC_PASS': s.rcPass,
        },
        mode: ProcessStartMode.detached,
      );
    } catch (e) {
      return MountResult.fail('rclone başlatılamadı: $e');
    }
    s.pid = proc.pid;

    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(deadline)) {
      if (await _portOpen(s.port)) {
        // rc de hazır olsun.
        for (var i = 0; i < 20 && s.rcPort != 0 && !await _portOpen(s.rcPort); i++) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
        return null;
      }
      if (!await _isRclone(s.pid)) {
        final err = await _readLogError(s) ?? 'rclone beklenmedik şekilde kapandı.';
        return _classify(err);
      }
      await Future.delayed(const Duration(milliseconds: 150));
    }
    await _killPid(s.pid);
    return MountResult.fail('rclone NFS sunucusu zamanında başlamadı.', MountErrorKind.network);
  }

  Future<void> _restartServer(_Session s, {required String reason}) async {
    final config = _configs[s.remoteId];
    if (config == null) return;
    if (s.restarting) return;
    s.restarting = true;
    try {
      await _restartServerInner(s, config, reason);
    } finally {
      s.restarting = false;
    }
  }

  Future<void> _restartServerInner(_Session s, RemoteConfig config, String reason) async {
    String? password;
    if (config.type == RemoteType.s3 || config.authMethod == AuthMethod.password) {
      password = await KeychainService.getPassword(config.id);
    }
    final env = await ConfigBuilder.buildEnvironment(config, password, ftpConcurrency: s.profile.ftpConcurrency);
    // Eski süreci MUTLAKA önce durdur: yaşayan bir rclone aynı portu tutuyorken yenisi
    // bağlanamaz, hemen ölür ve denetçi "süreç sonlandı" deyip tekrar başlatır — döngü.
    await _killPid(s.pid);
    s.restarts++;
    s.lastRestart = DateTime.now();
    debugPrint('rclone yeniden başlatılıyor (${config.name}): $reason');
    await LinkTuner.instance.log('${config.name} · rclone yeniden başlatılıyor: $reason · ${s.profile.summary}');
    final err = await _spawn(s, config, env);
    s.rcFailures = 0;
    s.probeFailures = 0;
    s.degradedSince = null;
    s.lastTransferBytes = {};
    await _saveState();
    if (err == null) {
      _setHealth(s, MountHealth.ok);
      onStateChanged?.call(s.remoteId, true, null);
    } else {
      _setHealth(s, MountHealth.degraded);
      onStateChanged?.call(s.remoteId, true, 'Yeniden bağlanılamadı: ${err.error}');
    }
  }

  void _setHealth(_Session s, MountHealth health) {
    if (s.health == health) return;
    s.health = health;
    onHealthChanged?.call(s.remoteId, health);
    onStatsChanged?.call();
  }

  Future<void> _stopSession(_Session s) async {
    _sessions.remove(s.remoteId);
    _stats.remove(s.remoteId);
    await _killPid(s.pid);
    await _saveState();
  }

  // ---------------------------------------------------------------------------
  // Denetçi: çöken rclone'u yeniden başlat, Finder'dan çıkarmayı algıla, istatistik topla
  // ---------------------------------------------------------------------------

  void _ensureSupervisor() {
    _supervisor ??= Timer.periodic(const Duration(seconds: 3), (_) => _tick());
  }

  Future<void> _tick() async {
    if (_ticking || _sessions.isEmpty) return;
    _ticking = true;
    try {
      final mounted = await mountedNfsPoints();
      var statsChanged = false;

      for (final s in List.of(_sessions.values)) {
        final alive = await _isRclone(s.pid);
        final isMounted = mounted.contains(s.mountPoint);

        if (!isMounted && !s.draining) {
          // Birim düşmüş. Öncesinde rclone yanıt vermiyorduysa bunu kullanıcının çıkarması
          // değil, macOS'un "sunucu bağlantıları kesildi" diye düşürmesi sayıyoruz: otomatik
          // yeniden bağla.
          final recentWedge = s.lastProbeFailure != null &&
              DateTime.now().difference(s.lastProbeFailure!) < const Duration(minutes: 2);
          final systemDropped =
              !s.userUnmounting && (s.health != MountHealth.ok || s.degradedSince != null || recentWedge);
          if (systemDropped) {
            // Birimi macOS düşürdü. Önce ne olduğunu kayda geçir: ölçüm turunun asıl ürünü bu.
            await _logDropDiagnostics(s);
            if (watchdogRecovery) {
              await _autoRemount(s);
              continue;
            }
            await LinkTuner.instance.log('${_configs[s.remoteId]?.name ?? s.remoteId} · '
                'otomatik yeniden bağlama KAPALI; birim bağlı değil bırakılıyor');
          }
          // Kullanıcı Finder'dan çıkardı veya sistem ayırdı.
          final stats = alive ? await _fetchStats(s) : null;
          if (stats != null && !stats.idle) {
            s.draining = true;
            await _saveState();
          } else {
            await _stopSession(s);
          }
          onStateChanged?.call(s.remoteId, false, null);
          statsChanged = true;
          continue;
        }

        if (isMounted && !alive) {
          // Çöktü: aynı portla hemen geri getir. Çok sık çökerse yavaşla.
          final recent = s.lastRestart != null && DateTime.now().difference(s.lastRestart!) < const Duration(seconds: 20);
          if (!recent || s.restarts < 3) {
            if (!recent) s.restarts = 0;
            await _restartServer(s, reason: 'süreç sonlandı');
          }
          continue;
        }

        if (!alive) {
          await _stopSession(s);
          statsChanged = true;
          continue;
        }

        final poll = await _poll(s);
        final stats = poll.stats;
        if (stats != null) {
          if (_stats[s.remoteId] != stats) {
            _stats[s.remoteId] = stats;
            statsChanged = true;
          }
          if (s.draining && stats.idle) {
            await _stopSession(s);
            statsChanged = true;
            continue;
          }
        }

        await _runProbes(s, poll.core);
        await _watchdog(s);
        if (!_sessions.containsKey(s.remoteId)) continue;
        await _adapt(s, poll.core);

        if (cleanAppleDouble) await _cleanJunkFromLog(s);
      }

      if (statsChanged) onStatsChanged?.call();
    } catch (e) {
      debugPrint('Denetçi hatası: $e');
    } finally {
      _ticking = false;
    }
  }

  static final _copiedLine = RegExp(r'INFO\s+: (.+): Copied \((?:new|replaced existing)\)');

  /// macOS, NFS'te genişletilmiş öznitelikleri ._dosya (AppleDouble) olarak yazar. rclone'un
  /// --exclude filtresi bu dosyaları yalnızca listeden gizler, sunucuya yüklenmelerini engellemez.
  /// Yükleme günlüğünü izleyip sunucuya gitmiş bu dosyaları hemen siliyoruz.
  Future<void> _cleanJunkFromLog(_Session s) async {
    if (s.rcPort == 0) return;
    final file = File(s.logFile);
    final len = await _fileLength(s.logFile);
    if (len < s.logOffset) s.logOffset = 0; // günlük döndürüldü
    if (len == s.logOffset) return;

    final raf = await file.open();
    try {
      await raf.setPosition(s.logOffset);
      final bytes = await raf.read(min(len - s.logOffset, 4 * 1024 * 1024));
      s.logOffset += bytes.length;
      final text = utf8.decode(bytes, allowMalformed: true);
      for (final m in _copiedLine.allMatches(text)) {
        final path = m.group(1)!;
        final base = path.split('/').last;
        if (base.startsWith('._') || base == '.DS_Store' || base == '.apdisk') {
          await _rc(s, 'operations/deletefile', {'fs': s.fs, 'remote': path});
        }
      }
    } finally {
      await raf.close();
    }
  }

  Future<TransferStats?> _fetchStats(_Session s) async => (await _poll(s)).stats;

  /// rclone rc'yi yoklar: istatistikleri alır, yanıt süresini ölçer (p95 için) ve
  /// cevap gelmediğinde ardışık hata sayacını artırır (watchdog bunu kullanır).
  Future<({TransferStats? stats, Map<String, dynamic>? core})> _poll(_Session s) async {
    if (s.rcPort == 0) return (stats: null, core: null);
    final sw = Stopwatch()..start();
    final vfs = await _rc(s, 'vfs/stats', {});
    sw.stop();
    if (vfs == null) {
      s.rcFailures++;
      return (stats: null, core: null);
    }
    s.rcFailures = 0;
    s.latency.add(sw.elapsedMicroseconds / 1000.0);

    final disk = (vfs['diskCache'] as Map?) ?? const {};
    final core = await _rc(s, 'core/stats', {});
    return (
      stats: TransferStats(
        uploadsInProgress: (disk['uploadsInProgress'] as num?)?.toInt() ?? 0,
        uploadsQueued: (disk['uploadsQueued'] as num?)?.toInt() ?? 0,
        erroredFiles: (disk['erroredFiles'] as num?)?.toInt() ?? 0,
        speed: (core?['speed'] as num?)?.toDouble() ?? 0,
      ),
      core: core,
    );
  }

  // ---------------------------------------------------------------------------
  // Watchdog ve AIMD (çalışma anında uyarlama)
  // ---------------------------------------------------------------------------

  static bool _timeoutish(String message) {
    final l = message.toLowerCase();
    return l.contains('timeout') ||
        l.contains('timed out') ||
        l.contains('dial tcp') ||
        l.contains('connection reset') ||
        l.contains('broken pipe') ||
        l.contains('421') ||
        l.contains('too many connections') ||
        l.contains('unexpected eof');
  }

  Future<void> _rememberProfile(_Session s, {bool force = false}) async {
    final config = _configs[s.remoteId];
    if (config == null) return;
    final now = DateTime.now();
    if (!force && s.lastProfileSave != null && now.difference(s.lastProfileSave!) < const Duration(seconds: 60)) {
      return;
    }
    s.lastProfileSave = now;
    await LinkTuner.instance.remember(config, s.profile);
  }

  /// Canlı değiştirilebilen eşzamanlılık ayarlarını rc üzerinden uygular.
  Future<bool> _applyConcurrency(_Session s) async {
    final r = await _rc(s, 'options/set', {
      'main': {'Transfers': s.profile.transfers, 'Checkers': s.profile.checkers}
    });
    return r != null && r['error'] == null;
  }

  /// Arka uç yoklaması: ölçülen p95'in 3 katı, 8–20 sn.
  Duration _dataProbeTimeout(_Session s) => Duration(
        milliseconds: (s.profile.p95Ms * 3).round().clamp(8000, 20000),
      );

  /// Bağlama noktası yoklaması çok daha cömert olmalı: rclone yoğun bir kopyalama sırasında
  /// NFS isteklerini sıraya alır ve basit bir `stat` saniyelerce bekleyebilir. Bu MEŞGUL
  /// olmaktır, TIKALI olmak değil — 8 sn'lik bir sınır yanlış alarm üretip yıkıcı bir
  /// yeniden başlatmayı tetikliyordu.
  Duration _mountProbeTimeout(_Session s) => Duration(
        milliseconds: (s.profile.p95Ms * 10).round().clamp(45000, 90000),
      );

  /// Veri yolunu yoklar. **rclone'un rc arayüzü, FTP veri yolu tıkalıyken bile yanıt verir**;
  /// bu yüzden canlılık ölçümü rc'nin kendisi değil, rc üzerinden arka uca giden gerçek bir
  /// listeleme olmalıdır. `operations/list` VFS önbelleğini atlayıp sunucuya yeni bir veri
  /// bağlantısı açar — sorunun çıktığı yer tam olarak burası.
  Future<bool> _probeDataPath(_Session s) async {
    final sw = Stopwatch()..start();
    final r = await _rc(s, 'operations/list', {
      'fs': s.fs,
      'remote': '',
      'opt': {'dirsOnly': true, 'noModTime': true, 'noMimeType': true},
    }, timeout: _dataProbeTimeout(s));
    sw.stop();
    if (r == null || r['error'] != null) return false;
    s.probeLatency.add(sw.elapsedMicroseconds / 1000.0);
    return true;
  }

  /// Bağlama noktasını yoklar. `hard` bağlamada normal bir syscall süresiz bloke olacağı için
  /// ayrı bir süreçte çalıştırılır ve zaman aşımında öldürülür (`intr` sayesinde öldürülebilir).
  /// Var olmayan bir ada bakarız: `nonegnamecache` nedeniyle olumsuz sonuçlar önbelleğe
  /// alınmaz, yani istek gerçekten NFS sunucusuna gider.
  Future<bool> _probeMountPoint(_Session s) async {
    try {
      final proc = await Process.start(
        '/usr/bin/stat',
        ['-f', '%z', '${s.mountPoint}/.zydisk-probe-${DateTime.now().microsecondsSinceEpoch}'],
      );
      // Boruları boşalt, yoksa süreç yazarken bloke olabilir.
      unawaited(proc.stdout.drain<void>().catchError((_) {}));
      unawaited(proc.stderr.drain<void>().catchError((_) {}));
      try {
        await proc.exitCode.timeout(_mountProbeTimeout(s));
        return true; // dosya yok (çıkış kodu 1) olması önemli değil: yanıt geldi
      } on TimeoutException {
        proc.kill(ProcessSignal.sigkill);
        return false;
      }
    } catch (_) {
      return false;
    }
  }

  /// Her [_probeInterval] bir veri yolunu ve bağlama noktasını yoklar.
  static const _probeInterval = Duration(seconds: 12);

  Future<void> _runProbes(_Session s, Map<String, dynamic>? core) async {
    if (s.draining || s.rcPort == 0 || s.probeRunning || s.restarting) return;
    final now = DateTime.now();
    if (s.lastProbe != null && now.difference(s.lastProbe!) < _probeInterval) return;
    s.lastProbe = now;
    s.probeRunning = true;
    final name = _configs[s.remoteId]?.name ?? s.remoteId;
    try {
      final bytesBefore = (core?['bytes'] as num?)?.toInt() ?? 0;
      final dataOk = await _probeDataPath(s);
      final mountOk = await _probeMountPoint(s);
      if (dataOk && mountOk) {
        s.probeFailures = 0;
        return;
      }

      // Yoklama zaman aşımına uğradı — ama rclone bu sırada veri taşıyorsa sistem TIKALI
      // değil MEŞGUL demektir. Çalışan bir kopyalamanın ortasında rclone'u yeniden
      // başlatmak diski düşüren şeyin ta kendisi olur.
      final after = await _rc(s, 'core/stats', {});
      final bytesAfter = (after?['bytes'] as num?)?.toInt() ?? bytesBefore;
      final progressing = bytesAfter > bytesBefore;
      if (progressing) {
        s.probeFailures = 0;
        await LinkTuner.instance.log('$name · yoklama gecikti ama aktarım sürüyor '
            '(+${bytesAfter - bytesBefore} bayt): meşgul sayıldı, müdahale yok');
        return;
      }

      s.probeFailures++;
      s.lastProbeFailure = DateTime.now();
      await LinkTuner.instance.log('$name · yoklama başarısız (${s.probeFailures}. kez): '
          'veri yolu=${dataOk ? 'ok' : 'TIKALI'} bağlama noktası=${mountOk ? 'ok' : 'TIKALI'} '
          '· ilerleme yok (sınırlar ${_dataProbeTimeout(s).inSeconds}/'
          '${_mountProbeTimeout(s).inSeconds} sn)');
    } finally {
      s.probeRunning = false;
    }
  }

  /// Veri yolu tıkandıysa veya rclone rc'ye ulaşılamıyorsa birimi "bozuk" sayar, menü
  /// çubuğuna bildirir ve macOS "Sunucu bağlantıları kesildi" diyaloğunu göstermeye fırsat
  /// bulamadan rclone'u yeniden başlatarak tıkanmayı açar.
  Future<void> _watchdog(_Session s) async {
    if (s.draining) return;
    final name = _configs[s.remoteId]?.name ?? s.remoteId;

    final wedged = s.probeFailures > 0 || s.rcFailures >= 3;
    if (!wedged) {
      if (s.health != MountHealth.ok) {
        await LinkTuner.instance.log('$name · veri yolu yeniden yanıt veriyor; birim sağlıklı');
        _setHealth(s, MountHealth.ok);
        onStateChanged?.call(s.remoteId, true, null);
      }
      s.degradedSince = null;
      s.interventionNoted = false;
      return;
    }

    s.degradedSince ??= DateTime.now();
    if (s.health == MountHealth.ok) {
      _setHealth(s, MountHealth.degraded);
      await LinkTuner.instance.log('$name · veri yolu tıkandı '
          '(yoklama hatası=${s.probeFailures}, rc hatası=${s.rcFailures}); birim bozuk işaretlendi');
      onStateChanged?.call(s.remoteId, true, 'Sunucu yanıt vermiyor; ZyDisk toparlamaya çalışıyor.');
    }

    // Yeniden başlatmak YIKICI bir işlemdir: açık dosya tutamaçlarını koparır, süren
    // kopyalamaları I/O hatasıyla öldürür. Bu yüzden yalnızca üç ardışık yoklamanın da
    // başarısız olduğu (yani ~36 sn boyunca hiçbir ilerleme olmayan) gerçek tıkanmada,
    // ve en az 90 sn'de bir yapılır.
    final canRestart = watchdogRecovery &&
        (s.lastRestart == null || DateTime.now().difference(s.lastRestart!) > const Duration(seconds: 90));
    if ((s.probeFailures >= 3 || s.rcFailures >= 8) && !watchdogRecovery && !s.interventionNoted) {
      s.interventionNoted = true;
      await LinkTuner.instance.log('$name · tıkanma sürüyor ama otomatik toparlama KAPALI; '
          'yalnızca gözlemleniyor (yoklama hatası=${s.probeFailures}, rc hatası=${s.rcFailures})');
    }
    if ((s.probeFailures >= 3 || s.rcFailures >= 8) && canRestart) {
      _setHealth(s, MountHealth.recovering);
      // Tıkanmanın sebebi fazla eşzamanlılıksa tabana çek; rclone'u yeniden başlatmak
      // askıda kalan NFS isteklerini serbest bırakır (tutamaçlar diskte, bağlama bozulmaz).
      s.profile.transfers = 1;
      s.profile.checkers = 1;
      if (s.profile.ftpConcurrency > 2) s.profile.ftpConcurrency -= 1;
      await _rememberProfile(s, force: true);
      await _restartServer(s, reason: 'veri yolu ${s.probeFailures} yoklamadır tıkalı');
      s.probeFailures = 0;
      s.lastProbe = null; // yeniden başlattıktan hemen sonra tekrar yokla
    }
  }

  /// Birim düştüğü anda elimizdeki her şeyi tek bir yere yazar: hangi yoklama başarısızdı,
  /// rclone hâlâ yaşıyor/yanıt veriyor mu, rclone'un kendi hata sayacı ne diyor ve
  /// günlüğünün son hata satırları neler. Teşhis bu dökümden çıkar.
  Future<void> _logDropDiagnostics(_Session s) async {
    final name = _configs[s.remoteId]?.name ?? s.remoteId;
    final alive = await _isRclone(s.pid);
    final core = alive ? await _rc(s, 'core/stats', {}) : null;
    final rcOk = core != null;
    String? backendOk;
    if (alive) {
      backendOk = await _probeDataPath(s) ? 'ok' : 'TIKALI';
    }
    final logErrors = await _recentLogErrors(s, 5);

    final buf = StringBuffer()
      ..writeln('$name · BİRİM DÜŞTÜ — teşhis dökümü')
      ..writeln('    son yoklama hatası sayısı : ${s.probeFailures} '
          '(sonuncusu: ${s.lastProbeFailure?.toIso8601String() ?? 'yok'})')
      ..writeln('    rc hata sayısı            : ${s.rcFailures}')
      ..writeln('    rclone süreci             : ${alive ? 'yaşıyor (pid ${s.pid})' : 'YOK'}')
      ..writeln('    rc yanıt veriyor mu       : ${rcOk ? 'evet' : 'HAYIR'}')
      ..writeln('    arka uç (FTP) listeleme   : ${backendOk ?? 'denenemedi'}')
      ..writeln('    rclone hata sayacı        : ${(core?['errors'] as num?)?.toInt() ?? '-'} '
          '· son hata: ${core?['lastError'] ?? '-'}')
      ..writeln('    taşınan bayt              : ${(core?['bytes'] as num?)?.toInt() ?? '-'}')
      ..writeln('    ayarlar                   : ${s.profile.summary}')
      ..writeln('    toparlama                 : ${watchdogRecovery ? 'AÇIK' : 'kapalı'}');
    for (final line in logErrors) {
      buf.writeln('    rclone günlüğü            : $line');
    }
    await LinkTuner.instance.log(buf.toString().trimRight());
  }

  /// rclone günlüğünün sonundaki gerçek hata satırları (rc gürültüsü hariç).
  Future<List<String>> _recentLogErrors(_Session s, int count) async {
    try {
      final text = await File(s.logFile).readAsString();
      final lines = text
          .split('\n')
          .where((l) => (l.contains('ERROR') || l.contains('CRITICAL')) && !l.contains('rc: "operations/'))
          .toList();
      return lines.length <= count ? lines : lines.sublist(lines.length - count);
    } catch (_) {
      return const [];
    }
  }

  /// macOS birimi düşürdüyse (ör. "Sunucu bağlantıları kesildi") otomatik geri bağlar.
  Future<void> _autoRemount(_Session s) async {
    final config = _configs[s.remoteId];
    if (config == null) {
      await _stopSession(s);
      return;
    }
    final now = DateTime.now();
    if (s.lastRemount != null && now.difference(s.lastRemount!) < const Duration(seconds: 15)) return;
    s.lastRemount = now;
    s.remountAttempts++;

    if (s.remountAttempts > 5) {
      await LinkTuner.instance.log('${config.name} · otomatik yeniden bağlama başarısız (5 deneme); bırakılıyor');
      await _stopSession(s);
      onStateChanged?.call(s.remoteId, false, 'Birim düştü ve yeniden bağlanamadı.');
      return;
    }

    _setHealth(s, MountHealth.recovering);
    if (!await _isRclone(s.pid)) {
      await _restartServer(s, reason: 'birim düştü');
    }
    if (await _rc(s, 'vfs/stats', {}) == null) return; // rclone henüz toparlamadı; sonraki turda dene

    try {
      await DaemonClient.mount(
        port: s.port,
        mountPoint: s.mountPoint,
        timeoDs: s.timeoDs,
        retrans: s.retrans,
        noBrowse: s.noBrowse,
      );
      s.remountAttempts = 0;
      _setHealth(s, MountHealth.ok);
      await _applySpotlightSetting(s);
      await LinkTuner.instance.log('${config.name} · birim otomatik yeniden bağlandı');
      onStateChanged?.call(s.remoteId, true, 'Bağlantı koptu; sürücü otomatik yeniden bağlandı.');
    } catch (e) {
      await LinkTuner.instance.log('${config.name} · yeniden bağlanamadı: ${_platformMessage(e as Exception)}');
    }
  }

  /// AIMD: zaman aşımı/takılma görülen periyotta eşzamanlılığı yarıya indirir, temiz geçen
  /// periyotlarda birer birer artırır (TCP tıkanıklık denetimi gibi).
  Future<void> _adapt(_Session s, Map<String, dynamic>? core) async {
    if (s.draining || s.rcPort == 0) return;
    final now = DateTime.now();
    s.lastAdapt ??= now;
    if (now.difference(s.lastAdapt!) < const Duration(seconds: 15)) return;
    s.lastAdapt = now;

    final config = _configs[s.remoteId];
    final name = config?.name ?? s.remoteId;
    // Yalnızca gerçekten tıkanmış (ilerleme göstermeyen) yoklamalar kötü periyottur;
    // yoğun aktarım sırasındaki gecikme eşzamanlılığı düşürmek için sebep değildir.
    var bad = s.rcFailures > 0 || s.probeFailures > 0;

    if (core != null) {
      final errors = (core['errors'] as num?)?.toInt() ?? 0;
      final lastError = (core['lastError'] as String?) ?? '';
      if (s.lastErrorCount >= 0 && errors > s.lastErrorCount && _timeoutish(lastError)) bad = true;
      s.lastErrorCount = errors;

      // Ortada donmuş aktarım: bayt sayısı ilerlemiyor ve hız sıfır.
      final transferring = (core['transferring'] as List?) ?? const [];
      final current = <String, int>{};
      var stuck = false;
      for (final t in transferring) {
        if (t is! Map) continue;
        final key = '${t['name']}';
        final bytes = (t['bytes'] as num?)?.toInt() ?? 0;
        current[key] = bytes;
        final prev = s.lastTransferBytes[key];
        if (prev != null && prev == bytes && ((t['speed'] as num?)?.toDouble() ?? 0) < 1) stuck = true;
      }
      s.lastTransferBytes = current;
      if (stuck) {
        s.stuckStreak++;
        if (s.stuckStreak >= 2) bad = true;
      } else {
        s.stuckStreak = 0;
      }
    }

    // p95, arka uca giden gerçek listeleme sürelerinden gelir (localhost rc gidiş-dönüşü
    // değil — o milisaniyelerle ölçülür ve tıkanmayı göstermez). NFS timeo bunu izler.
    if (s.probeLatency.length >= 3) s.profile.p95Ms = s.probeLatency.p95;

    if (bad) {
      s.cleanPeriods = 0;
      s.badPeriods++;
      final t = max(1, s.profile.transfers ~/ 2);
      final c = max(1, s.profile.checkers ~/ 2);
      if (t != s.profile.transfers || c != s.profile.checkers) {
        s.profile.transfers = t;
        s.profile.checkers = c;
        final applied = await _applyConcurrency(s);
        await LinkTuner.instance.log('$name · zaman aşımı/takılma → eşzamanlılık yarıya indirildi: '
            'transfers=$t checkers=$c${applied ? '' : ' (rc uygulanamadı, sonraki bağlanışta geçerli)'}');
        await _rememberProfile(s, force: true);
        return;
      }
      // Taban eşzamanlılıkta hâlâ sorun var: canlı değiştirilemeyen FTP bağlantı havuzunu
      // küçült ve sunucuyu bağlamayı bozmadan yeniden başlat.
      final canRestart = s.lastConcurrencyRestart == null ||
          now.difference(s.lastConcurrencyRestart!) > const Duration(minutes: 5);
      if (s.profile.ftpConcurrency > 2 && canRestart) {
        s.profile.ftpConcurrency -= 1;
        s.lastConcurrencyRestart = now;
        await _rememberProfile(s, force: true);
        await _restartServer(s, reason: 'ftp-concurrency ${s.profile.ftpConcurrency} yapıldı');
      }
      return;
    }

    s.badPeriods = 0;
    // Ortada hiç ilerlemeyen bir aktarım varken "temiz periyot" sayma: eşzamanlılığı
    // artırmak tam da bu anda yanlış olur.
    if (s.stuckStreak > 0) {
      s.cleanPeriods = 0;
      await _rememberProfile(s);
      return;
    }
    s.cleanPeriods++;
    if (s.cleanPeriods >= 2) {
      s.cleanPeriods = 0;
      var changed = false;
      if (s.profile.transfers < s.profile.transfersCeiling) {
        s.profile.transfers++;
        changed = true;
      } else if (s.profile.checkers < s.profile.checkersCeiling) {
        s.profile.checkers++;
        changed = true;
      }
      if (changed) {
        await _applyConcurrency(s);
        await LinkTuner.instance.log('$name · temiz periyot → eşzamanlılık artırıldı: '
            'transfers=${s.profile.transfers} checkers=${s.profile.checkers}');
        await _rememberProfile(s, force: true);
        return;
      }
    }
    await _rememberProfile(s);
  }

  // ---------------------------------------------------------------------------
  // rclone remote control (rc)
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>?> _rc(_Session s, String method, Map<String, dynamic> body,
      {Duration timeout = const Duration(seconds: 5)}) async {
    if (s.rcPort == 0) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final req = await client.postUrl(Uri.parse('http://127.0.0.1:${s.rcPort}/$method'));
      req.headers.set(HttpHeaders.authorizationHeader,
          'Basic ${base64.encode(utf8.encode('zydisk:${s.rcPass}'))}');
      req.headers.contentType = ContentType.json;
      req.write(json.encode(body));
      final res = await req.close().timeout(timeout);
      final text = await res.transform(utf8.decoder).join().timeout(timeout);
      final decoded = text.isEmpty ? <String, dynamic>{} : json.decode(text) as Map<String, dynamic>;
      if (res.statusCode != 200) {
        return {'error': decoded['error'] ?? 'HTTP ${res.statusCode}'};
      }
      return decoded;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  // ---------------------------------------------------------------------------
  // Sistem yardımcıları
  // ---------------------------------------------------------------------------

  /// 127.0.0.1 kaynaklı NFS bağlama noktaları (tam yol eşleşmesi; "/Volumes/a" ≠ "/Volumes/ab").
  static Future<Set<String>> mountedNfsPoints() async {
    final result = await Process.run('/sbin/mount', ['-t', 'nfs']);
    return parseLocalNfsMounts(result.stdout as String);
  }

  @visibleForTesting
  static Set<String> parseLocalNfsMounts(String mountOutput) {
    final points = <String>{};
    for (final line in mountOutput.split('\n')) {
      final m = RegExp(r'^(?:127\.0\.0\.1|localhost):\S* on (.+) \(nfs').firstMatch(line);
      if (m != null) points.add(m.group(1)!);
    }
    return points;
  }

  Future<bool> _isForeignVolume(String mountPoint) async {
    final result = await Process.run('/sbin/mount', []);
    return (result.stdout as String).split('\n').any((l) => l.contains(' on $mountPoint ('));
  }

  Future<int?> _portFromNfsstat(String mountPoint) async {
    final r = await Process.run('nfsstat', ['-m']);
    final out = r.stdout as String;
    final idx = out.indexOf('$mountPoint from ');
    if (idx < 0) return null;
    final next = out.indexOf(RegExp(r'\n/\S'), idx + 1);
    final block = out.substring(idx, next < 0 ? out.length : next);
    final m = RegExp(r'port=(\d+)').firstMatch(block);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  Future<int?> _pidForPort(int port) async {
    final r = await Process.run('pgrep', ['-f', 'serve nfs .*127.0.0.1:$port']);
    final first = (r.stdout as String).trim().split('\n').first;
    return int.tryParse(first);
  }

  static Future<bool> _isRclone(int pid) async {
    if (pid <= 0) return false;
    final r = await Process.run('ps', ['-p', '$pid', '-o', 'comm=']);
    return r.exitCode == 0 && (r.stdout as String).contains('rclone');
  }

  static Future<void> _killPid(int pid) async {
    if (!await _isRclone(pid)) return;
    Process.killPid(pid, ProcessSignal.sigterm);
    for (var i = 0; i < 30; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (!await _isRclone(pid)) return;
    }
    Process.killPid(pid, ProcessSignal.sigkill);
  }

  static Future<bool> _portOpen(int port) async {
    try {
      final s = await Socket.connect('127.0.0.1', port, timeout: const Duration(milliseconds: 300));
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<int> _freePort() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = s.port;
    await s.close();
    return port;
  }

  static String _randomToken() {
    final r = Random.secure();
    return base64Url.encode(List<int>.generate(24, (_) => r.nextInt(256))).replaceAll('=', '');
  }

  static Future<int> _fileLength(String path) async {
    try {
      return await File(path).length();
    } catch (_) {
      return 0;
    }
  }

  static Future<void> _rotateLog(String path) async {
    final f = File(path);
    if (await f.exists() && await f.length() > 5 * 1024 * 1024) {
      await f.rename('$path.1');
    }
  }

  Future<String?> _readLogError(_Session s) async {
    try {
      final text = await File(s.logFile).readAsString();
      return _lastError(text);
    } catch (_) {
      return null;
    }
  }

  static String? _lastError(String text) {
    final lines = text.split('\n').where((l) => l.contains('ERROR') || l.contains('CRITICAL') || l.contains('Failed'));
    if (lines.isEmpty) return null;
    return lines.last.replaceFirst(RegExp(r'^\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2} '), '').trim();
  }

  static String _platformMessage(Exception e) {
    final s = e.toString();
    final m = RegExp(r'PlatformException\([^,]*, ([^,]*)').firstMatch(s);
    return m?.group(1) ?? s;
  }

  @visibleForTesting
  static MountResult classifyError(String raw) => _classify(raw);

  /// AIMD'nin "kötü periyot" saydığı hata imzaları.
  @visibleForTesting
  static bool looksLikeTimeout(String raw) => _timeoutish(raw);

  static MountResult _classify(String raw) {
    final l = raw.toLowerCase();
    if (l.contains('unable to authenticate') ||
        l.contains('permission denied') ||
        l.contains('530') ||
        l.contains('login incorrect') ||
        l.contains('invalidaccesskeyid') ||
        l.contains('signaturedoesnotmatch') ||
        l.contains('access denied') ||
        l.contains('authentication failed')) {
      return MountResult.fail('Kimlik doğrulama başarısız. Kullanıcı adı/parolayı kontrol edin.', MountErrorKind.auth);
    }
    if (l.contains('no such host') ||
        l.contains('connection refused') ||
        l.contains('i/o timeout') ||
        l.contains('network is unreachable') ||
        l.contains('timeout')) {
      return MountResult.fail('Sunucuya ulaşılamadı: $raw', MountErrorKind.network);
    }
    if (l.contains('directory not found') || l.contains('not found')) {
      return MountResult.fail('Uzak klasör bulunamadı: $raw');
    }
    return MountResult.fail(raw);
  }

  // ---------------------------------------------------------------------------
  // Kısayollar
  // ---------------------------------------------------------------------------

  static Future<void> openInFinder(RemoteConfig config) async {
    await Process.run('open', [getMountPoint(config)]);
  }

  static Future<void> openInTerminal(RemoteConfig config) async {
    await Process.run('open', ['-a', 'Terminal', getMountPoint(config)]);
  }

  static Future<void> openInVSCode(RemoteConfig config) async {
    final mountPoint = getMountPoint(config);
    try {
      final result = await Process.run('code', [mountPoint]);
      if (result.exitCode != 0) {
        await Process.run('open', ['-a', 'Visual Studio Code', mountPoint]);
      }
    } catch (_) {
      // Release derlemelerinde 'code' PATH'te olmayabilir.
      await Process.run('open', ['-a', 'Visual Studio Code', mountPoint]);
    }
  }
}
