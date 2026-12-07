import 'package:weeing_app/gateway/gateway.dart';

/// 빌드 제작 탭(건의 게시판 #33) API — mainAction /lab.
/// 실패하면 서버의 message(예: "위잉(루프)이 돌고 있어 쓸 수 없다")를 그대로 돌려준다.
class LabApiService {
  final String ip;

  LabApiService({required this.ip});

  /// ({ok, resp, message}) — ok 가 false 면 message 에 이유.
  Future<({bool ok, dynamic resp, String message})> _call(String api,
      {String method = 'POST', Map<String, dynamic>? params, int? timeout}) async {
    try {
      final res = await Gateway.call(ip, 'mainAction/lab/$api', method: method, params: params, timeout: timeout);
      if (res.statusCode == 200) return (ok: true, resp: Gateway.unwrap(res), message: '');
      return (ok: false, resp: null, message: Gateway.message(res) ?? 'HTTP ${res.statusCode}');
    } catch (e) {
      return (ok: false, resp: null, message: '연결 실패: $e');
    }
  }

  /// resp = {jobs: [직업], maps: [{map_id, region, level, level_max}]}
  Future<({bool ok, dynamic resp, String message})> options() => _call('options', method: 'GET');

  /// 직업·맵을 골라 키맵을 받는다 (등록 안 된 새 빌드도 된다). 캐릭터로 기억해 둔 값이 없으면 PC 에서 키세팅 창을 열어 읽어서
  /// 오래 걸릴 수 있다. resp = {skills: [{role, name, key}], functions: [이름], jump_key}
  Future<({bool ok, dynamic resp, String message})> load(String job, String mapId, String character) => _call('load',
      params: {'job': job, 'map_id': mapId, if (character.isNotEmpty) 'character': character}, timeout: 90);

  /// resp = {png(base64), found, x, y, busy, last_error, running}
  Future<({bool ok, dynamic resp, String message})> minimap() => _call('minimap', method: 'GET');

  /// resp = 실제로 가는 목표 [x, y] (가장 가까운 발판 위)
  Future<({bool ok, dynamic resp, String message})> goto(double x, double y) =>
      _call('goto', params: {'x': x, 'y': y});

  Future<({bool ok, dynamic resp, String message})> skill(String role) => _call('skill', params: {'role': role});

  Future<({bool ok, dynamic resp, String message})> function(String name) => _call('function', params: {'name': name});

  Future<({bool ok, dynamic resp, String message})> arrow(String direction, int ms) =>
      _call('arrow', params: {'direction': direction, 'ms': ms});

  Future<({bool ok, dynamic resp, String message})> combo(String key1, String key2) =>
      _call('combo', params: {'key1': key1, 'key2': key2});

  Future<({bool ok, dynamic resp, String message})> stopLoop() => _call('stop_loop');
}
