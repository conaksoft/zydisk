import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// GitHub'daki son ZyDisk sürümünü sorar.
class UpdateChecker {
  static const releasesUrl = 'https://github.com/conaksoft/zydisk/releases/latest';
  static const _apiUrl = 'https://api.github.com/repos/conaksoft/zydisk/releases/latest';

  /// Son yayınlanan sürüm; ağ hatasında veya yanıt beklenmedikse null.
  static Future<LatestRelease?> fetchLatest() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(_apiUrl));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      req.headers.set(HttpHeaders.userAgentHeader, 'ZyDisk');
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
      final data = json.decode(body);
      if (data is! Map) return null;
      final tag = data['tag_name'];
      final url = data['html_url'];
      if (tag is! String || parseVersion(tag) == null) return null;
      return LatestRelease(
        version: tag.replaceFirst(RegExp(r'^v'), ''),
        url: url is String && url.startsWith('https://github.com/') ? url : releasesUrl,
      );
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// "v1.2.3" / "1.2.3+4" → [1, 2, 3]; çözülemezse null.
  @visibleForTesting
  static List<int>? parseVersion(String v) {
    final m = RegExp(r'^v?(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(v.trim());
    if (m == null) return null;
    return [int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3) ?? '0')];
  }

  /// [latest], [current]'tan yeniyse true.
  static bool isNewer(String latest, String current) {
    final a = parseVersion(latest), b = parseVersion(current);
    if (a == null || b == null) return false;
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }
}

class LatestRelease {
  final String version;
  final String url;
  const LatestRelease({required this.version, required this.url});
}
