import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Ayarlar'daki dil seçimi. [auto]: Mac'in dili Türkçeyse Türkçe, değilse İngilizce.
enum AppLanguage { auto, tr, en }

/// Dile göre yazılan metin. Servisler hata ve durum için hazır metin yerine bunu saklar; dil değişince
/// ekranda duran mesaj da yeni dilde görünür.
typedef Message = String Function(Strings l);

/// Etkin dil. BuildContext'i olmayan yerler (servisler, menü çubuğu) içindir; widget'lar `context.l10n` kullanır.
Strings currentStrings = Strings.english;

/// Metni kullanıcıya gösterilen istisna ("Exception: " öneki olmadan, etkin dilde).
class LocalizedException implements Exception {
  final Message message;
  const LocalizedException(this.message);

  @override
  String toString() => message(currentStrings);
}

/// Kullanıcının gördüğü bütün metinler: önce İngilizcesi, sonra Türkçesi.
class Strings {
  final bool _tr;
  const Strings._(this._tr);

  static const english = Strings._(false);
  static const turkish = Strings._(true);

  static Strings of(String languageCode) => languageCode == 'tr' ? turkish : english;

  String get code => _tr ? 'tr' : 'en';

  String _t(String en, String tr) => _tr ? tr : en;

  /// İngilizcede sayıya göre tekil veya çoğul.
  static String _n(int n, String one, String many) => '$n ${n == 1 ? one : many}';

  /// Büyük harfli başlıklar için: Dart'ın toUpperCase'i Türkçedeki "i"yi "I" yapar.
  String upper(String s) => (_tr ? s.replaceAll('i', 'İ') : s).toUpperCase();

  // ---------------------------------------------------------------------------
  // Ortak
  // ---------------------------------------------------------------------------

  String get cancel => _t('Cancel', 'Vazgeç');
  String get delete => _t('Delete', 'Sil');
  String get back => _t('Back (Esc)', 'Geri (Esc)');
  String get settings => _t('Settings', 'Ayarlar');
  String get password => _t('Password', 'Parola');
  String get protocol => _t('Protocol', 'Protokol');
  String get connect => _t('Connect', 'Bağla');
  String get eject => _t('Eject', 'Ayır');
  String get connected => _t('Connected', 'Bağlı');
  String get notConnected => _t('Not connected', 'Bağlı değil');
  String get newConnection => _t('New Connection', 'Yeni Bağlantı');
  String get noConnections => _t('No connections yet', 'Henüz bağlantı yok');
  String get connectAutomatically => _t('Connect automatically', 'Açılışta otomatik bağlan');

  // ---------------------------------------------------------------------------
  // Ana pencere, durum çubuğu ve menü çubuğu
  // ---------------------------------------------------------------------------

  String get ejectingSafely => _t('Ejecting drives safely…', 'Sürücüler güvenle ayrılıyor…');
  String waitingForUploads(int n) =>
      _t('Waiting for ${_n(n, 'file', 'files')} to upload', '$n dosyanın yüklemesi bekleniyor');
  String get noDrivesConnected => _t('No drives connected', 'Bağlı sürücü yok');
  String drivesConnected(int n) => _t(_n(n, 'drive connected', 'drives connected'), '$n sürücü bağlı');
  String uploadingFiles(int n) => _t('Uploading ${_n(n, 'file', 'files')}', '$n dosya yükleniyor');
  String get updates => _t('Updates', 'Güncellemeler');
  String get ejectAll => _t('Eject All', 'Tümünü Ayır');
  String get openApp => _t('Open ZyDisk', "ZyDisk'i Aç");
  String get quitApp => _t('Quit ZyDisk', "ZyDisk'ten Çık");

  // ---------------------------------------------------------------------------
  // Sürücü listesi
  // ---------------------------------------------------------------------------

  String get drives => _t('Drives', 'Sürücüler');
  String connections(int n) => _t(_n(n, 'connection', 'connections'), '$n bağlantı');
  String connectedCount(int n) => _t('$n connected', '$n bağlı');
  String get searchHint => _t('Search  (⌘F)', 'Ara: ad, sunucu, kullanıcı, yol…  (⌘F)');
  String get all => _t('All', 'Tümü');
  String get filterByProtocol => _t('Filter by protocol', 'Protokole göre filtrele');
  String get allProtocols => _t('All protocols', 'Tüm protokoller');

