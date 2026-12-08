import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/remote_config.dart';

/// Bir sunucu için ölçülmüş/öğrenilmiş bağlantı ayarları.
///
/// Değerler sunucu başına (host:port:tip) saklanır; her bağlanışta yeniden ölçülür ve
/// çalışma sırasında AIMD ile düzeltilir.
class LinkProfile {
  /// Sunucunun aynı anda sorunsuz kaldırdığı ölçülen bağlantı sayısı (kontrol dahil).
  int maxConnections;
  int transfers;
  int checkers;

  /// FTP arka ucunun toplam bağlantı havuzu (`concurrency`). rclone bu sayıyı aşmak yerine
  /// bekler; sunucunun IP başına sınırına çarpıp zaman aşımına düşmesini engeller.
  int ftpConcurrency;

  /// Kontrol bağlantısı gidiş-dönüş süresi (ms).
  double rttMs;

  /// Dosya sistemi isteklerinin p95 yanıt süresi (ms). Çalışırken rclone rc yoklamalarından
  /// ölçülür; NFS `timeo` değeri buradan türetilir.
  double p95Ms;

  /// FTP banner / FEAT'ten okunan sunucu tanımı (ör. "220 ProFTPD", "FEAT: MLST, UTF8").
  String? serverInfo;

  /// 'olcum' (bu bağlanışta ölçüldü), 'ogrenilen' (kayıttan geldi), 'varsayilan' (ölçüm başarısız).
  String source;

  DateTime updatedAt;

