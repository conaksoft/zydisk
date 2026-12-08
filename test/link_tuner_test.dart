import 'package:flutter_test/flutter_test.dart';
import 'package:raidrive_macos/services/link_tuner.dart';
import 'package:raidrive_macos/services/mounter.dart';

void main() {
  group('eşzamanlılık bütçesi', () {
    test('bir bağlantı kontrol kanalına ayrılır', () {
      // 2 bağlantı taşıyan sunucu: 1 kontrol + 1 veri.
      expect(LinkProfile.budgetFor(2), (transfers: 1, checkers: 1));
      expect(LinkProfile.budgetFor(4), (transfers: 2, checkers: 1));
      expect(LinkProfile.budgetFor(5), (transfers: 2, checkers: 2));
    });

    test('tek bağlantılı sunucuda taban değerler', () {
      expect(LinkProfile.budgetFor(1), (transfers: 1, checkers: 1));
    });

    test('üst sınır kapatılır', () {
      final wide = LinkProfile.budgetFor(40);
      expect(wide.transfers, lessThanOrEqualTo(4));
      expect(wide.checkers, lessThanOrEqualTo(3));
    });
  });

  group('NFS seçenekleri', () {
    test('p95 ölçülmemişse 60 sn varsayılır (eski sabit 5 sn değil)', () {
      final p = LinkProfile.safeDefault();
      expect(p.nfsTimeoDs, 600);
      expect(p.nfsRetrans, 3);
    });

    test('timeo ölçülen p95 ile büyür, 60–120 sn arasına sıkışır', () {
      // Taban 60 sn: macOS'un "sunucu yanıt vermiyor" kararını geciktirir, böylece
      // watchdog tıkanmayı görüp rclone'u yeniden başlatacak zamanı bulur.
      final fast = LinkProfile.safeDefault()..p95Ms = 200;
      expect(fast.nfsTimeoDs, 600);

      final slow = LinkProfile.safeDefault()..p95Ms = 40000;
      expect(slow.nfsTimeoDs, 1200); // tavan 120 sn

      final mid = LinkProfile.safeDefault()..p95Ms = 20000;
      expect(mid.nfsTimeoDs, 800); // 20 sn * 4 = 80 sn
    });

    test('contimeout RTT ile ölçeklenir', () {
      expect((LinkProfile.safeDefault()..rttMs = 50).contimeoutSeconds, 10);
      expect((LinkProfile.safeDefault()..rttMs = 2000).contimeoutSeconds, 16);
      expect((LinkProfile.safeDefault()..rttMs = 9000).contimeoutSeconds, 30);
    });
  });

  group('okuma bütçesi', () {
    test('tek okumanın en kötü süresi NFS timeo altında kalır', () {
      // Asıl hata buydu: timeout 5m + 20 deneme ile bir okuma dakikalarca askıda kalıyor,
      // macOS ~60 sn sonra sunucuyu ölü sayıp birimi düşürüyordu.
      for (final p95 in [0.0, 200.0, 2500.0, 3400.0, 12000.0, 40000.0]) {
        final p = LinkProfile.safeDefault()..p95Ms = p95;
        expect(p.worstCaseReadSeconds, lessThan(p.nfsTimeoDs / 10),
            reason: 'p95=$p95 için okuma bütçesi timeo\'yu aşıyor');
      }
    });

    test('deneme sayısı makul aralıkta', () {
      final p = LinkProfile.safeDefault()..p95Ms = 2500;
      expect(p.lowLevelRetries, inInclusiveRange(1, 3));
      expect(p.timeoutSeconds, inInclusiveRange(15, 30));
    });
  });

  group('profil kalıcılığı', () {
    test('JSON gidiş-dönüşü değerleri korur', () {
      final p = LinkProfile(
        maxConnections: 3,
        transfers: 2,
        checkers: 1,
        ftpConcurrency: 3,
        rttMs: 199,
        p95Ms: 850,
        serverInfo: '220 Pure-FTPd',
        source: 'olcum',
      );
      final back = LinkProfile.fromJson(p.toJson());
      expect(back.maxConnections, 3);
      expect(back.transfers, 2);
      expect(back.ftpConcurrency, 3);
      expect(back.p95Ms, 850);
      expect(back.serverInfo, '220 Pure-FTPd');
      expect(back.nfsTimeoDs, p.nfsTimeoDs);
    });
  });

  group('gecikme penceresi', () {
    test('p95 en yavaş uçtan okunur', () {
      final w = LatencyWindow(capacity: 20);
      for (var i = 1; i <= 20; i++) {
        w.add(i.toDouble());
      }
      expect(w.p95, 19); // 20 örnekte p95 ≈ 19. örnek
    });

    test('pencere kapasiteyi aşmaz (eski örnekler düşer)', () {
      final w = LatencyWindow(capacity: 5);
      for (var i = 0; i < 50; i++) {
        w.add(1000);
      }
      w.add(5);
      expect(w.length, 5);
    });

    test('boş pencerede sıfır', () {
      expect(LatencyWindow().p95, 0);
    });
  });

  group('zaman aşımı imzası', () {
    test('günlükteki gerçek hata tanınır', () {
      expect(Mounter.looksLikeTimeout('dial tcp 173.212.235.229:39915: connect: operation timed out'), isTrue);
      expect(Mounter.looksLikeTimeout('421 Too many connections'), isTrue);
      expect(Mounter.looksLikeTimeout('connection reset by peer'), isTrue);
    });

    test('ilgisiz hatalar AIMD uyarlamasını tetiklemez', () {
      expect(Mounter.looksLikeTimeout('directory not found'), isFalse);
      expect(Mounter.looksLikeTimeout('permission denied'), isFalse);
    });
  });
}
