import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/strings.dart';
import 'daemon_client.dart';

/// Kullanıcı tercihleri.
class AppSettings extends ChangeNotifier with WidgetsBindingObserver {
  static const _kUnmountOnQuit = 'unmountOnQuit';
  static const _kCleanAppleDouble = 'cleanAppleDouble';
  static const _kRequireAuth = 'requireAuthForSecrets';
  static const _kLanguage = 'language';

  bool unmountOnQuit = true;
  bool cleanAppleDouble = true;
  bool requireAuthForSecrets = true;
  bool launchAtLogin = false;
  bool biometryAvailable = false;
  AppLanguage language = AppLanguage.auto;

  /// Kurulum ekranı [load] çağrılmadan önce göründüğü için dil, uygulama çizilmeden okunur.
  Future<void> loadLanguage() async {
    WidgetsBinding.instance.addObserver(this);
    final saved = (await SharedPreferences.getInstance()).getString(_kLanguage);
    language = AppLanguage.values.asNameMap()[saved] ?? AppLanguage.auto;
    _applyLanguage();
  }

  Future<void> setLanguage(AppLanguage v) async {
    language = v;
    _applyLanguage();
    await (await SharedPreferences.getInstance()).setString(_kLanguage, v.name);
  }

  /// Etkin dili seçer. Otomatikte Mac'in birinci diline bakar.
  void _applyLanguage() {
    currentStrings = switch (language) {
      AppLanguage.tr => Strings.turkish,
      AppLanguage.en => Strings.english,
      AppLanguage.auto => Strings.of(WidgetsBinding.instance.platformDispatcher.locale.languageCode),
    };
    notifyListeners();
  }

  /// macOS dil listesini uygulama başladıktan sonra da gönderebilir.
  @override
  void didChangeLocales(List<Locale>? locales) => _applyLanguage();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    unmountOnQuit = p.getBool(_kUnmountOnQuit) ?? true;
    cleanAppleDouble = p.getBool(_kCleanAppleDouble) ?? true;
    requireAuthForSecrets = p.getBool(_kRequireAuth) ?? true;
    try {
      launchAtLogin = await DaemonClient.channel.invokeMethod<bool>('getLaunchAtLogin') ?? false;
      biometryAvailable = await DaemonClient.channel.invokeMethod<bool>('biometryAvailable') ?? false;
    } catch (_) {}
    notifyListeners();
  }

  Future<void> setUnmountOnQuit(bool v) async {
    unmountOnQuit = v;
    await (await SharedPreferences.getInstance()).setBool(_kUnmountOnQuit, v);
    notifyListeners();
  }

  Future<void> setCleanAppleDouble(bool v) async {
    cleanAppleDouble = v;
    await (await SharedPreferences.getInstance()).setBool(_kCleanAppleDouble, v);
    notifyListeners();
  }

  Future<void> setRequireAuthForSecrets(bool v) async {
    requireAuthForSecrets = v;
    await (await SharedPreferences.getInstance()).setBool(_kRequireAuth, v);
    notifyListeners();
  }

  /// Hata olursa mesajı döndürür.
  Future<String?> setLaunchAtLogin(bool v) async {
    try {
      launchAtLogin = await DaemonClient.channel.invokeMethod<bool>('setLaunchAtLogin', {'enabled': v}) ?? false;
      notifyListeners();
      return null;
    } catch (e) {
      notifyListeners();
      return DaemonClient.errorMessage(e)(currentStrings);
    }
  }

  /// Touch ID (yoksa Mac parolası) ile doğrulama. Ayar kapalıysa doğrudan izin verir.
  Future<bool> authenticate(String reason, {bool force = false}) async {
    if (!requireAuthForSecrets && !force) return true;
    try {
      return await DaemonClient.channel.invokeMethod<bool>('authenticate', {
            'reason': reason,
            'usePassword': currentStrings.authUsePassword,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
