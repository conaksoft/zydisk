import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'daemon_client.dart';

/// Kullanıcı tercihleri.
class AppSettings extends ChangeNotifier {
  static const _kUnmountOnQuit = 'unmountOnQuit';
  static const _kCleanAppleDouble = 'cleanAppleDouble';
  static const _kRequireAuth = 'requireAuthForSecrets';
  static const _kDisableSpotlight = 'disableSpotlightOnMounts';
  static const _kNoBrowse = 'hideFromFinderSidebar';
  static const _kWatchdogRecovery = 'watchdogRecovery';

  bool unmountOnQuit = true;
  bool cleanAppleDouble = true;
  bool requireAuthForSecrets = true;

  /// Bağlanan birimde Spotlight dizinlemesini kapat (`mdutil -i off`).
  /// Spotlight uzak diski sürekli tarar; bu sunucuya gereksiz listeleme yükü bindirir.
  bool disableSpotlightOnMounts = true;

  /// Birimi Finder kenar çubuğunda ve masaüstünde gösterme (NFS `nobrowse`).
  /// Kapalı olduğunda Finder birimi arka planda taramaya devam edebilir.
  bool hideFromFinderSidebar = false;

  /// Takılan bağlantıyı otomatik toparla: rclone'u yeniden başlat ve düşen sürücüyü geri bağla.
  /// Yeniden başlatmak açık dosyaları koparır, bu yüzden varsayılan olarak kapalıdır;
  /// kapalıyken ZyDisk yalnızca durumu gösterir ve günlüğe yazar.
  bool watchdogRecovery = false;
  bool launchAtLogin = false;
  bool biometryAvailable = false;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    unmountOnQuit = p.getBool(_kUnmountOnQuit) ?? true;
    cleanAppleDouble = p.getBool(_kCleanAppleDouble) ?? true;
    requireAuthForSecrets = p.getBool(_kRequireAuth) ?? true;
    disableSpotlightOnMounts = p.getBool(_kDisableSpotlight) ?? true;
    hideFromFinderSidebar = p.getBool(_kNoBrowse) ?? false;
    watchdogRecovery = p.getBool(_kWatchdogRecovery) ?? false;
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

  Future<void> setDisableSpotlightOnMounts(bool v) async {
    disableSpotlightOnMounts = v;
    await (await SharedPreferences.getInstance()).setBool(_kDisableSpotlight, v);
    notifyListeners();
  }

  Future<void> setHideFromFinderSidebar(bool v) async {
    hideFromFinderSidebar = v;
    await (await SharedPreferences.getInstance()).setBool(_kNoBrowse, v);
    notifyListeners();
  }

  Future<void> setWatchdogRecovery(bool v) async {
    watchdogRecovery = v;
    await (await SharedPreferences.getInstance()).setBool(_kWatchdogRecovery, v);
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
      return e.toString();
    }
  }

  /// Touch ID (yoksa Mac parolası) ile doğrulama. Ayar kapalıysa doğrudan izin verir.
  Future<bool> authenticate(String reason, {bool force = false}) async {
    if (!requireAuthForSecrets && !force) return true;
    try {
      return await DaemonClient.channel.invokeMethod<bool>('authenticate', {'reason': reason}) ?? false;
    } catch (_) {
      return false;
    }
  }
}