  String sortBy(String order) => _t('Sort: $order', 'Sırala: $order');
  String get sortNameAsc => _t('Name (A → Z)', 'Ad (A → Z)');
  String get sortNameDesc => _t('Name (Z → A)', 'Ad (Z → A)');
  String get sortConnectedFirst => _t('Connected first', 'Önce bağlı olanlar');
  String get sortNewest => _t('Newest first', 'En yeni eklenen');
  String get sortOldest => _t('Oldest first', 'En eski eklenen');

  String groupBy(String mode) => _t('Group: $mode', 'Grupla: $mode');
  String get groupNone => _t('None', 'Gruplama yok');
  String get groupByProtocol => _t('By protocol', 'Protokole göre');
  String get groupByStatus => _t('By status', 'Duruma göre');
  String get groupByServer => _t('By server', 'Sunucuya göre');

  String showing(int shown, int total) =>
      _t('Showing $shown of ${_n(total, 'drive', 'drives')}', '$total sürücüden $shown tanesi gösteriliyor');
  String get clear => _t('Clear', 'Temizle');
  String get noMatches => _t('No matching drives', 'Eşleşen sürücü yok');
  String get noMatchesHint =>
      _t('Try a different search or filter.', 'Aramayı veya filtreleri değiştirmeyi deneyin.');
  String get clearFilters => _t('Clear Filters', 'Filtreleri temizle');
  String get addFirstDrive => _t('Add your first drive', 'İlk sürücünü ekle');
  String get addFirstDriveHint => _t(
        'Use SFTP, FTP/FTPS or S3-compatible storage\nlike a local disk in Finder.',
        'SFTP, FTP/FTPS veya S3 uyumlu bir depolamayı\nFinder\'da yerel bir disk gibi kullan.',
      );

  String get connectsAutomatically => _t('Connects automatically when ZyDisk opens', 'Açılışta otomatik bağlanır');
  String uploading(int n) => _t('Uploading $n', '$n yükleniyor');
  String perSecond(String size) => _t('$size/s', '$size/sn');
  String get refresh => _t('Refresh', 'Yenile');
  String get listRefreshed => _t('Folder list refreshed', 'Klasör listesi yenilendi');
  String get copyPath => _t('Copy path', 'Yolu kopyala');
  String copied(String path) => _t('Copied: $path', 'Kopyalandı: $path');
  String get more => _t('More', 'Diğer');
  String get edit => _t('Edit', 'Düzenle');

  String get cleanServer => _t('Delete ._ files on the server', 'Sunucudaki ._ dosyalarını temizle');
  String get cleanServerTitle => _t('Clean Up Server', 'Sunucuyu temizle');
  String cleanServerMessage(String name) => _t(
        'All ._* (AppleDouble), .DS_Store and .apdisk files on "$name" will be permanently deleted. '
            'This can take a while on large servers.',
        '"$name" üzerindeki tüm ._* (AppleDouble), .DS_Store ve .apdisk dosyaları kalıcı olarak silinecek. '
            'Büyük sunucularda bu işlem biraz sürebilir.',
      );
  String get cleanUp => _t('Clean Up', 'Temizle');
  String get scanningServer => _t('Scanning the server…', 'Sunucu taranıyor…');
  String cleaned(int n) => n == 0
      ? _t('There was nothing to clean up.', 'Temizlenecek dosya bulunamadı.')
      : _t('Deleted ${_n(n, 'unneeded file', 'unneeded files')}.', '$n gereksiz dosya silindi.');
  String cleanFailed(String? error) => _t(
        'Couldn\'t finish cleaning up: ${error ?? unknownError}',
        'Temizlik tamamlanamadı: ${error ?? unknownError}',
      );

  String get deleteTitle => _t('Delete Connection', 'Bağlantıyı sil');
  String deleteMessage(String name) => _t(
        'Delete "$name"? Its saved password will also be removed from your keychain. '
            'Your files on the server won\'t be affected.',
        '"$name" silinsin mi? Kayıtlı parolası da anahtar zincirinden kaldırılır. '
            'Sunucudaki dosyalarınız etkilenmez.',
      );

