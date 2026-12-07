import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:weeing_app/gateway/gateway.dart';
import '../lobby/services/lobby_api_service.dart';
import 'services/lab_api_service.dart';

/// 빌드 제작 화면 (건의 게시판 #33). 위잉이 멈춰 있을 때 쓴다 — 돌고 있으면 PC(mainAction /lab)가 거절한다.
/// - 루프만 실행: Start 에 skip=loop_only. 준비·정리·엘보·경험치 사이클·채널 이동 없이 빌드 루프만 돈다
///   (거탐·룬·사망 처리는 남는다). 멈춤은 /lab/stop_loop (마을로 가지 않고 워커만 끈다).
/// - 미니맵: 게임 미니맵을 잘라 온 그림. 그림 픽셀이 곧 미니맵 좌표라 누른 점을 배율로 나눠 보낸다.
///   PC 가 가장 가까운 발판을 찾아 간다. 발판 데이터가 없는 빌드면 PC 가 오류를 준다.
/// - 스킬: 키맵(캐릭터로 기억해 둔 값, 없으면 PC 가 읽음)의 직업 스킬 + 에르다 샤워 + 로프.
/// - skill.py: system 하나만 받는 함수만.
class BuildLabScreen extends StatefulWidget {
  final String ip;

  /// 탭이 보이고 있나 — 안 보일 땐 미니맵을 받지 않는다.
  final bool active;

  const BuildLabScreen({super.key, required this.ip, required this.active});

  @override
  State<BuildLabScreen> createState() => _BuildLabScreenState();
}

class _BuildLabScreenState extends State<BuildLabScreen> {
  late final LabApiService _lab = LabApiService(ip: widget.ip);
  late final LobbyApiService _lobby = LobbyApiService(ip: widget.ip);

  // ===== 고르기 =====
  // 등록 안 된 새 빌드도 만들 수 있게 빌드가 아니라 캐릭터·직업·맵을 고른다. 캐릭터는 키맵 저장값을 찾는 데만 쓴다
  // ('' = 모름 → PC 가 매번 키세팅 창을 읽는다). 직업은 캐릭터에 매핑된 빌드에서 자동으로 고르고 바꿀 수 있다.
  List<String> _characters = [];
  Map<String, String> _characterJob = {};
  List<String> _jobs = [];
  List<({String id, String region, String level, String name})> _maps = [];
  String _character = '';
  String? _job;
  String? _mapId;
  bool _loading = false;
  bool _loadedOnce = false;

  // 루프만 실행은 등록된 빌드만 돌릴 수 있다 — '캐릭터 - 빌드' → (캐릭터, 빌드). 매핑이 없으면 빌드 이름만.
  Map<String, ({String character, String build})> _loopChoices = {};
  String? _loopChoice;

  // ===== 불러온 빌드 =====
  List<({String role, String name, String key})> _skills = [];
  List<String> _functions = [];
  String _jumpKey = '';

  // ===== 미니맵·상태 (폴링) =====
  Timer? _poll;
  bool _polling = false;
  Uint8List? _png;
  Size _pngSize = Size.zero; // 미니맵 그림 크기 (= 미니맵 좌표 범위)
  String? _mapError;
  ({int x, int y})? _myPos;
  ({int x, int y})? _target;
  String _busy = '';
  String _lastError = '';
  bool _running = false;
  bool _loopHere = false; // 이 탭에서 루프만 실행을 눌렀나

  // ===== 입력 =====
  String _arrow = 'right';
  String? _key1;
  String? _key2;
  final _xCtrl = TextEditingController();
  final _yCtrl = TextEditingController();
  final _msCtrl = TextEditingController(text: '300');

