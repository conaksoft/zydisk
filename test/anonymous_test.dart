import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:raidrive_macos/l10n/strings.dart';
import 'package:raidrive_macos/models/remote_config.dart';
import 'package:raidrive_macos/services/config_builder.dart';
import 'package:raidrive_macos/services/mounter.dart';

void main() {
  setUp(() => currentStrings = Strings.turkish);

  final hasRclone = File(Mounter.rcloneBin).existsSync();

  RemoteConfig anon(RemoteType type, {int port = 21}) => RemoteConfig(
        id: '42',
        name: 'anon',
        host: '127.0.0.1',
        port: port,
        user: '',
        type: type,
        authMethod: AuthMethod.anonymous,
      );

  test('anonim bağlantı parola istemez', () {
    expect(anon(RemoteType.ftp).needsSecret, isFalse);
    expect(anon(RemoteType.ftp).endpointLabel, 'anonim@127.0.0.1:21');
    expect(
      RemoteConfig(id: '1', name: 'x', host: 'h', port: 21, user: 'u', type: RemoteType.ftp).needsSecret,
      isTrue,
    );
  });

  test('S3 anonim: erişim anahtarları gönderilmez', () async {
    final env = await ConfigBuilder.buildEnvironment(anon(RemoteType.s3, port: 443), null);
    expect(env.keys.where((k) => k.contains('ACCESS_KEY')), isEmpty);
    expect(env['RCLONE_CONFIG_ZD42_TYPE'], 's3');
  });

  test('FTP anonim: "anonymous" kullanıcısıyla gerçek sunucuya bağlanır', () async {
    final root = await Directory.systemTemp.createTemp('zd-anon-ftp');
    await File('${root.path}/merhaba.txt').writeAsString('hi');
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();

    // rclone serve ftp, --user/--pass verilmezse yalnızca anonim girişi kabul eder.
    final server = await Process.start(Mounter.rcloneBin, ['serve', 'ftp', root.path, '--addr', '127.0.0.1:$port']);
    try {
      for (var i = 0; i < 50; i++) {
        try {
          (await Socket.connect('127.0.0.1', port)).destroy();
          break;
        } catch (_) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }
      final err = await Mounter.testConnection(anon(RemoteType.ftp, port: port), null);
      expect(err, isNull);
    } finally {
      server.kill();
      await root.delete(recursive: true);
    }
  }, skip: hasRclone ? false : 'rclone yüklü değil');
}