  // ---------------------------------------------------------------------------
  // Parola penceresi
  // ---------------------------------------------------------------------------

  String get passwordRequired => _t('Password required', 'Parola gerekli');
  String get secretKeyRequired => _t('Secret key required', 'Secret Key gerekli');
  String enterPassword(String name, String endpoint) => _t(
        'Enter the password for "$name" ($endpoint). It will be saved securely in your keychain.',
        '"$name" ($endpoint) için parolayı girin. Anahtar zincirinize güvenle kaydedilir.',
      );
  String enterSecretKey(String name, String endpoint) => _t(
        'Enter the secret access key for "$name" ($endpoint). It will be saved securely in your keychain.',
        '"$name" ($endpoint) için secret access key girin. Anahtar zincirinize güvenle kaydedilir.',
      );
  String get saveAndConnect => _t('Save and Connect', 'Kaydet ve Bağla');

  // ---------------------------------------------------------------------------
  // Bağlantı ekleme ve düzenleme
  // ---------------------------------------------------------------------------

  String get editConnection => _t('Edit Connection', 'Bağlantıyı Düzenle');
  String get connection => _t('Connection', 'Bağlantı');
  String get authentication => _t('Authentication', 'Kimlik Doğrulama');
  String get options => _t('Options', 'Seçenekler');

  String get driveName => _t('Drive name', 'Sürücü adı');
  String get driveNameHint => _t('my-server', 'sunucum');
  String get driveNameHelper =>
      _t('Appears in Finder as /Volumes/<name>', 'Finder\'da /Volumes/<ad> olarak görünür');
  String get nameRequired => _t('Enter a name', 'Ad gerekli');
  String get nameInvalid => _t('Use only letters, numbers, - and _', 'Yalnızca harf, rakam, - ve _');
  String get nameTooLong => _t('Use 64 characters or fewer', 'En fazla 64 karakter');
  String get nameTaken => _t('This name is already in use', 'Bu ad zaten kullanılıyor');
  String get remoteFolder => _t('Remote folder', 'Uzak klasör');
  String get bucketPath => _t('Bucket / path', 'Bucket / yol');
  String get bucketPathHint => _t('bucket/folder', 'bucket/klasor');
  String get server => _t('Server', 'Sunucu');
  String get serverHint => _t('example.com or 192.168.1.10', 'ornek.com veya 192.168.1.10');
  String get serverRequired => _t('Enter a server address', 'Sunucu gerekli');
  String get portInvalid => _t('Invalid', 'Geçersiz');
  String get username => _t('Username', 'Kullanıcı adı');
  String get fieldRequired => _t('Required', 'Gerekli');

  String get accessKey => _t('Access Key', 'Erişim Anahtarı');
  String get sshKey => _t('SSH Key', 'SSH Anahtarı');
  String get anonymous => _t('Anonymous', 'Anonim');
  String get anonymousS3Note => _t(
        'No keys are used. Only public buckets can be read, and most servers don\'t allow anonymous writes.',
        'Anahtar kullanılmaz. Yalnızca herkese açık (public) bucket\'lar okunabilir; '
            'çoğu sunucu anonim yazmaya izin vermez.',
      );
  String get anonymousFtpNote => _t(
        'You don\'t need a username or password: ZyDisk signs in as "anonymous". '
            'The connection fails if the server doesn\'t allow anonymous access.',
        'Kullanıcı adı ve parola girilmez; sunucuya "anonymous" olarak bağlanılır. '
            'Sunucu anonim girişe izin vermiyorsa bağlantı başarısız olur.',
      );
  String get keepPasswordHint => _t('Leave empty to keep the current one', 'Değiştirmek istemiyorsanız boş bırakın');
  String get keychainNote => _t(
        'Passwords are kept in the macOS Keychain, never on disk in plain text.',
        'Parolalar macOS Anahtar Zinciri\'nde saklanır, diske düz metin yazılmaz.',
      );
  String get showSavedPassword => _t('Show saved password (Touch ID)', 'Kayıtlı parolayı göster (Touch ID)');
  String get noSavedPassword => _t('There is no saved password.', 'Kayıtlı parola yok.');
  String get privateKeyFile => _t('Private key file', 'Özel anahtar dosyası');
  String get keyFileRequired => _t('Choose a key file', 'Anahtar dosyası gerekli');
  String get chooseFile => _t('Choose a file', 'Dosya seç');
  String get connectAutomaticallyHint => _t(
        'This drive connects by itself when ZyDisk opens.',
        'ZyDisk başladığında bu sürücü kendiliğinden bağlanır.',
      );