  LinkProfile({
    required this.maxConnections,
    required this.transfers,
    required this.checkers,
    required this.ftpConcurrency,
    this.rttMs = 0,
    this.p95Ms = 0,
    this.serverInfo,
    this.source = 'varsayilan',
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  /// Ölçüm yapılamadığında kullanılan güvenli taban.
  factory LinkProfile.safeDefault() => LinkProfile(
        maxConnections: 3,
        transfers: 1,
        checkers: 1,
        ftpConcurrency: 2,
        source: 'varsayilan',
      );

  /// Kayıttan gelen profili bağlanış için hazırlar: tavan korunur ama başlangıç değerleri
  /// her zaman düşüktür. Öğrenilen tavana AIMD yeniden tırmanır.
  void resetToColdStart() {
    transfers = 1;
    checkers = 1;
    ftpConcurrency = maxConnections.clamp(2, 3);
  }

  /// S3/HTTPS gibi bağlantı sınırı olmayan uçlar için.
  factory LinkProfile.roomy() => LinkProfile(
        maxConnections: 8,
        transfers: 4,
        checkers: 4,
        ftpConcurrency: 8,
        source: 'varsayilan',
      );

  /// NFS `timeo` değeri (desisaniye). Ölçülen p95'in ~4 katı, 30–90 sn arasına sıkıştırılır.
  /// Sabit 50 (5 sn) yerine bu değer kullanıldığında yavaş bir FTP işlemi birimi düşürmez.
  /// Taban 60 sn: macOS'un "sunucu yanıt vermiyor" kararını geciktirir ve watchdog'a
  /// tıkanmayı fark edip rclone'u yeniden başlatması için zaman kazandırır. Ölçülen p95
  /// büyükse değer yukarı çıkar (en çok 120 sn).
  int get nfsTimeoDs {
    if (p95Ms <= 0) return 600;
    final ds = (p95Ms * 4 / 100).round();
    return ds.clamp(600, 1200);
  }

  /// NFS `retrans`: büyük timeo ile birlikte toplam bekleme süresini belirler.
  int get nfsRetrans => 3;

  /// rclone `--timeout`: takılan bir veri bağlantısında rclone'un pes edip yeniden deneme
  /// süresi. **Bu değerin macOS'un sunucuyu ölü sayma süresinden KISA olması şarttır.**
  /// Varsayılan 5 dakika ölümcüldü: tek bir takılan dosya okuması rclone 5 dk beklerken
  /// birimi düşürüyordu. Ölçülen p95'in 10 katı, 30–90 sn arası.
  /// Zaman aşımı ve deneme sayısı birlikte hesaplanır: bir NFS okumasının en kötü toplam
  /// süresi, NFS `timeo` bütçesinin %80'ini asla aşmamalıdır.
  ({int timeout, int retries}) get _readBudget {
    final budget = (nfsTimeoDs / 10) * 0.8; // saniye
    var timeout = p95Ms <= 0 ? 20 : (p95Ms * 5 / 1000).round().clamp(15, 30);
    var retries = ((budget / timeout).floor() - 1).clamp(1, 3);
    // Toplam süre bütçeyi aşıyorsa önce zaman aşımını kıs, sonra denemeyi.
    while (timeout * (retries + 1) >= budget && timeout > 10) {
      timeout--;
    }
    if (timeout * (retries + 1) >= budget) retries = 1;
    return (timeout: timeout, retries: retries);
  }

  int get timeoutSeconds => _readBudget.timeout;

  /// rclone `--low-level-retries`. **Bir NFS okuması, macOS sunucuyu ölü saymadan önce
  /// mutlaka sonuçlanmalıdır** — başarıyla ya da hatayla. Varsayılan 20 deneme ölümcüldü:
  /// her zaman aşımında sayaç sıfırlanıp okuma dakikalarca askıda kalıyor, macOS ise
  /// ~60 sn sonra pes edip birimi düşürüyordu. Hata dönmek askıda kalmaktan iyidir:
  /// uygulama "Input/output error" görür, disk ayakta kalır.
  int get lowLevelRetries => _readBudget.retries;

  /// Tek bir okumanın en kötü durumda süreceği toplam saniye (günlükte gösterilir).
  int get worstCaseReadSeconds => timeoutSeconds * (lowLevelRetries + 1);

  /// FTP veri bağlantısının boşta kalma sınırı; takılan bağlantı havuzda çürümesin.
  int get ftpIdleTimeoutSeconds => 30;

  /// rclone `--contimeout`: RTT'nin 8 katı, 10–30 sn arası.
  int get contimeoutSeconds {
    if (rttMs <= 0) return 15;
    return (rttMs * 8 / 1000).round().clamp(10, 30);
  }

  /// AIMD'nin çıkabileceği tavan (ölçülen bütçe).
  int get transfersCeiling => _budget(maxConnections).transfers;
  int get checkersCeiling => _budget(maxConnections).checkers;

  String get summary => 'transfers=$transfers checkers=$checkers '
      'ftp-concurrency=$ftpConcurrency contimeout=${contimeoutSeconds}s '
      'timeout=${timeoutSeconds}s retries=$lowLevelRetries '
      '(okuma en kötü ${worstCaseReadSeconds}s < nfs ${nfsTimeoDs ~/ 10}s) '
      'idle=${ftpIdleTimeoutSeconds}s '
      'nfs timeo=$nfsTimeoDs retrans=$nfsRetrans '
      '(rtt=${rttMs.toStringAsFixed(0)}ms p95=${p95Ms.toStringAsFixed(0)}ms, $source)';

  Map<String, dynamic> toJson() => {
        'maxConnections': maxConnections,
        'transfers': transfers,
        'checkers': checkers,
        'ftpConcurrency': ftpConcurrency,
        'rttMs': rttMs,
        'p95Ms': p95Ms,
        'serverInfo': serverInfo,
        'source': source,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory LinkProfile.fromJson(Map<String, dynamic> j) => LinkProfile(
        maxConnections: (j['maxConnections'] as num?)?.toInt() ?? 3,
        transfers: (j['transfers'] as num?)?.toInt() ?? 2,
        checkers: (j['checkers'] as num?)?.toInt() ?? 1,
        ftpConcurrency: (j['ftpConcurrency'] as num?)?.toInt() ?? 2,
        rttMs: (j['rttMs'] as num?)?.toDouble() ?? 0,
        p95Ms: (j['p95Ms'] as num?)?.toDouble() ?? 0,
        serverInfo: j['serverInfo'] as String?,
        source: j['source'] as String? ?? 'ogrenilen',
        updatedAt: DateTime.tryParse(j['updatedAt'] as String? ?? '') ?? DateTime.now(),
      );

  /// Ölçülen bağlantı tavanından rclone eşzamanlılık değerlerini türetir.
  /// Bir bağlantı kontrol kanalına ayrılır; kalanı aktarım ve denetleyicilere bölünür.
  static ({int transfers, int checkers}) _budget(int maxConnections) {
    final budget = (maxConnections - 1).clamp(1, 8);
    switch (budget) {
      case 1:
      case 2:
        return (transfers: 1, checkers: 1);
      case 3:
        return (transfers: 2, checkers: 1);
      case 4:
        return (transfers: 2, checkers: 2);
      case 5:
      case 6:
        return (transfers: 3, checkers: 2);
      default:
        return (transfers: 4, checkers: 3);
    }
  }

  /// Ölçülen bağlantı tavanından rclone eşzamanlılık değerlerini verir.
  static ({int transfers, int checkers}) budgetFor(int maxConnections) => _budget(maxConnections);
}

/// Sunucu başına bağlantı ayarlarını ölçen, saklayan ve günlükleyen yönetici.
class LinkTuner {
  LinkTuner._();
  static final LinkTuner instance = LinkTuner._();

  static const _ladderMax = 6;
  static const _totalBudget = Duration(seconds: 6);

  final Map<String, LinkProfile> _profiles = {};
  bool _loaded = false;
  Directory? _dir;
  IOSink? _log;

  static String keyFor(RemoteConfig c) => '${c.type.rcloneType}://${c.host}:${c.port}';

  Future<Directory> _supportDir() async {
    if (_dir != null) return _dir!;
    final d = await getApplicationSupportDirectory();
    await d.create(recursive: true);
    return _dir = d;
  }

  Future<File> _file() async => File('${(await _supportDir()).path}/link-profiles.json');

  Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (!await f.exists()) return;
      final raw = json.decode(await f.readAsString()) as Map<String, dynamic>;
      raw.forEach((k, v) {
        try {
          _profiles[k] = LinkProfile.fromJson(v as Map<String, dynamic>);
        } catch (_) {}
      });
    } catch (e) {
      debugPrint('Bağlantı profilleri okunamadı: $e');
    }
  }

  Future<void> _save() async {
    try {
      final f = await _file();
      await f.writeAsString(json.encode(_profiles.map((k, v) => MapEntry(k, v.toJson()))));
      await Process.run('chmod', ['600', f.path]);
    } catch (e) {
      debugPrint('Bağlantı profilleri yazılamadı: $e');
    }
  }

  /// Kayıtlı profilleri diskten okur (uygulama açılışında devralınan oturumlar için).
  Future<void> ensureLoaded() => _load();

  /// Kayıtlı profil (yoksa null). [ensureLoaded] veya [calibrate] sonrası doludur.
  LinkProfile? cached(RemoteConfig c) => _profiles[keyFor(c)];

  /// Uzak silindiğinde öğrenilen profili de unut.
  Future<void> forget(RemoteConfig c) async {
    await _load();
    if (_profiles.remove(keyFor(c)) != null) await _save();
  }

  /// Öğrenilenleri yazar (AIMD çalışırken çağrılır).
  Future<void> remember(RemoteConfig c, LinkProfile p) async {
    await _load();
    p.updatedAt = DateTime.now();
    _profiles[keyFor(c)] = p;
    await _save();
  }

  // ---------------------------------------------------------------------------
  // Günlük
  // ---------------------------------------------------------------------------

  Future<void> log(String message) async {
    final line = '${DateTime.now().toIso8601String()} $message';
    debugPrint('[ZyDisk tuner] $message');
    try {
      if (_log == null) {
        final logs = Directory('${(await _supportDir()).path}/logs');
        await logs.create(recursive: true);
        final f = File('${logs.path}/zd-tuner.log');
        if (await f.exists() && await f.length() > 1024 * 1024) {
          await f.rename('${f.path}.1');
        }
        _log = File('${logs.path}/zd-tuner.log').openWrite(mode: FileMode.append);
      }
      _log!.writeln(line);
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Kalibrasyon
  // ---------------------------------------------------------------------------

  /// Bağlanmadan önce kısa bir ölçüm yapar ve kullanılacak profili döndürür.
  ///
  /// Ölçüm en fazla [_totalBudget] sürer; başarısız olursa kayıtlı profile, o da yoksa
  /// güvenli varsayılana düşer. Sunucuya kimlik bilgisi gönderilmez; yalnızca TCP bağlantısı
  /// açılır, karşılama satırı ve (FTP'de) FEAT yanıtı okunur.
  Future<LinkProfile> calibrate(RemoteConfig config) async {
    await _load();
    final key = keyFor(config);
    final learned = _profiles[key];

    if (config.type == RemoteType.s3) {
      final p = learned ?? LinkProfile.roomy();
      p.source = learned == null ? 'varsayilan' : 'ogrenilen';
      _profiles[key] = p;
      await _save();
      await log('$key · S3/HTTPS: ölçüm atlandı · ${p.summary}');
      return p;
    }

    final deadline = DateTime.now().add(_totalBudget);
    LinkProfile? measured;
    try {
      measured = await _probe(config, deadline, learned).timeout(_totalBudget + const Duration(seconds: 2));
    } on TimeoutException {
      await log('$key · ölçüm zaman aşımına uğradı');
    } catch (e) {
      await log('$key · ölçüm başarısız: $e');
    }

    final profile = measured ?? learned ?? LinkProfile.safeDefault();
    if (measured == null && learned != null) {
      profile.source = 'ogrenilen';
    }
    // Daha önce ölçülmüş p95 varsa koru: tek bağlanışta yeniden ölçülemez.
    if (profile.p95Ms <= 0 && learned != null) profile.p95Ms = learned.p95Ms;

    _profiles[key] = profile;
    await _save();
    await log('$key · kalibrasyon → ${profile.summary}'
        '${profile.serverInfo == null ? '' : ' · ${profile.serverInfo}'}');
    return profile;
  }

  /// Kademeli eşzamanlılık merdiveni: 1, 2, 3… bağlantıyı aynı anda açık tutar; ilk
  /// başarısızlıkta durur ve o ana kadar taşınan bağlantı sayısını döndürür.
  Future<LinkProfile?> _probe(RemoteConfig config, DateTime deadline, LinkProfile? learned) async {
    final open = <_LineReader>[];
    var rttMs = 0.0;
    String? info;
    var reached = 0;
    final key = keyFor(config);

    try {
      for (var n = 1; n <= _ladderMax; n++) {
        if (DateTime.now().isAfter(deadline)) break;
        final remaining = deadline.difference(DateTime.now()).inMilliseconds;
        final connectTimeout = Duration(milliseconds: min(2500, max(800, remaining)));

        final sw = Stopwatch()..start();
        final Socket socket;
        try {
          socket = await Socket.connect(config.host, config.port, timeout: connectTimeout);
        } catch (e) {
          await log('$key · $n. eşzamanlı bağlantı açılamadı: $e');
          break;
        }
        sw.stop();
        try {
          socket.setOption(SocketOption.tcpNoDelay, true);
        } catch (_) {}
        final reader = _LineReader(socket);
        open.add(reader);
        if (n == 1) rttMs = sw.elapsedMicroseconds / 1000.0;

        // Karşılama satırı: FTP "220 …" / "421 …", SSH "SSH-2.0-…".
        // Implicit TLS (FTPS 990) düz metin karşılama göndermez; o durumda bağlantının
        // açılabilmiş olmasını başarı sayarız.
        final implicitTls = config.type == RemoteType.ftps && config.port == 990;
        final greeting = implicitTls ? '' : await reader.readLine(const Duration(milliseconds: 2000));
        if (greeting == null) {
          await log('$key · $n. bağlantıda karşılama gelmedi (zaman aşımı)');
          break;
        }
        final lower = greeting.toLowerCase();
        if (greeting.startsWith('421') ||
            lower.contains('too many') ||
            lower.contains('connection limit') ||
            lower.contains('max clients')) {
          await log('$key · $n. bağlantı reddedildi: ${greeting.trim()}');
          break;
        }
        if (n == 1 && greeting.isNotEmpty) {
          info = greeting.trim();
          if (config.type == RemoteType.ftp) {
            final feat = await _feat(reader);
            if (feat != null) info = '$info · $feat';
          }
        }
        reached = n;
      }
    } finally {
      for (final r in open) {
        await r.dispose();
      }
    }

    if (reached == 0) return null;

    // **Ölçülen tavanı başlangıç değeri olarak KULLANMA.** rclone'u altı bağlantılık bir
    // havuzla başlatmak, mount'un ilk saniyesinde altı FTP girişinin aynı anda istenmesine
    // yol açıyor; sunucu her biri için süreç çatallayıp ~2 sn kimlik doğrulama yaptığından
    // sondakiler zaman aşımına uğruyor ve birim düşüyor. Düşükten başla, AIMD tırmansın.
    return LinkProfile(
      maxConnections: reached,
      transfers: 1,
      checkers: 1,
      ftpConcurrency: reached.clamp(2, 3),
      rttMs: rttMs,
      p95Ms: learned?.p95Ms ?? 0,
      serverInfo: info,
      source: 'olcum',
    );
  }

  /// FEAT yanıtından desteklenen özellikleri tek satıra toplar. Kimlik doğrulaması
  /// gerektirmez; cevap vermeyen sunucularda null döner.
  Future<String?> _feat(_LineReader reader) async {
    try {
      reader.socket.write('FEAT\r\n');
      await reader.socket.flush();
      final lines = <String>[];
      final end = DateTime.now().add(const Duration(milliseconds: 1500));
      while (DateTime.now().isBefore(end) && lines.length < 40) {
        final line = await reader.readLine(const Duration(milliseconds: 700));
        if (line == null) break;
        lines.add(line.trim());
        if (RegExp(r'^(211|500|502|530|550) ').hasMatch(line)) break;
      }
      final feats = lines
          .map((l) => l.trim().split(RegExp(r'\s+')).first)
          .where((l) => RegExp(r'^[A-Z]{3,}$').hasMatch(l))
          .toSet()
          .toList();
      if (feats.isEmpty) return null;
      return 'FEAT: ${feats.take(8).join(',')}';
    } catch (_) {
      return null;
    }
  }
}

/// Tek abonelikli bir soketten satır satır okur (CRLF'e kadar), aradaki veriyi tamponlar.
class _LineReader {
  final Socket socket;
  final StringBuffer _buffer = StringBuffer();
  late final StreamSubscription<List<int>> _sub;
  Completer<String?>? _waiting;
  bool _closed = false;

  _LineReader(this.socket) {
    _sub = socket.listen(
      (data) {
        _buffer.write(utf8.decode(data, allowMalformed: true));
        _tryComplete();
      },
      onError: (_) => _finish(),
      onDone: _finish,
      cancelOnError: false,
    );
  }

  void _finish() {
    _closed = true;
    _waiting?.complete(null);
    _waiting = null;
  }

  void _tryComplete() {
    final waiting = _waiting;
    if (waiting == null) return;
    final text = _buffer.toString();
    final idx = text.indexOf('\n');
    if (idx < 0) return;
    _buffer.clear();
    _buffer.write(text.substring(idx + 1));
    _waiting = null;
    waiting.complete(text.substring(0, idx + 1));
  }

  /// Bir satır okur; [timeout] içinde satır gelmezse null döner.
  Future<String?> readLine(Duration timeout) {
    final text = _buffer.toString();
    final idx = text.indexOf('\n');
    if (idx >= 0) {
      _buffer.clear();
      _buffer.write(text.substring(idx + 1));
      return Future.value(text.substring(0, idx + 1));
    }
    if (_closed) return Future.value(null);

    final completer = Completer<String?>();
    _waiting = completer;
    Timer(timeout, () {
      if (_waiting == completer && !completer.isCompleted) {
        _waiting = null;
        completer.complete(null);
      }
    });
    return completer.future;
  }

  Future<void> dispose() async {
    _closed = true;
    try {
      await _sub.cancel();
    } catch (_) {}
    try {
      socket.destroy();
    } catch (_) {}
  }
}

/// Gözlenen gecikmelerden kayan p95 hesaplar (son [capacity] örnek).
class LatencyWindow {
  final int capacity;
  final List<double> _samples = [];

  LatencyWindow({this.capacity = 40});

  void add(double ms) {
    _samples.add(ms);
    if (_samples.length > capacity) _samples.removeAt(0);
  }

  int get length => _samples.length;

  double get p95 {
    if (_samples.isEmpty) return 0;
    final sorted = List<double>.from(_samples)..sort();
    final idx = ((sorted.length - 1) * 0.95).round();
    return sorted[idx];
  }
}
