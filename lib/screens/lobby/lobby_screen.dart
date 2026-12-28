import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'package:weeing_app/gateway/gateway.dart';
import 'package:weeing_app/utils/run_skips.dart';
import 'widgets/lobby_header.dart';
import 'widgets/lobby_webrtc_view.dart';
import 'widgets/lobby_controls.dart';
import 'widgets/cycle_control.dart';
import 'widgets/start_time_control.dart';
import 'widgets/mouse_mode.dart';
import 'widgets/keyboard_mode.dart';
import 'widgets/run_options_sheet.dart';
import 'widgets/schedule_strip.dart';
import 'package:weeing_app/screens/schedule/models/schedule_plan.dart';
import 'package:weeing_app/screens/schedule/schedule_screen.dart';
import 'package:weeing_app/screens/schedule/services/schedule_api_service.dart';
import 'services/lobby_api_service.dart';
import 'services/remote_input.dart';

class LobbyScreen extends StatefulWidget {
  /// 대상 머신 IP (예: "192.168.0.5")
  final String ip;

  /// 프록시의 기기 ID. 스케줄 저장 키로 쓴다 (없는 구버전 기기는 ip 로 대신한다).
  final String? deviceId;

  const LobbyScreen({
    super.key,
    required this.ip,
    this.deviceId,
  });

  @override
  State<LobbyScreen> createState() => _LobbyScreenState();
}

class _LobbyScreenState extends State<LobbyScreen> with WidgetsBindingObserver {
  // ===== WebRTC =====
  // 세션 = 시그널링 ws 하나 + 그 위에서 맺은 pc. 스트리머는 receiver 를 한 명만
  // 받고 새 receiver 가 join 하면 세션을 넘겨주므로, 이 화면도 세션을 동시에
  // 둘 이상 열면 안 된다. 세션을 열거나 버릴 때마다 _session 을 올리고, 비동기
  // 작업은 await 뒤에 자기 세대가 아직 현재인지 확인해 아니면 손을 뗀다.
  int _session = 0;
  RTCPeerConnection? _pc;
  RTCDataChannel? _inputChannel;
  MediaStream? _remoteStream; // onTrack 에 stream 이 없어 직접 만든 경우만
  late final RemoteInput _input = RemoteInput(ip: widget.ip);
  final RTCVideoRenderer _renderer = RTCVideoRenderer();
  bool _webrtcConnected = false;
  bool _firstFrame = false;
  // 기본이 영상 OFF 라 시작 상태 문구도 "영상 끔" 이다 (안 그러면 "연결 중" 이 떠 있다, 건의 #102)
  String _webrtcStatus = '영상 끔';
  WebSocketChannel? _signalingChannel;
  StreamSubscription? _signalingSubscription;
  // 시그널링 메시지는 이 체인에 이어 붙여 하나씩 처리한다 — offer 를 처리하는
  // 도중에 peer_joined/candidate 처리가 끼어들지 않게.
  Future<void> _signalingQueue = Future.value();
  String? _senderPeerId;
  String? _remoteUfrag; // 지금 pc 에 적용한 offer 의 ice-ufrag
  bool _remoteDescriptionSet = false;
  bool _answerSent = false;
  // 지금 offer 에 대해 받은 스트리머 candidate 전부. offer 적용 전에 온 건
  // 적용 직후 한꺼번에 넣는다. pc 를 같은 offer 로 다시 만들 때도 다시 넣는다.
  final List<RTCIceCandidate> _remoteCandidates = [];
  // answer 보다 먼저 나간 candidate 는 스트리머(libdatachannel)가 버리므로
  // answer 를 보낼 때까지 모아둔다.
  final List<RTCIceCandidate> _pendingLocalCandidates = [];
  Timer? _reconnectTimer;
  Timer? _healthTimer;
  int _retryCount = 0;
  DateTime _lastSignalingAt = DateTime.now();
  DateTime? _connectingSince; // null = 스트리머 재접속 대기 중 (시한 없음)
  DateTime? _connectedAt;
  DateTime? _disconnectedAt;
  // 앱이 백그라운드(paused)인 동안 true. 데이터를 아끼려고 그동안은 세션을 닫아 두고
  // 아무 데서도 새로 열지 않는다 (_connectWebRTC 가 막는다).
  bool _paused = false;
  // 영상 전송 on/off (건의 #102). 웹 화면처럼 기본 OFF — 켜야 송출을 받는다.
  // off 면 세션을 닫고 _paused 처럼 _connectWebRTC 입구에서 새로 여는 걸 막는다
  // (점검기·재접속이 바로 다시 붙는 걸 차단).
  // 키보드·버튼 입력은 HTTP 폴백이라 영상을 꺼도 되고, 트랙패드 탭 이동만 영상 좌표가 없어 못 쓴다.
  bool _streamEnabled = false;

  // ===== API Service =====
  late final LobbyApiService _api;

  // ===== State =====
  int _cycle = 0;
  int _startHour = DateTime.now().hour;
  int _startMinute = DateTime.now().minute;

  List<String> _builds = [];
  String _currentMap = '';
  String? _runningBuildFromStatus;
  // 실행 중인 빌드를 시작할 때 보낸 캐릭터 — 한 빌드를 여러 캐릭터가 쓰면 빌드 이름만으로는 못 가른다 (건의 #43)
  String _runningCharacter = '';
  // Start 버튼 테두리 색 — 1초 폴링에서 mainAction·intrAction 상태로 정한다 (건의 #74)
  LobbyRunState _runState = LobbyRunState.off;
  // 시작 시각을 기다리는 예약의 시각("08:00"). 예약이 없거나 옛 mainAction 이면 null (건의 #88)
  String? _reservedTime;

  // 캐릭터명 : 빌드 목록 매핑 (config 화면에서 저장, cloudflare 가 SoT).
  // 이 기기(macros)에 있는 캐릭터로만 좁혀서 사용한다. 한 캐릭터에 빌드(사냥터)가 여럿일 수 있어
  // 드롭다운 한 줄이 (캐릭터, 빌드) 한 쌍이다 — 값은 '캐릭터 - 빌드' 문자열이고 _choices 가 그 쌍을 든다.
  Map<String, ({String character, String build})> _choices = {};
  Map<String, String> _buildToChoice = {};
  String _currentChoice = '';
  // _fetchCharacterMapping()이 최소 한 번 끝났는지. _fetchBuildList()가 먼저
  // 끝나버리면 매핑이 아직 비어있는 걸 "매핑 없음"으로 오판해 raw 빌드로
  // 기본값을 확정해버리는 문제가 있어서, 매핑 조회가 끝나기 전까진 raw 빌드
  // 폴백을 보류한다.
  bool _characterMappingLoaded = false;

  // 캐릭터명 : 끈 준비·정리 단계 키 목록. 원본은 프록시(RunSkips), 폰에는 캐시만 둔다.
  Map<String, List<String>> _skipByCharacter = {};

  Timer? _pollTimer;      // cycle 폴링 (1초)
  Timer? _timeSyncTimer;  // 시간 동기화 (1분)
  Timer? _scheduleTimer;  // 스케줄 상태 폴링 (5초) — 프록시가 돌리는 스케줄의 지금 단계를 Start 아래 한 줄에 보여준다
  ScheduleStatus? _scheduleStatus;
  bool _initialStatusFetched = false;