  String get testConnection => _t('Test Connection', 'Bağlantıyı Test Et');
  String get testing => _t('Testing…', 'Deneniyor…');
  String get testSucceeded => _t('Connection successful.', 'Bağlantı başarılı.');
  String get save => _t('Save', 'Kaydet');
  String get saveChanges => _t('Save Changes', 'Güncelle');
  String saveFailed(Object error) => _t('Couldn\'t save: $error', 'Kaydedilemedi: $error');

  // ---------------------------------------------------------------------------
  // Ayarlar
  // ---------------------------------------------------------------------------

  String get backgroundHelper => _t('Background Helper', 'Arka Plan Servisi');
  String get helperChecking => _t('Checking…', 'Kontrol ediliyor…');
  String helperRunning(String version) => _t('Running · v$version', 'Çalışıyor · v$version');
  String helperOutdated(String from, String to) =>
      _t('Update needed (v$from → v$to)', 'Güncelleme gerekli (v$from → v$to)');
  String get helperMissing => _t('Not installed or out of date', 'Kurulu değil veya eski sürüm');
  String get helperInstall => _t('Install or Update', 'Kur / Güncelle');
  String get helperRemove => _t('Remove', 'Kaldır');
  String get helperAbout => _t(
        'Connecting drives on macOS needs administrator rights. Once this helper is installed, connecting and '
            'ejecting never ask for a password. macOS asks you to approve the installation. Apple doesn\'t let '
            'third-party apps use Touch ID for administrator approval, so you enter your password this one time.',
        'Sürücüleri bağlamak macOS\'ta yönetici yetkisi gerektirir. Bu servis bir kez kurulduktan sonra bağlama ve '
            'ayırma işlemleri hiçbir zaman parola sormaz. Kurulum onayı macOS tarafından gösterilir; Apple, üçüncü '
            'parti uygulamaların yönetici onayında Touch ID kullanmasına izin vermediği için bu tek seferlik adımda '
            'parola istenir.',
      );
  String get helperReady => _t('The background helper is ready.', 'Arka plan servisi hazır.');
  String get helperInstallFailed => _t(
        'The helper wasn\'t installed, or the request wasn\'t approved.',
        'Servis kurulamadı veya onay verilmedi.',
      );
  String get ejectAllFirst => _t('Eject all drives first.', 'Önce tüm sürücüleri ayırın.');
  String get helperRemoveTitle => _t('Remove Helper', 'Servisi kaldır');
  String get helperRemoveMessage => _t(
        'If you remove the background helper, you\'ll need to approve it as an administrator again to connect drives.',
        'Arka plan servisi kaldırılırsa sürücüleri tekrar bağlamak için yeniden yönetici onayı gerekir.',
      );
  String get helperRemoved => _t('The helper was removed.', 'Servis kaldırıldı.');
  String get helperRemoveFailed => _t('The helper couldn\'t be removed.', 'Servis kaldırılamadı.');

  /// macOS yönetici onayı penceresinin metni.
  String get helperInstallPrompt => _t(
        'ZyDisk will install its background helper so it can connect and eject drives without asking for a password. '
            'You only need to approve this once.',
        'ZyDisk, sürücüleri parola sormadan bağlayıp ayırabilmek için arka plan servisini kuracak. '
            'Bu onay yalnızca bir kez istenir.',
      );

