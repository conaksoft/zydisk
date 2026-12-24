import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raidrive_macos/l10n/strings.dart';
import 'package:raidrive_macos/models/remote_config.dart';
import 'package:raidrive_macos/services/app_settings.dart';
import 'package:raidrive_macos/services/daemon_client.dart';
import 'package:raidrive_macos/services/mounter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final turkishLetter = RegExp('[çğıöşüÇĞİÖŞÜ]');

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    binding.platformDispatcher.clearAllTestValues();
    currentStrings = Strings.english;
  });

  void setMacLanguage(String code) => binding.platformDispatcher.localeTestValue = Locale(code);

  Future<AppSettings> startApp() async {
    final settings = AppSettings();
    addTearDown(settings.dispose);
    await settings.loadLanguage();
    return settings;
  }

  group('dil seçimi', () {
    test('otomatik: Türkçe Mac\'te Türkçe, diğerlerinde İngilizce', () async {
      for (final (mac, expected) in [('tr', 'tr'), ('en', 'en'), ('de', 'en'), ('ja', 'en')]) {
        setMacLanguage(mac);
        final settings = await startApp();
        expect(settings.language, AppLanguage.auto);
        expect(currentStrings.code, expected, reason: 'Mac: $mac');
      }
    });

    test('elle seçilen dil Mac\'in dilinden önce gelir ve sonraki açılışta korunur', () async {
      setMacLanguage('tr');
      await (await startApp()).setLanguage(AppLanguage.en);
      expect(currentStrings.code, 'en');

      currentStrings = Strings.turkish;
      expect((await startApp()).language, AppLanguage.en);
      expect(currentStrings.code, 'en');
    });

    test('Mac\'in dili uygulama açıkken değişirse otomatik seçim izler, elle seçilen dil kalır', () async {
      setMacLanguage('en');
      final settings = await startApp();
      setMacLanguage('tr');
      expect(currentStrings.code, 'tr');

      await settings.setLanguage(AppLanguage.en);
      setMacLanguage('de');
      setMacLanguage('tr');
      expect(currentStrings.code, 'en');
    });
  });

  test('ekranda duran hata, dil değişince yeni dilde okunur', () {
    final result = Mounter.classifyError('530 Login incorrect.');
    currentStrings = Strings.turkish;
    expect(result.error, 'Kimlik doğrulama başarısız. Kullanıcı adı/parolayı kontrol edin.');
    currentStrings = Strings.english;
    expect(result.error, 'Authentication failed. Check the username and password.');
  });

  test('servisin gönderdiği her hatanın İngilizcesi var', () {
    // Servis mesajları kaynağından okunur: yeni bir mesaj eklenip çevrilmezse bu test düşer.
    // update() mesajları yalnız günlüğe yazılır.
    final source = File('macos/ZyDiskDaemon/main.swift').readAsStringSync().split('func update(').first;
    final messages = RegExp(r'reply\(false, .*?"((?:\\\([^)]*\)|[^"\\])*)"')
        .allMatches(source)
        .map((m) => m[1]!.replaceAll(RegExp(r'\\\([^)]*\)'), 'X'))
        .followedBy(['Komut zaman aşımına uğradı: /sbin/mount_nfs -o port=1']).toList();
    expect(messages, hasLength(greaterThan(10)));
    for (final m in messages) {
      final english = Strings.english.helperMessage(m);
      expect(english, isNot(m), reason: 'çevrilmemiş: $m');
      expect(english, isNot(contains(turkishLetter)));
      expect(Strings.turkish.helperMessage(m), m);
    }
  });

  test('uygulama tarafındaki hata kodları iki dilde okunur', () {
    String text(String code, [String? message]) =>
        DaemonClient.errorMessage(PlatformException(code: code, message: message))(currentStrings);
    expect(text('TIMEOUT', 'Servis yanıt vermedi'), 'The background helper didn\'t respond.');
    expect(text('DAEMON_FAILED', '/Volumes/web zaten bağlı.'), '/Volumes/web is already connected.');
    expect(text('DAEMON_FAILED', 'umount: Resource busy'), 'umount: Resource busy');
    expect(text('DAEMON_FAILED'), 'unknown error');
    currentStrings = Strings.turkish;
    expect(text('TIMEOUT', 'Servis yanıt vermedi'), 'Arka plan servisi yanıt vermedi.');
  });

  test('İngilizcede tekil ve çoğul', () {
    const l = Strings.english;
    expect(l.drivesConnected(1), '1 drive connected');
    expect(l.drivesConnected(2), '2 drives connected');
    expect(l.showing(1, 5), 'Showing 1 of 5 drives');
    expect(l.cleaned(1), 'Deleted 1 unneeded file.');
  });

  test('Türkçe büyük harfli başlıklarda i, İ olur', () {
    expect(Strings.turkish.upper('Kimlik Doğrulama'), 'KİMLİK DOĞRULAMA');
    expect(Strings.english.upper('Authentication'), 'AUTHENTICATION');
  });

  test('anonim bağlantının adresi iki dilde', () {
    final config = RemoteConfig(
        id: '1', name: 'pub', host: 'h.com', port: 21, user: '', type: RemoteType.ftp, authMethod: AuthMethod.anonymous);
    expect(config.endpointLabel, 'anonymous@h.com:21');
    currentStrings = Strings.turkish;
    expect(config.endpointLabel, 'anonim@h.com:21');
  });
}
