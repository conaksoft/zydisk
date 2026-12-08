import 'package:flutter_test/flutter_test.dart';
import 'package:raidrive_macos/services/update_checker.dart';

void main() {
  test('sürüm çözümleme', () {
    expect(UpdateChecker.parseVersion('v1.2.3'), [1, 2, 3]);
    expect(UpdateChecker.parseVersion('1.1.1+3'), [1, 1, 1]);
    expect(UpdateChecker.parseVersion('2.0'), [2, 0, 0]);
    expect(UpdateChecker.parseVersion('latest'), isNull);
  });

  test('yeni sürüm karşılaştırması', () {
    expect(UpdateChecker.isNewer('1.2.0', '1.1.1'), isTrue);
    expect(UpdateChecker.isNewer('1.1.10', '1.1.9'), isTrue);
    expect(UpdateChecker.isNewer('1.1.0', '1.1.1'), isFalse);
    expect(UpdateChecker.isNewer('1.1.1', '1.1.1'), isFalse);
    expect(UpdateChecker.isNewer('bozuk', '1.1.1'), isFalse);
  });
}