  String get general => _t('General', 'Genel');
  String get language => _t('Language', 'Dil');
  String get languageHint => _t('Automatic follows your Mac\'s language.', 'Otomatik, Mac\'inizin dilini izler.');
  String languageName(AppLanguage choice) => switch (choice) {
        AppLanguage.auto => _t('Automatic', 'Otomatik'),
        AppLanguage.tr => 'Türkçe',
        AppLanguage.en => 'English',
      };
  String get openAtLogin => _t('Open at login', 'Oturum açılışında başlat');
  String get openAtLoginHint => _t(
        'ZyDisk opens in the menu bar when you log in and connects your automatic drives.',
        'ZyDisk Mac açıldığında menü çubuğunda başlar; otomatik sürücüler bağlanır.',
      );
  String get ejectOnQuit => _t('Eject drives when quitting', 'Çıkarken sürücüleri ayır');
  String get ejectOnQuitHint => _t(
        'If off, drives stay connected after you quit. ZyDisk picks them up the next time it opens.',
        'Kapalıysa ZyDisk kapansa da sürücüler bağlı kalır ve sonraki açılışta devralınır.',
      );

  String get files => _t('Files', 'Dosyalar');
  String get keepServerClean =>
      _t('Keep ._ and .DS_Store files off the server', '._ ve .DS_Store dosyalarını sunucuya bırakma');
  String get keepServerCleanHint => _t(
        'macOS writes file attributes as ._ files over NFS. ZyDisk deletes them from the server as soon as '
            'they\'re uploaded.',
        'macOS, NFS üzerinde dosya özniteliklerini ._dosya olarak yazar. ZyDisk bunları '
            'yüklendikleri anda sunucudan siler.',
      );

  String get security => _t('Security', 'Güvenlik');
  String get requireTouchId => _t('Require Touch ID for sensitive actions', 'Hassas işlemlerde Touch ID iste');
  String get requirePassword => _t('Require password for sensitive actions', 'Hassas işlemlerde parola iste');
  String get requireTouchIdHint => _t(
        'Showing a saved password and resetting ZyDisk need Touch ID. If it isn\'t available, you\'re asked for '
            'your Mac password.',
        'Kayıtlı parolayı gösterme ve sıfırlama Touch ID ile onaylanır; Touch ID yoksa Mac parolanız sorulur.',
      );
  String get requirePasswordHint => _t(
        'This Mac doesn\'t have Touch ID, so you\'re asked for your Mac password.',
        'Bu Mac\'te Touch ID yok; onay için Mac parolanız sorulur.',
      );

  String get data => _t('Data', 'Veriler');
  String get importConnections => _t('Import connections', 'Bağlantıları içe aktar');
  String imported(int n) => _t(
        'Imported ${_n(n, 'connection', 'connections')}. Passwords aren\'t in the file, so ZyDisk asks for them '
            'the first time you connect.',
        '$n bağlantı içe aktarıldı. Parolalar dosyada yer almaz; ilk bağlanışta sorulur.',
      );
  String importFailed(Object error) => _t('Couldn\'t import: $error', 'İçe aktarılamadı: $error');
  String get exportConnections => _t('Export connections', 'Bağlantıları dışa aktar');
  String get exportHint => _t('Passwords aren\'t written to the file.', 'Parolalar dosyaya yazılmaz.');
  String get exportFileName => _t('zydisk-connections.json', 'zydisk-baglantilar.json');
  String get exported => _t('Exported without passwords.', 'Dışa aktarıldı (parolalar hariç).');
  String get reset => _t('Reset ZyDisk', "ZyDisk'i sıfırla");
  String get resetHint => _t(
        'Deletes connections, passwords, settings and caches.',
        'Bağlantılar, parolalar, ayarlar ve önbellekler silinir.',
      );
  String get resetMessage => _t(
        'All drives will be ejected. Connections, saved passwords, settings and caches will be deleted, and ZyDisk '
            'will quit. Your files on the server won\'t be affected.',
        'Tüm sürücüler ayrılacak; bağlantılar, kayıtlı parolalar, ayarlar ve önbellekler silinecek ve '
            'uygulama kapanacak. Sunucudaki dosyalarınız etkilenmez.',
      );
  String get resetConfirm => _t('Reset and Quit', 'Sıfırla ve Kapat');
  String resetFailed(Object error) => _t('Couldn\'t reset: $error', 'Sıfırlama başarısız: $error');