  double _streamScale = 1.0;
  Offset _streamOffset = Offset.zero;
  Size _streamViewSize = const Size(400, 225); // 16:9 기본값

  // 스트리머 캡처 영역의 왼쪽 위 (PC 화면 좌표). 영상 좌표에 더해 마우스 위치를 만든다.
  // 영상이 나오면 스트리머 /streamer/info 에서 읽는다 — 지금 기본은 게임 창 제목줄까지 보내는 (0, 0),
  // 예전 스트리머는 제목줄을 뺀 (0, 30)이다 (건의 #3: 앱에서 창 닫기)
  int _captureX = 0;
  int _captureY = 0;

  /// 영상의 가로:세로. 제목줄까지 보내면 16:9 가 아니라(1366x798) 16:9 칸에 꽉 채우면 위아래가 잘린다.
  double get _videoAspect {
    final w = _renderer.value.width, h = _renderer.value.height;
    return w > 0 && h > 0 ? w / h : 16 / 9;
  }

  // ===== Wheel controllers =====
  late FixedExtentScrollController _cycleCtrl;
  late FixedExtentScrollController _hourCtrl;
  late FixedExtentScrollController _minCtrl;

  // ===== 입력 모드 — 아래 버튼을 누를 때마다 노말 → 트랙패드 → 키보드 순서로 바뀐다 (건의 #13) =====
  _InputMode _inputMode = _InputMode.normal;

  String get _hostText => widget.ip;

  /// 드롭다운에 보여줄 목록. 캐릭터 매핑이 있으면 '캐릭터 - 빌드' 목록, 매핑이
  /// 아예 없으면 raw 빌드명 목록을 그대로 보여준다 (매핑 전에도 뭔가 고를 수 있게).
  /// 매핑이 모호해(같은 빌드를 쓰는 쌍이 둘 이상) _currentChoice가
  /// raw 빌드명으로 폴백된 경우, 그 값도 목록에 없으면 DropdownButton이
  /// value-not-in-items로 assert 하므로 없으면 추가해준다.
  List<String> get _characterDropdownItems {
    final items = _choices.isNotEmpty
        ? _choices.keys.toList()
        : List<String>.from(_builds);
    if (_currentChoice.isNotEmpty && !items.contains(_currentChoice)) {
      items.add(_currentChoice);
    }
    return items;
  }

  /// 실행 중도 아니고 선택도 안 됐을 때(currentMap 비어있음) 보여줄 안내 문구.
  /// 매핑 조회가 아직 안 끝났으면 성급히 "등록해주세요"를 띄우지 않고 비워둔다.
  String? get _lobbyHint {
    if (_currentMap.isNotEmpty) return null;
    if (!_characterMappingLoaded) return null;
    return _choices.isNotEmpty ? '빌드를 선택해주세요' : '빌드를 등록해주세요';
  }

  /// 실제 매핑과 맞는 캐릭터명. _currentChoice 는 역매핑이 모호하면 빌드명이 들어가는
  /// 표시용 라벨이라, 그때는 '' — Start 에 캐릭터를 보내지 않고 단계 설정도 열지 않는다.
  String get _selectedCharacter {
    final choice = _choices[_currentChoice];
    return choice != null && choice.build == _currentMap ? choice.character : '';
  }

  List<String> get _currentSkip => _skipByCharacter[_selectedCharacter] ?? const [];

  Future<void> _loadRunSkips() async {
    final skips = await RunSkips.load();
    if (!mounted) return;
    setState(() => _skipByCharacter = skips);
  }

