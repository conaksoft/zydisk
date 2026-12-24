import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:raidrive_macos/l10n/strings.dart';
import 'package:raidrive_macos/main.dart';
import 'package:raidrive_macos/models/remote_config.dart';
import 'package:raidrive_macos/services/app_settings.dart';
import 'package:raidrive_macos/services/mounter.dart';
import 'package:raidrive_macos/services/session_manager.dart';
import 'package:raidrive_macos/ui/settings_window.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Gerçek sunucuya bağlanmadan, her durumdan bir sürücü gösterir.
class _FakeSession extends SessionManager {
  final bool empty;
  _FakeSession({this.empty = false});

  RemoteConfig _r(String id, String name, RemoteType type, {bool mounted = false, bool auto = false, bool anon = false}) =>
      RemoteConfig(
        id: id,
        name: name,
        host: '$name.example.com',
        port: 22,
        user: 'deploy',
        path: '/var/www',
        type: type,
        isMounted: mounted,
        autoMount: auto,
        authMethod: anon ? AuthMethod.anonymous : AuthMethod.password,
      );

  @override
  bool get loaded => true;
  @override
  Future<void> load({PasswordPrompt? onPasswordRequested}) async => notifyListeners();
  @override
  late final List<RemoteConfig> remotes = empty
      ? []
      : [
          _r('up', 'web', RemoteType.sftp, mounted: true, auto: true),
          _r('ok', 'photos', RemoteType.s3, mounted: true),
          _r('err', 'public-mirror', RemoteType.ftp, anon: true),
          _r('busy', 'office-nas', RemoteType.ftps, auto: true),
          _r('done', 'backup', RemoteType.sftp),
        ];
  @override
  int get mountedCount => remotes.where((r) => r.isMounted).length;
  @override
  int get pendingUploadsTotal => empty ? 0 : 3;
  @override
  TransferStats statsFor(String id) =>
      id == 'up' ? const TransferStats(uploadsInProgress: 3, speed: 2.4 * 1024 * 1024) : const TransferStats();
  @override
  bool isLoading(String id) => id == 'busy';
  @override
  String? busyLabel(String id) => id == 'busy' ? currentStrings.reconnecting : null;
  @override
  String? getError(String id) => id == 'err' ? currentStrings.nameUsedByVolume('public-mirror') : null;
  @override
  String? getNotice(String id) => id == 'done' ? currentStrings.finishingUploads(2) : null;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  final support = '${Platform.environment['HOME']}/Library/Application Support/com.conaksoft.zydisk';
  // Taşmalar gerçek yazı tipinin genişliğiyle ölçülür; ZyDisk onu ilk açılışta indirir.
  final hasFont = Directory(support).existsSync() &&
      Directory(support).listSync().where((f) => f.path.contains('/Inter_')).length >= 4;
  final skip = !hasFont
      ? 'ZyDisk bu Mac\'te hiç açılmamış (Inter yazı tipi yok)'
      : !File(Mounter.rcloneBin).existsSync()
          ? 'rclone yüklü değil'
          : false;

  var trayMenu = '';
  final menuLanguages = <String>[];