  // ---------------------------------------------------------------------------
  // Touch ID penceresi: macOS bu metni "ZyDisk is trying to ..." cümlesinin sonuna ekler
  // ---------------------------------------------------------------------------

  String get authShowPassword => _t('show the saved password', 'kayıtlı parolayı göstermek');
  String get authReset => _t('delete all ZyDisk data', 'tüm ZyDisk verilerini silmek');
  String get authChangeSecurity => _t('change the security setting', 'güvenlik ayarını değiştirmek');
  String get authUsePassword => _t('Use Password…', 'Parola Kullan…');

  // ---------------------------------------------------------------------------
  // İlk açılış kurulumu
  // ---------------------------------------------------------------------------

  String get setupTitle => _t('Setting Up ZyDisk', 'Sistem Gereksinimleri Yükleniyor');
  String get setupStarting => _t('Starting…', 'Başlatılıyor…');
  String get setupCheckingMac => _t('Checking your Mac…', 'Sistem mimarisi kontrol ediliyor…');
  String get setupDownloading => _t('Downloading rclone…', 'rclone indiriliyor…');
  String get setupUnpacking => _t('Unpacking files…', 'Dosyalar çıkartılıyor…');
  String get setupPermissions => _t('Setting permissions…', 'İzinler ayarlanıyor…');
  String get setupDone => _t('Setup complete.', 'Kurulum tamamlandı.');
  String get setupRcloneMissing =>
      _t('rclone wasn\'t found in the downloaded zip file.', 'İndirilen zip dosyasında rclone bulunamadı.');
  String setupFailed(Object error) => _t('Something went wrong:\n$error', 'Hata oluştu:\n$error');
  String get setupRetrying => _t('Trying again…', 'Yeniden deneniyor…');
  String get tryAgain => _t('Try Again', 'Tekrar Dene');

  // ---------------------------------------------------------------------------
  // Bağlama ve ayırma: durum ve hata mesajları
  // ---------------------------------------------------------------------------

  String get connecting => _t('Connecting…', 'Bağlanıyor…');
  String get reconnecting => _t('Reconnecting…', 'Yeniden bağlanıyor…');
  String get ejecting => _t('Ejecting…', 'Ayrılıyor…');
  String get deleting => _t('Deleting…', 'Siliniyor…');
  String finishingUploads(int n) => _t(
        'Finishing ${_n(n, 'upload', 'uploads')} in the background.',
        '$n dosyanın yüklemesi arka planda tamamlanıyor.',
      );

  String get unknownError => _t('unknown error', 'bilinmeyen hata');
  String get needsPassword => _t('A password is required to connect.', 'Bağlanmak için parola gerekli.');
  String get connectFailed => _t('Couldn\'t connect', 'Bağlama başarısız');
  String connectFailedWith(String error) => '$connectFailed: $error';
  String reconnectFailed(String? error) => _t(
        'Couldn\'t reconnect: ${error ?? unknownError}',
        'Yeniden bağlanılamadı: ${error ?? unknownError}',
      );
  String deleteFailed(String? error) =>
      _t('Couldn\'t delete: ${error ?? unknownError}', 'Silinemedi: ${error ?? unknownError}');
  String alreadyConnected(String mountPoint) => _t('$mountPoint is already connected.', '$mountPoint zaten bağlı.');
  String nameUsedByVolume(String name) => _t(
        'There is already another volume named "$name". Give the connection a different name.',
        '"$name" adında başka bir birim zaten var. Bağlantıya farklı bir ad verin.',
      );
  String get authFailed => _t(
        'Authentication failed. Check the username and password.',
        'Kimlik doğrulama başarısız. Kullanıcı adı/parolayı kontrol edin.',
      );
  String serverUnreachable(String error) => _t('Couldn\'t reach the server: $error', 'Sunucuya ulaşılamadı: $error');
  String get serverConnectFailed => _t('Couldn\'t connect to the server.', 'Sunucuya bağlanılamadı.');
  String get serverTimedOut =>
      _t('The server didn\'t respond within 30 seconds.', 'Sunucu 30 saniye içinde yanıt vermedi.');
  String testFailed(int exitCode) => _t('Connection failed ($exitCode)', 'Bağlantı başarısız ($exitCode)');
  String folderNotFound(String error) => _t('Remote folder not found: $error', 'Uzak klasör bulunamadı: $error');
  String rcloneStartFailed(Object error) => _t('Couldn\'t start rclone: $error', 'rclone başlatılamadı: $error');
  String get rcloneQuit => _t('rclone quit unexpectedly.', 'rclone beklenmedik şekilde kapandı.');
  String get rcloneTimedOut =>
      _t('The rclone NFS server didn\'t start in time.', 'rclone NFS sunucusu zamanında başlamadı.');
  String keychainSaveFailed(int code) => _t(
        'The password couldn\'t be saved to your keychain ($code)',
        'Parola anahtar zincirine kaydedilemedi ($code)',
      );
  String get needsMacOS13 => _t('macOS 13 or later is required.', 'macOS 13 veya üzeri gerekli.');

