import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:weeing_app/gateway/gateway.dart';

/// 캐릭터 → 끈 준비·정리 단계. 원본은 프록시(run_skips)이고 폰의 'run_skip' 은 오프라인일 때 보여 줄 캐시다.
/// 로비(Start)와 스케줄(사이클 블록)이 같이 쓴다.
class RunSkips {
  static const _cacheKey = 'run_skip';

  /// 프록시 값을 읽어 캐시에 덮어쓴다. 프록시에 못 붙으면 캐시를 돌려준다.
  static Future<Map<String, List<String>>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final remote = await Gateway.fetchRunSkips();
    if (remote != null) {
      await prefs.setString(_cacheKey, jsonEncode(remote));
      return remote;
    }
    return readCache(prefs);
  }

  static Map<String, List<String>> readCache(SharedPreferences prefs) {
    final raw = prefs.getString(_cacheKey);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return {for (final e in decoded.entries) e.key: List<String>.from(e.value as List)};
    } catch (_) {
      return {}; // 깨진 값이면 모두 켠 상태로 본다
    }
  }

  /// 캐시와 프록시에 같이 쓴다. 프록시 저장이 실패하면 false — 다음 load 때 프록시 값으로 되돌아가므로 알려야 한다.
  static Future<bool> save(Map<String, List<String>> all, String character) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cacheKey, jsonEncode(all));
    return Gateway.saveRunSkip(character, all[character] ?? const []);
  }
}