  setUpAll(() async {
    if (skip != false) return;
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => support);
    await GoogleFonts.pendingFonts([
      for (final w in [FontWeight.w400, FontWeight.w500, FontWeight.w600, FontWeight.w700])
        GoogleFonts.inter(fontWeight: w),
    ]);
  });

  setUp(() {
    trayMenu = '';
    menuLanguages.clear();
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (_) async => false);
    PackageInfo.setMockInitialValues(
        appName: 'ZyDisk', packageName: 'com.conaksoft.zydisk', version: '1.2.3', buildNumber: '1', buildSignature: '');
    messenger.setMockMethodCallHandler(const MethodChannel('tray_manager'), (call) async {
      if (call.method == 'setContextMenu') trayMenu = '${call.arguments}';
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('com.conaksoft.zydisk/daemon'), (call) async {
      if (call.method == 'setMenuLanguage') menuLanguages.add((call.arguments as Map)['code'] as String);
      return switch (call.method) {
        'daemonVersion' => '1.0',
        'bundledDaemonVersion' => '1.1',
        'biometryAvailable' => true,
        _ => null,
      };
    });
  });

  tearDown(() => currentStrings = Strings.english);

  Future<void> openApp(WidgetTester tester, AppLanguage language, Size size, {bool empty = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings();
    await settings.setLanguage(language);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<SessionManager>(create: (_) => _FakeSession(empty: empty)),
        ChangeNotifierProvider<AppSettings>.value(value: settings),
      ],
      child: const ZyDiskApp(),
    ));
    // Kurulum ekranı rclone dosyasına gerçekten bakar.
    await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  // Dönen ilerleme göstergeleri olduğundan pumpAndSettle kullanılamaz.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder.first);
    await settle(tester);
    await tester.tap(finder.first);
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
  }

  /// Ekrandaki bütün yazılar ve ipuçları.
  Set<String> visibleTexts(WidgetTester tester) => {
        for (final w in tester.widgetList<RichText>(find.byType(RichText))) w.text.toPlainText(),
        for (final w in tester.widgetList<Tooltip>(find.byType(Tooltip))) w.message ?? '',
      };

  /// Taşma olursa Flutter testi kendisi düşürür; burada çevrilmemiş metin aranır.
  void expectTranslated(WidgetTester tester, Strings l) {
    expect(tester.takeException(), isNull);
    final texts = visibleTexts(tester);
    expect(texts, isNotEmpty);
    expect(texts.where((t) => t.contains('—')), isEmpty, reason: 'uzun tire');
    if (l.code == 'en') {
      expect(texts.where((t) => t != 'Türkçe' && t.contains(RegExp('[çğıöşüÇĞİÖŞÜ]'))), isEmpty);
    } else {
      expect(texts.where((t) => t.contains(RegExp(r'\b(the|your|connect|drive|password|server)\b'))), isEmpty);
    }
  }

  for (final (language, l) in [(AppLanguage.en, Strings.english), (AppLanguage.tr, Strings.turkish)]) {
    for (final size in const [Size(620, 520), Size(760, 680)]) {
      final where = '${l.code} ${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('liste, menüler ve onay pencereleri ($where)', skip: skip != false, (tester) async {
        await openApp(tester, language, size);
        expect(find.text(l.drives), findsOneWidget);
        expectTranslated(tester, l);

        for (final tooltip in [l.filterByProtocol, l.sortBy(l.sortNameAsc), l.groupBy(l.groupNone)]) {
          await tap(tester, find.byTooltip(tooltip));
          expectTranslated(tester, l);
          await back(tester);
        }
        await tap(tester, find.byTooltip(l.groupBy(l.groupNone)));
        await tap(tester, find.text(l.groupByStatus));
        expect(find.text(l.upper(l.connected)), findsOneWidget);
        expectTranslated(tester, l);

        for (final item in [l.cleanServer, l.delete]) {
          await tap(tester, find.byTooltip(l.more));
          expectTranslated(tester, l);
          await tap(tester, find.text(item));
          expect(find.byType(AlertDialog), findsOneWidget);
          expectTranslated(tester, l);
          await tap(tester, find.text(l.cancel));
        }

        await tester.enterText(find.byType(TextField), 'zzz');
        await settle(tester);
        expect(find.text(l.noMatches), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'web');
        await settle(tester);
        expect(find.text(l.showing(1, 5)), findsOneWidget);
        expectTranslated(tester, l);
      });

      testWidgets('boş liste ve ayarlar ($where)', skip: skip != false, (tester) async {
        await openApp(tester, language, size, empty: true);
        expect(find.text(l.addFirstDrive), findsOneWidget);
        expectTranslated(tester, l);

        await tap(tester, find.byTooltip('${l.settings} (⌘,)'));
        expect(find.text(l.helperOutdated('1.0', '1.1')), findsOneWidget);
        expectTranslated(tester, l);
        for (final title in [l.requireTouchId, l.reset]) {
          await tester.scrollUntilVisible(find.text(title), 120,
              scrollable: find.descendant(of: find.byType(SettingsWindow), matching: find.byType(Scrollable)).first);
          expectTranslated(tester, l);
        }
        await tap(tester, find.text(l.reset));
        expect(find.text(l.resetConfirm), findsOneWidget);
        expectTranslated(tester, l);
      });

      testWidgets('yeni bağlantı, düzenleme ve parola ($where)', skip: skip != false, (tester) async {
        await openApp(tester, language, size);
        await tap(tester, find.text(l.newConnection));
        await tap(tester, find.text(l.save));
        expect(find.text(l.nameRequired), findsOneWidget);
        expectTranslated(tester, l);
        for (final type in RemoteType.values) {
          await tap(tester, find.text(type.label));
          expectTranslated(tester, l);
          await tap(tester, find.text(type == RemoteType.sftp ? l.sshKey : l.anonymous));
          expectTranslated(tester, l);
        }
        await tap(tester, find.byTooltip(l.back));

        await tap(tester, find.byTooltip(l.more));
        await tap(tester, find.text(l.edit));
        expect(find.text(l.saveChanges), findsOneWidget);
        expectTranslated(tester, l);
        await tap(tester, find.byTooltip(l.back));

        final session = tester.element(find.text(l.drives)).read<SessionManager>();
        for (final r in session.remotes.take(2)) {
          promptPasswordFromAnywhere(r, reason: l.authFailed);
          await settle(tester);
          expect(find.text(l.saveAndConnect), findsOneWidget);
          expectTranslated(tester, l);
          await tap(tester, find.text(l.cancel));
        }
      });
    }
  }

  testWidgets('dil Ayarlar\'dan değişince pencere, menü çubuğu ve uygulama menüsü birlikte değişir',
      skip: skip != false, (tester) async {
    await openApp(tester, AppLanguage.en, const Size(760, 680));
    expect(trayMenu, contains('Quit ZyDisk'));
    expect(menuLanguages.last, 'en');

    await tap(tester, find.byTooltip('Settings (⌘,)'));
    await tap(tester, find.text('Türkçe'));

    expect(find.byType(SettingsWindow), findsOneWidget);
    expect(find.text('Ayarlar'), findsOneWidget);
    expect(find.text('Settings'), findsNothing);
    expect(trayMenu, contains('ZyDisk\'ten Çık'));
    expect(trayMenu, contains('ZyDisk: 2 sürücü bağlı'));
    expect(menuLanguages.last, 'tr');
    expect((await SharedPreferences.getInstance()).getString('language'), 'tr');

    await back(tester);
    expect(find.text('Sürücüler'), findsOneWidget);
    expectTranslated(tester, Strings.turkish);
  });
}