  @override
  void initState() {
    super.initState();
    _fetchOptions();
    _poll = Timer.periodic(const Duration(milliseconds: 1500), (_) => _fetchMinimap());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _xCtrl.dispose();
    _yCtrl.dispose();
    _msCtrl.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  Future<void> _fetchOptions() async {
    final macros = await _lobby.fetchMacros();
    final names = macros.map((m) => (m['name'] ?? '').toString().trim()).where((n) => n.isNotEmpty).toSet();
    final mapping = await Gateway.fetchBuildMapping() ?? {};
    final options = await _lab.options();
    var loopChoices = <String, ({String character, String build})>{
      for (final name in names)
        for (final build in mapping[name] ?? const <String>[]) '$name - $build': (character: name, build: build),
    };
    if (loopChoices.isEmpty) {
      final builds = await _lobby.fetchBuildList();
      loopChoices = {for (final b in builds) b: (character: '', build: b)};
    }
    if (!mounted) return;
    if (!options.ok) _toast('직업·맵 목록 실패: ${options.message}');
    final o = (options.resp ?? {}) as Map;
    setState(() {
      _characters = names.toList()..sort();
      _characterJob = {
        for (final name in names)
          if ((mapping[name] ?? const <String>[]).isNotEmpty) name: mapping[name]!.first.split('_').first,
      };
      _jobs = [for (final j in (o['jobs'] ?? const []) as List) j.toString()];
      _maps = [
        for (final m in (o['maps'] ?? const []) as List)
          (
            id: m['map_id'].toString(),
            region: m['region'].toString(),
            name: (m['name'] ?? m['map_id']).toString(),
            level: 'Lv${m['level']}${m['level'] == m['level_max'] ? '' : '~${m['level_max']}'}',
          ),
      ];
      _loopChoices = loopChoices;
    });
  }

  void _pickCharacter(String character) {
    setState(() {
      _character = character;
      final job = _characterJob[character];
      if (job != null && _jobs.contains(job)) _job = job;
    });
  }

  Future<void> _load() async {
    final job = _job, mapId = _mapId;
    if (job == null || mapId == null) return _toast('직업과 맵을 고르세요');
    setState(() {
      _loading = true;
      _skills = [];
      _functions = [];
      _png = null;
      _mapError = null;
      _target = null;
    });
    final r = await _lab.load(job, mapId, _character);
    if (!mounted) return;
    setState(() => _loading = false);
    if (!r.ok) return _toast('불러오기 실패: ${r.message}');
    final resp = r.resp as Map;
    setState(() {
      _loadedOnce = true;
      _skills = [
        for (final s in resp['skills'] as List)
          (role: s['role'].toString(), name: s['name'].toString(), key: s['key'].toString()),
      ];
      _functions = [for (final f in resp['functions'] as List) f.toString()];
      _jumpKey = (resp['jump_key'] ?? '').toString();
      _key1 = _key2 = null;
    });
    _fetchMinimap();
  }

  Future<void> _fetchMinimap() async {
    if (!widget.active || !_loadedOnce || _loading || _polling) return;
    _polling = true;
    final r = await _lab.minimap();
    _polling = false;
    if (!mounted) return;
    if (!r.ok) {
      setState(() => _mapError = r.message);
      return;
    }
    final m = r.resp as Map;
    final png = (m['png'] ?? '').toString();
    final bytes = png.isEmpty ? null : base64Decode(png);
    final image = bytes == null ? null : await decodeImageFromList(bytes);
    if (!mounted) return;
    setState(() {
      _mapError = png.isEmpty ? '미니맵이 안 보입니다' : null;
      if (bytes != null && image != null) {
        _png = bytes;
        _pngSize = Size(image.width.toDouble(), image.height.toDouble());
      }
      _myPos = m['found'] == true ? (x: (m['x'] as num).toInt(), y: (m['y'] as num).toInt()) : null;
      _busy = (m['busy'] ?? '').toString();
      _lastError = (m['last_error'] ?? '').toString();
      _running = m['running'] == true;
      if (!_running) _loopHere = false;
    });
  }

  /// 동작 요청 결과 — 실패면 PC 가 준 이유를 띄운다.
  Future<void> _send(Future<({bool ok, dynamic resp, String message})> call, String what) async {
    final r = await call;
    _toast(r.ok ? '$what 보냄' : r.message);
    _fetchMinimap();
  }

  Future<void> _goto(double x, double y) async {
    final r = await _lab.goto(x, y);
    if (!mounted) return;
    if (!r.ok) return _toast(r.message);
    final dest = r.resp as List;
    setState(() => _target = (x: (dest[0] as num).toInt(), y: (dest[1] as num).toInt()));
    _toast('(${dest[0]}, ${dest[1]}) 로 이동');
  }

  Future<void> _toggleLoop() async {
    final c = _loopChoices[_loopChoice];
    if (c == null) return _toast('루프를 돌릴 빌드를 고르세요');
    if (_loopHere) {
      final r = await _lab.stopLoop();
      _toast(r.ok ? '루프 멈춤' : r.message);
      if (r.ok) setState(() => _loopHere = false);
    } else {
      if (_running) return _toast('위잉이 돌고 있어 쓸 수 없습니다');
      final ok = await _lobby.start(c.build, -1, -1, character: c.character, skip: const ['loop_only']);
      _toast(ok ? '루프 시작 (시작점은 빌드가 찾아감)' : '루프 시작 실패');
      if (ok) setState(() => _loopHere = true);
    }
    _fetchMinimap();
  }

  // ===== 공통 틀 =====
  Widget _section(String title, Widget child, {Widget? trailing}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: const Color(0xFFE6E6E9), borderRadius: BorderRadius.circular(8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            const Spacer(),
            if (trailing != null) Flexible(child: trailing),
          ]),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }

  Widget _button(String label, VoidCallback? onTap, {double? width}) {
    return SizedBox(
      width: width,
      child: ElevatedButton(
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black87,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        child: Text(label, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13)),
      ),
    );
  }

  Widget _numberField(TextEditingController ctrl) {
    return TextField(
      controller: ctrl,
      keyboardType: TextInputType.number,
      textAlign: TextAlign.center,
      decoration: const InputDecoration(isDense: true, filled: true, fillColor: Colors.white, border: OutlineInputBorder()),
    );
  }

  // ===== 캐릭터·직업·맵 + 루프만 실행 =====
  Widget _dropdown<T>(T? value, String hint, List<(T, String)> items, ValueChanged<T?>? onChanged) {
    return DropdownButton<T>(
      value: items.any((e) => e.$1 == value) ? value : null,
      hint: Text(hint, style: const TextStyle(fontSize: 14)),
      isExpanded: true,
      items: [for (final (v, label) in items) DropdownMenuItem(value: v, child: Text(label, style: const TextStyle(fontSize: 14)))],
      onChanged: onChanged,
    );
  }

  // 지역 제목(선택 불가) 아래에 그 지역 맵을 레벨 순으로. 지역 순서는 가장 낮은 레벨 순 — maps.json 이 레벨 순이라 처음 나온 순서 그대로.
  Widget _mapDropdown(ValueChanged<String?>? onChanged) {
    final byRegion = <String, List<({String id, String region, String level, String name})>>{};
    for (final m in _maps) {
      byRegion.putIfAbsent(m.region, () => []).add(m);
    }
    final rows = <({String value, String label, bool header})>[
      for (final e in byRegion.entries) ...[
        (value: '#${e.key}', label: e.key, header: true),
        for (final m in e.value) (value: m.id, label: '${m.level} · ${m.name}', header: false),
      ],
    ];
    final selected = {for (final m in _maps) m.id: '${m.region} · ${m.name} · ${m.level}'};
    return DropdownButton<String>(
      value: selected.containsKey(_mapId) ? _mapId : null,
      hint: Text(_maps.isEmpty ? '맵 목록 받는 중…' : '그란디스 맵', style: const TextStyle(fontSize: 14)),
      isExpanded: true,
      menuMaxHeight: 480,
      items: [
        for (final r in rows)
          r.header
              ? DropdownMenuItem(
                  value: r.value,
                  enabled: false,
                  child: Text(r.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.black54)),
                )
              : DropdownMenuItem(
                  value: r.value,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: Text(r.label, style: const TextStyle(fontSize: 14)),
                  ),
                ),
      ],
      selectedItemBuilder: (context) => [
        for (final r in rows) Text(selected[r.value] ?? r.label, style: const TextStyle(fontSize: 14), overflow: TextOverflow.ellipsis),
      ],
      onChanged: onChanged,
    );
  }

  Widget _buildRunSection() {
    final status = _running ? (_loopHere ? '루프 실행 중' : '위잉 실행 중') : (_busy.isNotEmpty ? '동작 중: $_busy' : '');
    final locked = _loading || _running;
    return _section(
      '빌드',
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: _dropdown<String>(_character, '캐릭터', [('', '캐릭터 모름 (키맵 매번 읽음)'), for (final c in _characters) (c, c)],
                locked ? null : (v) => _pickCharacter(v ?? '')),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 120,
            child: _dropdown<String>(_job, '직업', [for (final j in _jobs) (j, j)], locked ? null : (v) => setState(() => _job = v)),
          ),
        ]),
        Row(children: [
          Expanded(
            child: _mapDropdown(locked ? null : (v) => setState(() => _mapId = v)),
          ),
          const SizedBox(width: 8),
          _button('불러오기', locked ? null : _load),
        ]),
        if (_loading) const Text('키맵 불러오는 중… (저장값이 없으면 PC 에서 키세팅 창을 엽니다)', style: TextStyle(fontSize: 12)),
        if (_lastError.isNotEmpty) Text('마지막 실패: $_lastError', style: const TextStyle(fontSize: 12, color: Colors.redAccent)),
        const Divider(height: 20),
        Row(children: [
          Expanded(
            child: _dropdown<String>(_loopChoice, '루프 돌릴 빌드 (등록된 빌드)', [for (final c in _loopChoices.keys) (c, c)],
                _running ? null : (v) => setState(() => _loopChoice = v)),
          ),
          const SizedBox(width: 8),
          _button(_loopHere ? '멈춤' : '루프만 실행', _loopChoice == null ? null : _toggleLoop),
        ]),
      ]),
      trailing: Text(status, style: TextStyle(fontSize: 12, color: _running ? Colors.deepOrange : Colors.grey[700])),
    );
  }

  // ===== 미니맵 =====
  Widget _minimapSection() {
    final png = _png;
    return _section(
      '미니맵',
      Column(children: [
        if (png != null)
          LayoutBuilder(builder: (context, c) {
            return _MinimapView(
              png: png,
              size: _pngSize,
              width: c.maxWidth,
              me: _myPos,
              target: _target,
              onTap: (x, y) => _goto(x, y),
            );
          })
        else
          Container(
            height: 120,
            alignment: Alignment.center,
            color: const Color(0xFF1E2A38),
            child: Text(
              _mapError ?? '미니맵 받는 중…',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
        if (png != null && _mapError != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(_mapError!, style: const TextStyle(fontSize: 12, color: Colors.redAccent)),
          ),
        const SizedBox(height: 8),
        Row(children: [
          const Text('x'),
          const SizedBox(width: 4),
          SizedBox(width: 56, child: _numberField(_xCtrl)),
          const SizedBox(width: 10),
          const Text('y'),
          const SizedBox(width: 4),
          SizedBox(width: 56, child: _numberField(_yCtrl)),
          const SizedBox(width: 8),
          _button('이동', () {
            final x = double.tryParse(_xCtrl.text), y = double.tryParse(_yCtrl.text);
            if (x == null || y == null) return _toast('좌표를 입력하세요');
            _goto(x, y);
          }),
          const Spacer(),
          Text(_myPos == null ? '현재 ?' : '현재 (${_myPos!.x}, ${_myPos!.y})', style: const TextStyle(fontSize: 13)),
        ]),
      ]),
      trailing: const Text('누르면 가장 가까운 발판으로', style: TextStyle(fontSize: 11, color: Colors.grey)),
    );
  }

  // ===== 스킬 1회 사용 =====
  Widget _skillSection() {
    return _section(
      '스킬 사용',
      _skills.isEmpty
          ? const Text('빌드를 불러오면 나옵니다', style: TextStyle(fontSize: 13))
          : Wrap(spacing: 8, runSpacing: 8, children: [
              for (final s in _skills)
                _button('${s.name}\n(${s.key})', () => _send(_lab.skill(s.role), s.name), width: 104),
            ]),
    );
  }

  // ===== skill.py 함수 1회 실행 =====
  Widget _functionSection() {
    return _section(
      'skill.py 함수',
      _functions.isEmpty
          ? const Text('빌드를 불러오면 나옵니다', style: TextStyle(fontSize: 13))
          : Wrap(spacing: 8, runSpacing: 8, children: [
              for (final f in _functions) _button(f, () => _send(_lab.function(f), f)),
            ]),
    );
  }

  // ===== 방향키 일정 시간 누르기 =====
  Widget _arrowSection() {
    Widget arrow(String dir, IconData icon) {
      final on = _arrow == dir;
      return SizedBox(
        width: 48,
        height: 48,
        child: ElevatedButton(
          onPressed: () => setState(() => _arrow = dir),
          style: ElevatedButton.styleFrom(
            padding: EdgeInsets.zero,
            backgroundColor: on ? Colors.blueGrey : Colors.white,
            foregroundColor: on ? Colors.white : Colors.black87,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          ),
          child: Icon(icon),
        ),
      );
    }

    return _section(
      '방향키 누르기',
      Row(children: [
        Column(children: [
          arrow('up', Icons.arrow_upward),
          const SizedBox(height: 4),
          Row(children: [
            arrow('left', Icons.arrow_back),
            const SizedBox(width: 4),
            arrow('down', Icons.arrow_downward),
            const SizedBox(width: 4),
            arrow('right', Icons.arrow_forward),
          ]),
        ]),
        const SizedBox(width: 16),
        Expanded(
          child: Column(children: [
            Row(children: [
              Expanded(child: _numberField(_msCtrl)),
              const SizedBox(width: 6),
              const Text('ms'),
            ]),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: _button('누르기', () {
                final ms = int.tryParse(_msCtrl.text);
                if (ms == null || ms <= 0) return _toast('시간(ms)을 입력하세요');
                _send(_lab.arrow(_arrow, ms), '$_arrow ${ms}ms');
              }),
            ),
          ]),
        ),
      ]),
    );
  }

  // ===== 2키 동시 입력 =====
  /// 고를 수 있는 키: 방향키 + 점프 + 스킬. 값은 게임 키 이름, 보이는 건 '이름 (키)'.
  List<({String label, String key})> get _comboKeys => [
        for (final d in const ['left', 'right', 'up', 'down']) (label: d, key: d),
        if (_jumpKey.isNotEmpty) (label: '점프 ($_jumpKey)', key: _jumpKey),
        for (final s in _skills) (label: '${s.name} (${s.key})', key: s.key),
      ];

  Widget _comboSection() {
    final keys = _comboKeys;
    Widget pick(String? value, String hint, ValueChanged<String?> onChanged) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(6)),
          child: DropdownButton<String>(
            value: keys.any((k) => k.key == value) ? value : null,
            hint: Text(hint, style: const TextStyle(fontSize: 13)),
            isExpanded: true,
            underline: const SizedBox(),
            items: [
              for (final k in keys)
                DropdownMenuItem(value: k.key, child: Text(k.label, style: const TextStyle(fontSize: 13))),
            ],
            onChanged: onChanged,
          ),
        ),
      );
    }

    return _section(
      '2키 동시 입력',
      Row(children: [
        pick(_key1, '키1', (v) => setState(() => _key1 = v)),
        const SizedBox(width: 6),
        pick(_key2, '키2', (v) => setState(() => _key2 = v)),
        const SizedBox(width: 6),
        _button('누르기', () {
          if (_key1 == null || _key2 == null) return _toast('두 키를 고르세요');
          _send(_lab.combo(_key1!, _key2!), '$_key1 + $_key2');
        }),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _buildRunSection(),
        if (_loadedOnce) ...[
          _minimapSection(),
          _skillSection(),
          _functionSection(),
          _arrowSection(),
          _comboSection(),
        ],
      ],
    );
  }
}

/// 잘라 온 미니맵 그림을 폭에 맞춰 키운다. 그림 픽셀 = 미니맵 좌표라, 누른 점 ÷ 배율이 그대로 좌표다.
class _MinimapView extends StatelessWidget {
  final Uint8List png;
  final Size size;
  final double width;
  final ({int x, int y})? me;
  final ({int x, int y})? target;
  final void Function(double x, double y) onTap;

  const _MinimapView({required this.png, required this.size, required this.width, required this.me, required this.target, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scale = width / size.width;
    return GestureDetector(
      onTapUp: (d) => onTap(d.localPosition.dx / scale, d.localPosition.dy / scale),
      child: SizedBox(
        width: width,
        height: size.height * scale,
        child: Stack(children: [
          Positioned.fill(
            child: Image.memory(png, fit: BoxFit.fill, filterQuality: FilterQuality.none, gaplessPlayback: true),
          ),
          if (target != null)
            Positioned(
              left: target!.x * scale - 8,
              top: target!.y * scale - 8,
              child: Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.redAccent, width: 2)),
              ),
            ),
        ]),
      ),
    );
  }
}