  // ---------------------------------------------------------------------------
  // Arka plan servisinden gelen mesajlar
  // ---------------------------------------------------------------------------

  String get helperNotInstalled => _t(
        'The background helper couldn\'t be installed. Try again in Settings > Background Helper.',
        'Arka plan servisi kurulamadı. Ayarlar > Arka Plan Servisi bölümünden yeniden deneyin.',
      );
  String get helperUnavailable => _t('The background helper isn\'t available.', 'Arka plan servisi kullanılamıyor.');
  String get helperNoResponse => _t('The background helper didn\'t respond.', 'Arka plan servisi yanıt vermedi.');

  /// Servis (ZyDiskDaemon/main.swift) mesajlarını Türkçe gönderir. Kurulu servisi yalnız metin için güncellemek
  /// yeniden yönetici onayı isteyebileceğinden İngilizcesi burada verilir; tanınmayan metin olduğu gibi gösterilir.
  String helperMessage(String raw) {
    if (_tr) return raw;
    for (final (pattern, english) in _helperMessages) {
      final m = pattern.firstMatch(raw);
      if (m != null) return english.replaceFirst('{}', m.groupCount > 0 ? m.group(1)! : '');
    }
    return raw;
  }

  static final _helperMessages = [
    (RegExp(r'^Geçersiz bağlama noktası: (.+)$'), 'Invalid mount point: {}'),
    (RegExp(r'^Geçersiz port: (.+)$'), 'Invalid port: {}'),
    (RegExp(r'^(.+) zaten bağlı\.$'), '{} is already connected.'),
    (RegExp(r'^(.+) başka bir birim tarafından kullanılıyor\.$'), '{} is being used by another volume.'),
    (RegExp(r'^(.+) bir klasör değil\.$'), '{} isn\'t a folder.'),
    (
      RegExp(r'^(.+) klasörü boş değil; aynı adda başka bir birim olabilir\.$'),
      '{} isn\'t empty. There may be another volume with the same name.'
    ),
    (RegExp(r'^Bağlama klasörü oluşturulamadı: (.+)$', dotAll: true), 'Couldn\'t create the mount folder: {}'),
    (RegExp(r'^mount_nfs başarısız \((.+)\)$'), 'mount_nfs failed ({})'),
    (RegExp(r'^(.+) ZyDisk tarafından bağlanmamış; ayrılmadı\.$'), '{} wasn\'t connected by ZyDisk, so it wasn\'t ejected.'),
    (RegExp(r'^Birim meşgul; açık dosyaları kapatıp tekrar deneyin\.$'), 'The drive is in use. Close any open files and try again.'),
    (RegExp(r'^Komut zaman aşımına uğradı: (.+)$', dotAll: true), 'The command timed out: {}'),
  ];
}

class StringsDelegate extends LocalizationsDelegate<Strings> {
  const StringsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<Strings> load(Locale locale) => SynchronousFuture(Strings.of(locale.languageCode));

  @override
  bool shouldReload(StringsDelegate old) => false;
}

extension StringsContext on BuildContext {
  /// Bu widget'ın dili; dil değişince widget yeniden çizilir.
  Strings get l10n => Localizations.of<Strings>(this, Strings)!;
}