  Future<void> _openRunOptions() {
    final character = _selectedCharacter;
    return showRunOptionsSheet(
      context,
      character: character,
      skip: _currentSkip,
      onChanged: (skip) async {
        setState(() => _skipByCharacter[character] = skip);
        final messenger = ScaffoldMessenger.of(context);
        if (!await RunSkips.save(_skipByCharacter, character)) {
          messenger.showSnackBar(const SnackBar(content: Text('단계 설정을 서버에 저장하지 못했습니다. 네트워크 확인 후 다시 바꿔주세요.')));
        }
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _api = LobbyApiService(ip: widget.ip);

    _cycleCtrl = FixedExtentScrollController();
    _hourCtrl = FixedExtentScrollController(initialItem: _startHour);
    _minCtrl = FixedExtentScrollController(initialItem: _startMinute);

    _renderer.onFirstFrameRendered = _onFirstFrame;
    // 첫 프레임 이벤트를 못 받는 경우 대비 — 영상 크기가 잡혔으면 프레임이 온 것.
    _renderer.onResize = () {
      if (_renderer.value.width > 0) _onFirstFrame();
      if (mounted) setState(() {}); // 영상 비율대로 칸을 다시 잡는다
    };
    _renderer.initialize().then((_) {
      if (mounted) _connectWebRTC();
    });

    WidgetsBinding.instance.addObserver(this);

    _fetchBuildList();
    _fetchCharacterMapping();
    _loadRunSkips();
    _fetchCycleAndBuild();
    _syncTime();

    // cycle 폴링: 1초마다
    _pollTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _fetchCycleAndBuild(),
    );

    // 시간 동기화: 1분마다
    _timeSyncTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _syncTime(),
    );

    // 스케줄 상태: 5초마다
    _fetchScheduleStatus();
    _scheduleTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _fetchScheduleStatus(),
    );
  }

  String get _scheduleKey => widget.deviceId ?? widget.ip;

  Future<void> _fetchScheduleStatus() async {
    final status = await ScheduleApi.fetchStatus(_scheduleKey);
    if (!mounted || status == null) return;
    setState(() => _scheduleStatus = status);
  }

  Future<void> _openSchedule() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ScheduleScreen(ip: widget.ip, deviceKey: _scheduleKey),
      ),
    );
    _fetchScheduleStatus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // 백그라운드(paused)로 가면 영상을 끊는다 — 화면이 안 보이는데 계속 받으면 데이터만 쓴다.
    // inactive(알림창 내리기 등)에서는 끊지 않는다.
    if (state == AppLifecycleState.paused) {
      _pauseWebRTC();
    } else if (state == AppLifecycleState.resumed) {
      _paused = false;
      _resumeWebRTC();
      _syncTime();  // 화면 켤 때 시간 동기화
    }
  }

  /// 앱 복귀 시 WebRTC 복구. 잘 나오고 있는 스트림은 건드리지 않는다.
  ///
  /// 예전엔 복귀할 때마다 무조건 끊고 100ms 뒤 다시 붙었는데, 그 접속이 다른
  /// 경로(백그라운드 동안 밀려 있다 복귀 직후 터지는 재시도 타이머, 렌더러
  /// 초기화 완료)의 접속과 겹쳐 receiver join 이 수백 ms 간격으로 두 번 나갔고,
  /// 스트리머는 그 연속 인계에서 멈췄다.
  void _resumeWebRTC() {
    if (!_streamEnabled) return; // 영상 끈 상태면 복귀해도 안 붙는다 (건의 #102)
    // 렌더러 초기화가 아직이면 끝날 때 initState 가 붙는다. 초기화가 백그라운드 동안
    // 끝났으면 그때 _connectWebRTC 가 막혔으므로 아래에서 붙는다.
    if (_renderer.textureId == null) return;
    if (_webrtcConnected && _firstFrame) return;
    if (_reconnectTimer?.isActive ?? false) {
      // 백오프 대기 중이면 기다리지 말고 지금 붙는다 (세션은 이미 닫혀 있다).
      debugPrint('WebRTC: resumed while waiting to reconnect, connecting now');
      _connectWebRTC();
      return;
    }
    if (_signalingChannel == null) {
      _connectWebRTC();
      return;
    }
    // 진행 중인 세션은 점검기에 맡긴다. 백그라운드 동안 시한이 지났으면 바로 걸린다.
    _checkWebRTCHealth(_session);
  }

  /// 백그라운드로 갈 때 세션을 닫는다 (스트리머에 leave 를 보낸다). 복귀하면
  /// _resumeWebRTC 가 ws 가 없는 걸 보고 새로 붙는다.
  void _pauseWebRTC() {
    _paused = true;
    _session++; // 닫는 세션의 남은 콜백은 전부 무시된다
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _retryCount = 0; // 복귀 접속은 실패해서 다시 붙는 게 아니다 — 백오프 처음부터
    unawaited(_closeSession());
    debugPrint('WebRTC: app paused, session closed');
  }

  /// 영상 on/off 토글 (건의 #102). off 면 세션을 닫고, 점검기·재접속 타이머가
  /// 바로 다시 붙는 건 _streamEnabled 가 _connectWebRTC 입구에서 막는다
  /// (_closeSession 이 점검기를 끄고, _session++ 로 남은 콜백도 무시된다).
  void _toggleStream() {
    setState(() => _streamEnabled = !_streamEnabled);
    if (_streamEnabled) {
      _retryCount = 0;
      _connectWebRTC();
    } else {
      _session++; // 닫는 세션의 남은 콜백은 전부 무시된다
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _retryCount = 0;
      unawaited(_closeSession());
      _setWebRTCStatus('영상 끔'); // OFF 동안 "재연결 중" 안 뜨게
      debugPrint('WebRTC: stream disabled by user');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session++;
    _reconnectTimer?.cancel();
    unawaited(_closeSession());
    _input.dispose();
    _renderer.dispose();

    _pollTimer?.cancel();
    _timeSyncTimer?.cancel();
    _scheduleTimer?.cancel();
    _cycleCtrl.dispose();
    _hourCtrl.dispose();
    _minCtrl.dispose();
    super.dispose();
  }

  // =========================================================
  // WebRTC Signaling
  // =========================================================

  // 스트리밍 시그널링도 cloudflare 를 경유한다.
  Uri get _webrtcSignalingUri => Gateway.signalingUri(widget.ip);

  bool _isCurrentPc(int gen, RTCPeerConnection pc) =>
      gen == _session && identical(pc, _pc) && mounted;

  void _setWebRTCStatus(String status) {
    if (!mounted) return;
    setState(() => _webrtcStatus = status);
  }

  /// 시그널링 접속 + join. WebRTC 세션을 여는 곳은 여기 하나뿐이다 (initState,
  /// 재접속 타이머, 앱 복귀). 이전 세션(ws + pc + 데이터 채널)을 다 닫고 연다.
  Future<void> _connectWebRTC() async {
    if (_paused) return; // 백그라운드 동안은 열지 않는다 — 복귀하면 _resumeWebRTC 가 연다
    if (!_streamEnabled) return; // 영상 끔 상태면 열지 않는다 (건의 #102)
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final gen = ++_session;
    await _closeSession();
    // 닫는 사이 다른 곳에서 또 불렸으면 나중 호출만 연다.
    if (gen != _session || !mounted) return;

    final now = DateTime.now();
    _lastSignalingAt = now;
    _connectingSince = now;
    _setWebRTCStatus(_retryCount == 0 ? '연결 중' : '재연결 중 ($_retryCount)');

    try {
      final channel = WebSocketChannel.connect(_webrtcSignalingUri);
      _signalingChannel = channel;
      _signalingSubscription = channel.stream.listen(
        (message) => _enqueueSignaling(gen, message),
        onDone: () => _scheduleReconnect(gen, '시그널링 연결 끊김'),
        onError: (e) {
          debugPrint('WebRTC: [$gen] signaling error: $e');
          _scheduleReconnect(gen, '시그널링 오류');
        },
      );

      final peerId = 'receiver_${DateTime.now().millisecondsSinceEpoch}';
      channel.sink.add(jsonEncode({
        'type': 'join',
        'role': 'receiver',
        'roomId': 'default',
        'peerId': peerId,
      }));
      debugPrint('WebRTC: [$gen] Join message sent ($peerId)');
    } catch (e) {
      debugPrint('WebRTC: [$gen] signaling connect failed: $e');
      _scheduleReconnect(gen, '시그널링 접속 실패');
      return;
    }

    _healthTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _checkWebRTCHealth(gen),
    );
  }

  /// 지금 세션(ws + pc)을 닫는다. 필드는 동기적으로 먼저 비우므로 겹쳐 불려도
  /// 같은 걸 두 번 닫지 않는다.
  Future<void> _closeSession() async {
    _healthTimer?.cancel();
    _healthTimer = null;
    final subscription = _signalingSubscription;
    final channel = _signalingChannel;
    _signalingSubscription = null;
    _signalingChannel = null;
    _signalingQueue = Future.value();
    _senderPeerId = null;
    _connectingSince = null;

    unawaited(subscription?.cancel());
    if (channel != null) {
      try {
        // 프록시를 거치면 close 가 서버에 늦게 닿을 수 있어 leave 를 먼저 보낸다.
        channel.sink.add(jsonEncode({'type': 'leave'}));
      } catch (e) {
        debugPrint('WebRTC: leave send failed: $e');
      }
      unawaited(channel.sink.close().catchError((e) {
        debugPrint('WebRTC: signaling close failed: $e');
      }));
    }
    await _closePeer();
  }

  /// pc 와 거기 딸린 것(데이터 채널, 영상, candidate 큐)만 닫는다. ws 는 그대로.
  Future<void> _closePeer() async {
    final pc = _pc;
    final inputChannel = _inputChannel;
    final stream = _remoteStream;
    _pc = null;
    _inputChannel = null;
    _remoteStream = null;
    _remoteUfrag = null;
    _remoteDescriptionSet = false;
    _answerSent = false;
    _remoteCandidates.clear();
    _pendingLocalCandidates.clear();
    _webrtcConnected = false;
    _firstFrame = false;
    _connectedAt = null;
    _disconnectedAt = null;

    _input.detachChannel();
    if (_renderer.srcObject != null) _renderer.srcObject = null;

    try {
      await inputChannel?.close();
    } catch (e) {
      debugPrint('WebRTC: data channel close failed: $e');
    }
    try {
      await stream?.dispose();
    } catch (e) {
      debugPrint('WebRTC: stream dispose failed: $e');
    }
    try {
      await pc?.close();
      await pc?.dispose();
    } catch (e) {
      debugPrint('WebRTC: pc close failed: $e');
    }
  }

  /// 세션을 버리고 백오프(1,2,4,8,10초…) 뒤에 다시 연다. 같은 세션에서 여러 번
  /// 불려도(onError+onDone, 점검기, pc failed) 첫 번째만 유효하다.
  void _scheduleReconnect(int gen, String reason) {
    if (gen != _session || !mounted) return;
    _session++; // 이 세션의 남은 콜백은 전부 무시된다
    unawaited(_closeSession());

    final delay = _retryCount < 4 ? 1 << _retryCount : 10;
    _retryCount++;
    debugPrint('WebRTC: [$gen] $reason -> reconnect #$_retryCount in ${delay}s');
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: delay), () {
      if (mounted) _connectWebRTC();
    });
    _setWebRTCStatus('재연결 중 ($_retryCount)\n$reason');
  }

  /// 세션 점검 (1초마다). 시한을 넘긴 단계가 있으면 끊고 다시 붙는다.
  void _checkWebRTCHealth(int gen) {
    if (gen != _session || !mounted) return;
    final now = DateTime.now();
    bool over(DateTime? since, int seconds) =>
        since != null && now.difference(since).inSeconds >= seconds;

    String? reason;
    if (over(_disconnectedAt, 5)) {
      reason = '연결 끊김';
    } else if (_webrtcConnected && !_firstFrame && over(_connectedAt, 8)) {
      reason = '영상 수신 없음';
    } else if (!_webrtcConnected &&
        _disconnectedAt == null &&
        over(_connectingSince, 15)) {
      reason = '연결 시간 초과';
    } else if (!(_webrtcConnected && _firstFrame) &&
        over(_lastSignalingAt, 65)) {
      // 서버가 20초마다 ping 을 보내므로 이만큼 조용하면 ws 가 죽은 것이다.
      // 영상이 잘 나오는 동안엔 보지 않는다 (ping 이 안 와도 스트림은 멀쩡할 수 있다).
      reason = '시그널링 응답 없음';
    }
    if (reason != null) _scheduleReconnect(gen, reason);
  }

  void _onFirstFrame() {
    if (!mounted || _pc == null || _firstFrame || _renderer.srcObject == null) {
      return;
    }
    debugPrint('WebRTC: first frame rendered');
    _retryCount = 0; // 영상까지 나왔으면 성공 — 백오프 초기화
    setState(() {
      _firstFrame = true;
      _webrtcStatus = '';
    });
    _loadCaptureOrigin();
  }

  Future<void> _loadCaptureOrigin() async {
    final origin = await _api.fetchCaptureOrigin();
    if (!mounted || origin == null) return;
    _captureX = origin.x;
    _captureY = origin.y;
  }

  /// 메시지를 도착 순서대로 하나씩 처리하도록 큐에 넣는다.
  void _enqueueSignaling(int gen, dynamic message) {
    if (gen != _session) return;
    _lastSignalingAt = DateTime.now();
    _signalingQueue =
        _signalingQueue.then((_) => _onSignalingMessage(gen, message));
  }

  /// 예외를 밖으로 내보내지 않는다 — 큐 체인이 끊기면 뒤 메시지가 다 묻힌다.
  Future<void> _onSignalingMessage(int gen, dynamic message) async {
    if (gen != _session) return;
    try {
      final data = jsonDecode(message as String);
      final type = data['type'];

      if (type == 'ping' || type == 'pong') {
        // 서버 keepalive — _lastSignalingAt 갱신만으로 충분하다.
      } else if (type == 'joined') {
        debugPrint('WebRTC: [$gen] joined as ${data['peerId']}');
      } else if (type == 'peer_joined') {
        // 다른 receiver(다른 폰) 입장은 관심 없다 — 스트리머만 본다.
        if (data['role'] != 'sender') return;
        final peerId = data['peerId'] as String?;
        debugPrint('WebRTC: [$gen] Sender joined: $peerId');
        // 스트리머가 offerer 라 여기선 pc 를 만들지 않고 offer 를 기다린다.
        // (offer 가 이 알림보다 먼저 올 수도 있다 — 같은 스트리머면 그대로 둔다.)
        if (_senderPeerId != null && _senderPeerId != peerId) {
          await _closePeer();
          if (gen != _session) return;
        }
        _senderPeerId = peerId;
        if (_pc == null) _connectingSince = DateTime.now();
      } else if (type == 'offer') {
        await _handleOffer(gen, data['fromPeerId'] as String, data['sdp'] as String);
      } else if (type == 'candidate') {
        final from = data['fromPeerId'];
        if (from != _senderPeerId) {
          debugPrint('WebRTC: [$gen] ignoring candidate from $from (sender: $_senderPeerId)');
          return;
        }
        final c = data['candidate'];
        final candidate = RTCIceCandidate(
          c['candidate'],
          c['sdpMid'],
          c['sdpMLineIndex'],
        );
        _remoteCandidates.add(candidate);
        final pc = _pc;
        // offer 적용 전이면 쌓아두고 적용 직후 넣는다 (_applyOffer).
        if (pc != null && _remoteDescriptionSet) {
          await _addRemoteCandidate(pc, candidate);
        }
      } else if (type == 'peer_left') {
        if (data['peerId'] != _senderPeerId) return;
        // 스트리머가 나갔다 — pc 만 버리고, 돌아와서 새 offer 를 줄 때까지
        // 재접속을 두드리지 않고 기다린다. 다만 스트리머가 죽은 채면 서버는
        // receiver 가 새로 join 할 때만 다시 띄우므로, 15초 안에 안 돌아오면
        // 점검기의 연결 시간 초과로 다시 join 한다.
        debugPrint('WebRTC: [$gen] Sender left, waiting for it to rejoin');
        _senderPeerId = null;
        await _closePeer();
        if (gen != _session) return;
        _connectingSince = DateTime.now();
        _setWebRTCStatus('스트리머 재접속 대기 중');
      }
    } catch (e) {
      if (gen != _session) return;
      debugPrint('WebRTC: [$gen] signaling message failed: $e');
      _scheduleReconnect(gen, '협상 실패');
    }
  }

  /// 스트리머 offer 처리.
  ///
  /// 스트리머는 5초 안에 answer 를 못 받으면 같은 offer 를 (ICE ufrag 그대로)
  /// 다시 보내고 candidate 는 다시 보내지 않는다. 그래서 같은 ufrag 의 offer 는
  /// 지금 pc 에 다시 적용(재협상)하고, ufrag 나 보낸 쪽이 다르면 스트리머가 pc 를
  /// 새로 만든 것이므로 우리도 새 pc 로 받는다.
  Future<void> _handleOffer(int gen, String from, String sdp) async {
    final ufrag = RegExp(r'a=ice-ufrag:(\S+)').firstMatch(sdp)?.group(1);
    if (_pc != null && (from != _senderPeerId || ufrag != _remoteUfrag)) {
      debugPrint('WebRTC: [$gen] new offer session, recreating pc');
      await _closePeer();
      if (gen != _session) return;
    }
    _senderPeerId = from;
    _remoteUfrag = ufrag;

    final existing = _pc;
    if (existing != null) {
      debugPrint('WebRTC: [$gen] Re-offer from $from, applying to existing pc');
      try {
        await _applyOffer(gen, existing, sdp);
        return;
      } catch (e) {
        if (gen != _session) return;
        // 지금 pc 상태에선 못 받는다 — 새 pc 로 처음부터 받되, 이 offer 로
        // 받아둔 candidate 는 스트리머가 다시 안 보내므로 옮겨 담는다.
        debugPrint('WebRTC: [$gen] re-offer failed ($e), recreating pc');
        final candidates = List.of(_remoteCandidates);
        await _closePeer();
        if (gen != _session) return;
        _senderPeerId = from;
        _remoteUfrag = ufrag;
        _remoteCandidates.addAll(candidates);
      }
    }

    debugPrint('WebRTC: [$gen] Received offer from $from');
    final pc = await _createPeerConnection(gen);
    if (pc == null) return;
    _connectingSince = DateTime.now();
    await _applyOffer(gen, pc, sdp);
  }

  /// offer 적용 → answer 전송. 처음 적용이면 쌓아둔 candidate 를 넣고,
  /// answer 를 보낸 뒤에야 모아둔 내 candidate 를 보낸다.
  Future<void> _applyOffer(int gen, RTCPeerConnection pc, String sdp) async {
    final firstApply = !_remoteDescriptionSet;
    await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
    if (!_isCurrentPc(gen, pc)) return;
    _remoteDescriptionSet = true;
    if (firstApply) {
      for (final candidate in List.of(_remoteCandidates)) {
        await _addRemoteCandidate(pc, candidate);
        if (!_isCurrentPc(gen, pc)) return;
      }
    }

    final answer = await pc.createAnswer();
    if (!_isCurrentPc(gen, pc)) return;
    await pc.setLocalDescription(answer);
    if (!_isCurrentPc(gen, pc)) return;

    _signalingChannel?.sink.add(jsonEncode({
      'type': 'answer',
      'toPeerId': _senderPeerId,
      'sdp': answer.sdp,
    }));
    debugPrint('WebRTC: [$gen] Answer sent');

    if (!_answerSent) {
      _answerSent = true;
      for (final candidate in _pendingLocalCandidates) {
        _sendLocalCandidate(candidate);
      }
      _pendingLocalCandidates.clear();
    }
  }

  Future<void> _addRemoteCandidate(
      RTCPeerConnection pc, RTCIceCandidate candidate) async {
    try {
      await pc.addCandidate(candidate);
    } catch (e) {
      debugPrint('WebRTC: addCandidate failed (${candidate.candidate}): $e');
    }
  }

  void _sendLocalCandidate(RTCIceCandidate candidate) {
    try {
      _signalingChannel?.sink.add(jsonEncode({
        'type': 'candidate',
        'toPeerId': _senderPeerId,
        'candidate': {
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        },
      }));
    } catch (e) {
      debugPrint('WebRTC: candidate send failed: $e');
    }
  }

  /// pc 를 만든다. 만드는 사이 세션이 바뀌었으면 만든 걸 닫고 null.
  Future<RTCPeerConnection?> _createPeerConnection(int gen) async {
    final pc = await createPeerConnection({
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
        {
          'urls': 'turn:openrelay.metered.ca:80',
          'username': 'openrelayproject',
          'credential': 'openrelayproject',
        },
        {
          'urls': 'turn:openrelay.metered.ca:443',
          'username': 'openrelayproject',
          'credential': 'openrelayproject',
        },
      ],
      'sdpSemantics': 'unified-plan',
    });

    if (gen != _session || _pc != null || !mounted) {
      debugPrint('WebRTC: [$gen] session changed while creating pc, closing it');
      try {
        await pc.close();
        await pc.dispose();
      } catch (e) {
        debugPrint('WebRTC: stale pc close failed: $e');
      }
      return null;
    }
    _pc = pc;

    pc.onIceCandidate = (candidate) {
      if (!identical(pc, _pc) || candidate.candidate == null) return;
      if (!_answerSent) {
        _pendingLocalCandidates.add(candidate);
        return;
      }
      _sendLocalCandidate(candidate);
    };

    pc.onConnectionState = (state) {
      if (!identical(pc, _pc) || !mounted) return;
      debugPrint('WebRTC: Connection state changed: $state');
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _connectedAt ??= DateTime.now();
        _disconnectedAt = null;
        setState(() {
          _webrtcConnected = true;
          if (!_firstFrame) _webrtcStatus = '영상 대기 중';
        });
      } else if (state ==
          RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        // 잠깐 끊겼다 스스로 돌아오기도 하므로 5초는 기다린다 (_checkWebRTCHealth).
        _disconnectedAt ??= DateTime.now();
        setState(() {
          _webrtcConnected = false;
          _webrtcStatus = '연결 불안정 - 복구 대기';
        });
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _scheduleReconnect(gen, '연결 실패');
      }
    };

    pc.onTrack = (event) => _onTrack(gen, pc, event);

    pc.onDataChannel = (channel) {
      if (!identical(pc, _pc)) return;
      // 스트리머가 여는 "input" 채널. 여기로 입력을 보내면 Cloudflare 터널을
      // 지나지 않고 이미 열린 P2P 연결로 곧장 간다.
      _inputChannel = channel;
      if (channel.label == 'input') {
        _input.attachChannel(channel);
      }
    };
    return pc;
  }

  Future<void> _onTrack(
      int gen, RTCPeerConnection pc, RTCTrackEvent event) async {
    debugPrint(
        'WebRTC: onTrack kind=${event.track.kind} streams=${event.streams.length}');
    if (event.track.kind != 'video' || !_isCurrentPc(gen, pc)) return;

    MediaStream? stream = event.streams.isNotEmpty ? event.streams[0] : null;
    if (stream == null) {
      // 스트리머 SDP 에 msid 가 없어 streams 가 비어 온다 — 트랙으로 스트림을 직접 만든다.
      // (트랙을 먼저 넣고 렌더러에 붙여야 한다. 붙인 뒤 넣으면 렌더러가 모른다.)
      try {
        final created = await createLocalMediaStream('local');
        await created.addTrack(event.track);
        if (!_isCurrentPc(gen, pc)) {
          await created.dispose();
          return;
        }
        _remoteStream = created;
        stream = created;
      } catch (e) {
        debugPrint('WebRTC: building stream from track failed: $e');
        if (!_isCurrentPc(gen, pc)) return;
        for (final s in pc.getRemoteStreams()) {
          if (s != null && s.getVideoTracks().isNotEmpty) stream = s;
        }
      }
    }
    if (stream == null) {
      debugPrint('WebRTC: no stream to render for video track');
      return;
    }
    setState(() => _renderer.srcObject = stream);
  }

  // =========================================================
  // API calls
  // =========================================================

  Future<void> _fetchBuildList() async {
    final list = await _api.fetchBuildList();
    if (!mounted) return;
    setState(() {
      _builds = list;
      if (_runningBuildFromStatus != null &&
          _runningBuildFromStatus!.isNotEmpty &&
          _runningBuildFromStatus != 'None' &&
          _builds.contains(_runningBuildFromStatus)) {
        _currentMap = _runningBuildFromStatus!;
      }
      _resolveCurrentCharacter();
    });
  }

  /// 이 기기(macros)의 캐릭터명으로 좁힌 (캐릭터, 빌드) 쌍 목록을 가져온다.
  /// SoT는 cloudflare(scheduler/build_mapping) — config 화면의 빌드 매핑 다이얼로그와 동일한 값.
  Future<void> _fetchCharacterMapping() async {
    final macros = await _api.fetchMacros();
    final localNames = macros
        .map((m) => (m['name'] ?? '').toString().trim())
        .where((n) => n.isNotEmpty)
        .toSet();

    final remoteMapping = await Gateway.fetchBuildMapping() ?? {};

    final choices = <String, ({String character, String build})>{
      for (final name in localNames)
        for (final build in remoteMapping[name] ?? const <String>[])
          '$name - $build': (character: name, build: build),
    };

    // 빌드→쌍 역매핑. 같은 PC의 두 캐릭터가 같은 빌드를 공유하면 빌드명만으로는
    // 어느 쪽이 실행 중인지 알 수 없으므로, 그 빌드는 역매핑에서 아예 제외한다
    // (하나를 임의로 골라 잘못 표시하는 것보다 "모름"으로 두는 게 안전).
    final buildUseCount = <String, int>{};
    for (final choice in choices.values) {
      buildUseCount[choice.build] = (buildUseCount[choice.build] ?? 0) + 1;
    }
    final reverse = <String, String>{
      for (final e in choices.entries)
        if (buildUseCount[e.value.build] == 1) e.value.build: e.key,
    };

    if (!mounted) return;
    setState(() {
      _choices = choices;
      _buildToChoice = reverse;
      _characterMappingLoaded = true;
      _resolveCurrentCharacter();
    });
  }

  /// _currentMap(실제 빌드명, start()에 그대로 쓰이는 값)에서 드롭다운에 표시할
  /// 라벨만 계산한다. 실제 값(_currentMap)은 여기서 절대 바꾸지 않는다 —
  /// 표시용 캐릭터명을 못 찾았다고 다른 빌드로 덮어써버리면 "실행 중" 표시와
  /// 실제 실행 중인 빌드가 어긋나 Start를 눌렀을 때 엉뚱한 빌드가 재시작될 수 있다.
  ///
  /// 자동으로 첫 캐릭터/첫 빌드를 기본 선택하지 않는다 — 실행 중인 빌드가
  /// 없으면 currentMap을 비워두고, _lobbyHint가 "선택해주세요"/"등록해주세요"
  /// 안내를 보여준다 (사용자가 직접 고르기 전엔 아무 것도 확정하지 않음).
  void _resolveCurrentCharacter() {
    if (_currentMap.isEmpty) {
      _currentChoice = '';
      return;
    }

    // 이미 고른 쌍이 지금 빌드면 그대로 둔다 — 같은 빌드를 쓰는 캐릭터가 둘이면
    // 아래 역매핑이 빌드명으로 덮어써, 1초마다 고른 캐릭터가 사라지고 Start 에 캐릭터가 안 실렸다.
    if (_choices[_currentChoice]?.build == _currentMap) return;

    // 지금 도는 빌드면 PC 가 알려준 캐릭터로 고른다 — 두 캐릭터가 같은 빌드를 쓰면 아래 역매핑이 모름이라
    // 빌드 이름이 목록에 한 줄 더 붙었다 (건의 #43)
    final running = '$_runningCharacter - $_currentMap';
    if (_currentMap == _runningBuildFromStatus && _choices.containsKey(running)) {
      _currentChoice = running;
      return;
    }

    // 매핑에 없거나(수동 실행) 같은 빌드를 공유하는 캐릭터가 둘 이상이라 모호하면
    // 캐릭터명 대신 실제 빌드명을 그대로 라벨로 보여준다.
    _currentChoice = _buildToChoice[_currentMap] ?? _currentMap;
  }

  /// cycle(statusChecker) 과 running_build(mainAction) 폴링 (1초마다, 진입 시 1회 포함)
  Future<void> _fetchCycleAndBuild() async {
    // cycle 은 statusChecker/status/get, running_build 는 mainAction/weeing/running_build
    // 상태 조회가 넷이라 차례로 부르면 1초를 넘길 수 있어 한꺼번에 보낸다
    final (parsed, runningBuild, weeingStatus, intrRunning) = await (
      _api.fetchStatus(),
      _api.fetchRunningBuild(),
      _api.fetchWeeingStatus(),
      _api.fetchIntrRunning(),
    ).wait;

    int? expCycle;
    if (parsed != null && parsed.containsKey('exp_cycle')) {
      final raw = (parsed['exp_cycle'] ?? '').trim();
      final n = int.tryParse(raw) ?? double.tryParse(raw)?.round();
      if (n != null) expCycle = n.clamp(0, 99).toInt();
    }

    if (!mounted) return;

    setState(() {
      if (expCycle != null) _cycle = expCycle;
      
      if (runningBuild != null) {
        _runningBuildFromStatus = runningBuild.build;
        _runningCharacter = runningBuild.character;
        if (_builds.contains(runningBuild.build)) {
          _currentMap = runningBuild.build;
        }
      } else {
        _runningBuildFromStatus = null;
        _runningCharacter = '';
      }
      _runState = _runStateOf(weeingStatus, intrRunning, runningBuild != null);
      final reserved = weeingStatus?['reserved_time'];
      _reservedTime = reserved is String ? reserved : null;
      _resolveCurrentCharacter();
    });

    if (!_initialStatusFetched) {
      if (expCycle != null) _cycleCtrl.jumpToItem(_cycle);
      _initialStatusFetched = true;
    }
  }

  /// 시작 대기 > 실행(인터럽트 여부) > 마지막 시작 실패 > 꺼짐 순으로 본다.
  /// /weeing/status 가 없는 옛 mainAction 이면 running_build 유무로만 사냥 중·꺼짐을 가른다.
  static LobbyRunState _runStateOf(
      Map<String, dynamic>? weeing, bool? intrRunning, bool hasRunningBuild) {
    if (weeing == null) {
      return hasRunningBuild ? LobbyRunState.running : LobbyRunState.off;
    }
    if (weeing['starting'] == true) return LobbyRunState.waiting;
    if (weeing['running'] == true) {
      return intrRunning == true ? LobbyRunState.interrupt : LobbyRunState.running;
    }
    final lastError = weeing['last_error'];
    if (lastError is String && lastError.isNotEmpty) return LobbyRunState.failed;
    return LobbyRunState.off;
  }

  /// 시간 동기화 (1분마다) - running thread가 없을 때만 현재 시간으로 업데이트
  void _syncTime() {
    // running thread가 없을 때만 현재 시간으로 업데이트
    if (_runningBuildFromStatus == null) {
      final now = DateTime.now();
      setState(() {
        _startHour = now.hour;
        _startMinute = now.minute;
      });
      
      // 휠 위치도 업데이트
      if (_hourCtrl.hasClients) _hourCtrl.jumpToItem(_startHour);
      if (_minCtrl.hasClients) _minCtrl.jumpToItem(_startMinute);
    }
  }

  Future<void> _handleStart() async {
    if (_currentMap.isEmpty) return;
    // 누른 순간 값을 잡아 둔다 — 응답을 기다리는 사이 1분 동기화·폴링이 바꿀 수 있다
    final label = _currentChoice.isNotEmpty ? _currentChoice : _currentMap;
    final hour = _startHour, minute = _startMinute;
    final now = DateTime.now();
    final when = hour == now.hour && minute == now.minute
        ? '바로 시작'
        : '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')} 예약';
    final messenger = ScaffoldMessenger.of(context);
    final ok = await _api.start(_currentMap, hour, minute,
        character: _selectedCharacter, skip: _currentSkip);
    // 눌러도 먹혔는지 알 수 없어서, 무슨 명령이 갔는지 띄운다 (건의 #74)
    messenger.showSnackBar(SnackBar(
      content: Text(ok ? '시작 전달됨: $label / $when' : '시작 전달 실패: $label'),
    ));
    _fetchCycleAndBuild();
  }

  /// 기다리던 예약을 취소하고, 지금 고른 빌드·시각으로 다시 예약한다 (건의 #88).
  /// 시각 휠은 1분마다 지금 시각으로 돌아가서, 시각을 안 고르고 누르면 바로 시작된다 — 무엇으로 바뀌는지 먼저 보여준다.
  Future<void> _handleChangeReserve() async {
    final messenger = ScaffoldMessenger.of(context);
    if (_currentMap.isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('바꿀 빌드를 먼저 골라주세요')));
      return;
    }
    // 확인 창이 떠 있는 동안 1분 동기화·폴링이 바꿀 수 있어 누른 순간 값을 잡아 둔다
    final build = _currentMap, character = _selectedCharacter, skip = _currentSkip;
    final reserved = _reservedTime ?? '기존';
    final label = _currentChoice.isNotEmpty ? _currentChoice : _currentMap;
    final hour = _startHour, minute = _startMinute;
    final now = DateTime.now();
    // PC 는 '같은 시, 그 분 이후'면 바로 시작한다
    final when = hour == now.hour && minute <= now.minute
        ? '바로 시작'
        : '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')} 예약';
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('예약 변경'),
        content: Text('$reserved 예약을 취소하고 아래로 바꿉니다.\n$label / $when'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('닫기')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('변경')),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final String msg;
    if (!await _api.cancelReserve()) {
      msg = '예약 변경 실패 — 이미 시작됐거나 연결이 안 됩니다';
    } else if (await _api.start(build, hour, minute, character: character, skip: skip)) {
      msg = '예약 변경됨: $label / $when';
    } else {
      msg = '기존 예약은 취소됐지만 새 시작 전달 실패: $label';
    }
    messenger.showSnackBar(SnackBar(content: Text(msg)));
    if (mounted) _fetchCycleAndBuild();
  }

  Future<void> _handleCancelReserve() async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await _api.cancelReserve();
    messenger.showSnackBar(SnackBar(
      content: Text(ok ? '예약 취소됨' : '예약 취소 실패 — 이미 시작됐거나 연결이 안 됩니다'),
    ));
    if (mounted) _fetchCycleAndBuild();
  }

  Future<void> _handlePause() async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await _api.pause();
    messenger.showSnackBar(SnackBar(
      content: Text(ok ? '일시정지 전달됨 — Start 누르면 재개' : '일시정지 전달 실패'),
    ));
    _fetchCycleAndBuild();
  }

  /// 잘못 누르면 사냥이 끝나므로 확인을 받는다. 결과(마을 도착 여부)는 PC 가 디스코드 알림으로 보낸다.
  Future<void> _handleEscape() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('긴급탈출'),
        content: const Text('키를 모두 떼고 마을로 이동한 뒤 사냥을 끝냅니다.\n진행 중인 스케줄도 중단됩니다.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('취소')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('탈출')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final accepted = await _api.escape();
    messenger.showSnackBar(SnackBar(
      content: Text(accepted ? '긴급탈출 시작 — 마을 도착은 알림으로 옵니다' : '긴급탈출 거절됨 (실행 중이 아니거나 거탐 처리 중)'),
    ));
    _fetchCycleAndBuild();
  }

  void _onHourChanged(int newVal) {
    if (newVal == _startHour) return;
    setState(() => _startHour = newVal);
  }

  void _onMinuteChanged(int newVal) {
    if (newVal == _startMinute) return;
    setState(() => _startMinute = newVal);
  }

  // =========================================================
  // 스트리밍 영역 터치 → 마우스 이동
  // =========================================================

  Offset _transformTouchToStreamCoord(
    double touchX,
    double touchY,
    double viewWidth,
    double viewHeight,
  ) {
    final centerX = viewWidth / 2;
    final centerY = viewHeight / 2;

    final streamX =
        (touchX - centerX - _streamOffset.dx) / _streamScale + centerX;
    final streamY =
        (touchY - centerY - _streamOffset.dy) / _streamScale + centerY;

    return Offset(streamX, streamY);
  }

  /// 스트림 좌표(뷰 기준) → 영상 원본 해상도의 절대 픽셀로 환산해 SoT 마우스 호출.
  /// gateway.py mouse_move / mouse_click 은 절대좌표(x,y)를 받으므로 클라이언트에서 변환한다.
  void _sendVideoMouse(
    Offset streamPt,
    double viewWidth,
    double viewHeight, {
    String? clickButton,
  }) {
    final sw = _renderer.value.width;
    final sh = _renderer.value.height;
    if (sw <= 0 || sh <= 0 || viewWidth <= 0 || viewHeight <= 0) return;

    final nx = (streamPt.dx / viewWidth).clamp(0.0, 1.0);
    final ny = (streamPt.dy / viewHeight).clamp(0.0, 1.0);
    final x = (nx * sw).round() + _captureX;
    final y = (ny * sh).round() + _captureY;

    if (clickButton != null) {
      unawaited(_input.click(clickButton, x: x, y: y));
    } else {
      unawaited(_input.moveTo(x, y));
    }
  }

  Widget _buildTouchableStreamView() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewWidth = constraints.maxWidth;
        final viewHeight = viewWidth / _videoAspect;
        
        // 스트림 뷰 사이즈 업데이트 (MouseMode에서 사용)
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_streamViewSize.width != viewWidth || _streamViewSize.height != viewHeight) {
            setState(() {
              _streamViewSize = Size(viewWidth, viewHeight);
            });
          }
        });

        return GestureDetector(
          onTapDown: (details) {
            final transformed = _transformTouchToStreamCoord(
              details.localPosition.dx,
              details.localPosition.dy,
              viewWidth,
              viewHeight,
            );
            _sendVideoMouse(transformed, viewWidth, viewHeight);
          },
          onDoubleTap: () {},
          onLongPressStart: (details) {
            final transformed = _transformTouchToStreamCoord(
              details.localPosition.dx,
              details.localPosition.dy,
              viewWidth,
              viewHeight,
            );
            _sendVideoMouse(transformed, viewWidth, viewHeight,
                clickButton: 'right');
          },
          child: Stack(
            children: [
              LobbyWebRTCView(
                renderer: _renderer,
                aspectRatio: _videoAspect,
                connected: _webrtcConnected && _firstFrame,
                streamEnabled: _streamEnabled,
                status: _webrtcStatus,
                scale: _streamScale,
                offset: _streamOffset,
              ),
              // 트랙패드 예상 포인터(빨간점, 건의 #45)는 실제 도착점과 안 맞아 관리자 요청으로 뺌 (건의 #58)
            ],
          ),
        );
      },
    );
  }

  // =========================================================
  // Info Sheet & Login Dialog
  // =========================================================

  void _showLoginDialog() async {
    final idController = TextEditingController();
    final pwController = TextEditingController();

    List<Map<String, dynamic>> macros = await _api.fetchMacros();

    if (!mounted) return;

    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('로그인'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (macros.isNotEmpty) ...[
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '빠른 선택',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: macros.map((macro) {
                      return ActionChip(
                        label: Text(macro['name'] ?? 'Unknown'),
                        onPressed: () {
                          idController.text = macro['id'] ?? '';
                          pwController.text = macro['pw'] ?? '';
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  const Divider(),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: idController,
                  decoration: const InputDecoration(
                    labelText: 'ID',
                    hintText: '아이디 입력',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: pwController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Password',
                    hintText: '비밀번호 입력',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('취소'),
            ),
            ElevatedButton(
              onPressed: () {
                final id = idController.text.trim();
                final pw = pwController.text.trim();
                if (id.isNotEmpty && pw.isNotEmpty) {
                  Navigator.of(ctx).pop();
                  _api.login(id, pw);
                }
              },
              child: const Text('로그인'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _alignWindowTopLeft() async {
    final error = await _api.alignWindowTopLeft();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(error ?? '활성 창을 좌상단에 정렬했습니다'),
    ));
  }

  void _openInfoSheet() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.info_outline, size: 20),
                      const SizedBox(width: 8),
                      Text(
                        'Info / Tools ($_hostText)',
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.logout),
                    title: const Text('로그아웃'),
                    subtitle: const Text('현재 계정에서 로그아웃'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _api.logout();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.login),
                    title: const Text('로그인'),
                    subtitle: const Text('ID/PW로 로그인'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _showLoginDialog();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.north_west),
                    title: const Text('창 좌상단 정렬'),
                    subtitle: const Text('이 PC의 활성 창을 크기 그대로 왼쪽 위로 이동'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _alignWindowTopLeft();
                    },
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // =========================================================
  // UI
  // =========================================================

  /// 영상 전송 on/off 버튼 (건의 #102). off 면 영상을 끊어 데이터를 아낀다.
  /// 웹 화면처럼 우상단 헤더에 두므로 헤더 높이에 맞춰 작게 만든다.
  Widget _buildStreamToggleButton() {
    return GestureDetector(
      onTap: _toggleStream,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: _streamEnabled ? Colors.deepPurpleAccent : Colors.grey,
          shape: BoxShape.circle,
        ),
        child: Icon(
          _streamEnabled ? Icons.videocam : Icons.videocam_off,
          color: Colors.white,
          size: 22,
        ),
      ),
    );
  }

  Widget _buildToggleButton() {
    return Align(
      alignment: Alignment.centerRight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onTap: () {
              setState(() {
                _inputMode = _InputMode.values[(_inputMode.index + 1) % _InputMode.values.length];
                _streamScale = 1.0;
                _streamOffset = Offset.zero;
              });

              if (_inputMode == _InputMode.normal) {
                _initialStatusFetched = false;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (_cycleCtrl.hasClients) {
                    _cycleCtrl.jumpToItem(_cycle);
                  }
                  if (_hourCtrl.hasClients) {
                    _hourCtrl.jumpToItem(_startHour);
                  }
                  if (_minCtrl.hasClients) {
                    _minCtrl.jumpToItem(_startMinute);
                  }
                });
              }
            },
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: switch (_inputMode) {
                  _InputMode.normal => Colors.pinkAccent,
                  _InputMode.trackpad => Colors.blueAccent,
                  _InputMode.keyboard => Colors.teal,
                },
                shape: BoxShape.circle,
              ),
              child: Icon(
                _inputMode == _InputMode.keyboard ? Icons.keyboard : Icons.error_outline,
                color: Colors.white,
                size: 30,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 기본(대기) 화면 — 콘텐츠가 화면보다 길어질 수 있으니 스크롤 가능하게 둔다.
  Widget _buildNormalLayout() {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LobbyHeader(
            hostText: _hostText,
            onInfoTap: _openInfoSheet,
            trailing: _buildStreamToggleButton(),
          ),
          const SizedBox(height: 8),
          LobbyWebRTCView(
            renderer: _renderer,
            aspectRatio: _videoAspect,
            connected: _webrtcConnected && _firstFrame,
            streamEnabled: _streamEnabled,
            status: _webrtcStatus,
            scale: _streamScale,
            offset: _streamOffset,
          ),
          const SizedBox(height: 16),
          LobbyControls(
            builds: _characterDropdownItems,
            currentMap: _currentChoice,
            hint: _lobbyHint,
            onMapChanged: (v) {
              if (v == null) return;
              setState(() {
                _currentChoice = v;
                // 매핑이 있으면 쌍 → 빌드명 resolve, 없으면
                // 드롭다운 값 자체가 이미 raw 빌드명이다.
                _currentMap = _choices[v]?.build ?? v;
              });
            },
            onOptionsTap: _selectedCharacter.isEmpty ? null : _openRunOptions,
            onStart: _handleStart,
            onPause: _handlePause,
            onEscape: _handleEscape,
            runState: _runState,
            reservedTime: _reservedTime,
            onChangeReserve: _handleChangeReserve,
            onCancelReserve: _handleCancelReserve,
            cycle: CycleControl(
              value: _cycle,
              controller: _cycleCtrl,
              onChanged: (v) {
                setState(() => _cycle = v);
                _api.setCycle(v);
              },
            ),
            startTime: StartTimeControl(
              hour: _startHour,
              minute: _startMinute,
              hourController: _hourCtrl,
              minuteController: _minCtrl,
              onHourChanged: _onHourChanged,
              onMinuteChanged: _onMinuteChanged,
            ),
          ),
          const SizedBox(height: 12),
          ScheduleStrip(status: _scheduleStatus, onTap: _openSchedule),
          const SizedBox(height: 24),
          _buildToggleButton(),
        ],
      ),
    );
  }

  /// 트랙패드 모드 화면 — 화면 전체가 드래그로 마우스를 움직이는 영역이라
  /// 페이지 자체를 스크롤시키면 제스처가 충돌한다. 그래서 스크롤뷰를 쓰지
  /// 않고, 트랙패드 영역(Expanded)이 남은 세로 공간에 딱 맞게 채우도록 해
  /// 화면 크기와 무관하게 항상 한 화면 안에 들어오게 한다.
  Widget _buildTrackpadLayout() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LobbyHeader(
            hostText: _hostText,
            onInfoTap: _openInfoSheet,
            trailing: _buildStreamToggleButton(),
          ),
          const SizedBox(height: 8),
          _buildTouchableStreamView(),
          const SizedBox(height: 16),
          Expanded(
            child: MouseMode(
              ip: widget.ip,
              input: _input,
              initialScale: _streamScale,
              initialOffset: _streamOffset,
              streamViewSize: _streamViewSize,
              onScaleChanged: (s) => setState(() => _streamScale = s),
              onOffsetChanged: (o) => setState(() => _streamOffset = o),
            ),
          ),
          const SizedBox(height: 24),
          _buildToggleButton(),
        ],
      ),
    );
  }

  /// 키보드 모드 화면 — 트랙패드 모드와 같은 배치에 트랙패드 자리만 키보드다.
  /// 영상 터치(탭=마우스 이동, 길게=우클릭)는 그대로라 제목줄의 창 닫기 X 도 누를 수 있다.
  Widget _buildKeyboardLayout() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LobbyHeader(
            hostText: _hostText,
            onInfoTap: _openInfoSheet,
            trailing: _buildStreamToggleButton(),
          ),
          const SizedBox(height: 8),
          _buildTouchableStreamView(),
          const SizedBox(height: 12),
          Expanded(child: KeyboardMode(input: _input)),
          const SizedBox(height: 12),
          _buildToggleButton(),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const bgColor = Color(0xFFF3F3F5);

    return Scaffold(
      backgroundColor: bgColor,
      body: SafeArea(
        // PC 상태 테두리를 화면 전체 가장자리에 두른다 (건의 #74 — Start 버튼에서만 돌면 잘 안 보임)
        child: LobbyRunStateBorder(
          state: _runState,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: switch (_inputMode) {
                _InputMode.normal => _buildNormalLayout(),
                _InputMode.trackpad => _buildTrackpadLayout(),
                _InputMode.keyboard => _buildKeyboardLayout(),
              },
            ),
          ),
        ),
      ),
    );
  }
}

enum _InputMode { normal, trackpad, keyboard }
