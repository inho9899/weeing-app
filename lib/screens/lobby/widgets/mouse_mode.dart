import 'dart:async';
import 'package:flutter/material.dart';

import 'package:weeing_app/screens/lobby/services/remote_input.dart';

/// 마우스 트랙패드 모드 위젯
/// Google Chrome Remote Desktop 스타일:
/// - 핀치 줌: 핀치 중심점 기준 확대/축소
/// - 팬: 확대 상태에서 화면 이동 (경계 제한)
/// - 더블탭: 확대/축소 토글
/// - 길게 누른 채 이동: 좌클릭 드래그, 길게 눌렀다 떼기·두 손가락 탭: 우클릭
/// - 확대 안 한 상태에서 두 손가락 위아래: 휠
class MouseMode extends StatefulWidget {
  /// 대상 머신 IP
  final String ip;

  /// 입력 전송 경로. 데이터 채널이 열려 있으면 그쪽으로, 아니면 HTTP 로 나간다.
  final RemoteInput input;
  final Function(double) onScaleChanged;
  final Function(Offset) onOffsetChanged;
  final double initialScale;
  final Offset initialOffset;

  /// 스트림 뷰 사이즈 (경계 계산용)
  final Size? streamViewSize;

  const MouseMode({
    super.key,
    required this.input,
    required this.ip,
    required this.onScaleChanged,
    required this.onOffsetChanged,
    this.initialScale = 1.0,
    this.initialOffset = Offset.zero,
    this.streamViewSize,
  });

  @override
  State<MouseMode> createState() => _MouseModeState();
}

class _MouseModeState extends State<MouseMode> {
  // 마우스 이동용 누적값
  double _accumDx = 0;
  double _accumDy = 0;
  static const double _pointerScale = 4.0;

  // 확대/이동 상태
  double _currentScale = 1.0;
  Offset _currentOffset = Offset.zero;

  // 제스처 시작 시 저장
  double _startScale = 1.0;
  Offset _startOffset = Offset.zero;
  Offset _startFocalPoint = Offset.zero;

  // 핀치 줌 중인지 여부
  bool _isPinching = false;

  // ── 크롬 원격 데스크톱식 손동작 (건의 #152) ──
  // 길게 누른 채 움직이면 좌클릭 드래그, 안 움직이고 떼면 우클릭
  bool _dragging = false;
  Future<bool>? _dragDown;
  Offset _lastDragPos = Offset.zero;
  // 손가락이 조금 떨린 걸 드래그로 보지 않게 이만큼(논리 px) 움직여야 드래그로 본다
  static const double _dragSlop = 6.0;

  // 두 손가락 동작: 확대 안 한 상태에선 위아래로 쓸면 휠, 벌리기·오므리기는 확대.
  // 한 번 정해지면 손 뗄 때까지 안 바꾼다 — 쓸다가 손가락 간격이 조금 변해도 확대로 튀지 않게
  String? _twoFingerMode; // null(아직 모름) | 'wheel' | 'zoom'
  double _wheelAccum = 0;
  // 이만큼(논리 px) 쓸면 휠 1칸
  static const double _wheelStep = 25.0;

  // 두 손가락 탭 = 우클릭: 손가락 수·시간은 Listener 로 직접 센다 (탭 인식기는 첫 손가락만 본다)
  int _pointers = 0;
  int _maxPointers = 0;
  DateTime _touchStart = DateTime.now();
  bool _twoFingerMoved = false;

  // 상대 이동은 RemoteInput 이 누적해서 125Hz 로 한 번씩 내보낸다.
  // 제스처 콜백마다 요청을 던지면 드래그 1초에 60~120건이 나가고, 그 하나하나가
  // 새 TLS 핸드셰이크였다.
  void _sendMouseMove(int dx, int dy) {
    widget.input.moveBy(dx, dy);
  }

  void _sendMouseClick(String button) {
    // 클릭 직전에 밀린 이동을 먼저 내보내는 건 RemoteInput.click 이 처리한다.
    unawaited(widget.input.click(button));
  }

  void _onLongPressStart(LongPressStartDetails details) {
    _dragging = false;
    _dragDown = null;
    _accumDx = 0;
    _accumDy = 0;
  }

  void _onLongPressMove(LongPressMoveUpdateDetails details) {
    if (!_dragging) {
      if (details.offsetFromOrigin.distance < _dragSlop) return;
      // 움직이기 시작한 때 누른다. 누름이 가는 동안의 이동은 RemoteInput 이 쥐고 있다가 누른 뒤 보낸다
      _dragging = true;
      _lastDragPos = details.localPosition;
      _dragDown = widget.input.mouseDown('left');
      return;
    }
    final delta = details.localPosition - _lastDragPos;
    _lastDragPos = details.localPosition;
    _accumDx += delta.dx * _pointerScale;
    _accumDy += delta.dy * _pointerScale;
    final dxInt = _accumDx.round();
    final dyInt = _accumDy.round();
    if (dxInt == 0 && dyInt == 0) return;
    _accumDx -= dxInt;
    _accumDy -= dyInt;
    _sendMouseMove(dxInt, dyInt);
  }

  Future<void> _onLongPressEnd(LongPressEndDetails details) async {
    if (!_dragging) {
      // 길게 눌렀다 안 움직이고 뗌 = 우클릭 (예전 길게 누르기와 같음)
      _sendMouseClick('right');
      return;
    }
    await _finishDrag();
  }

  Future<void> _finishDrag() async {
    final down = _dragDown;
    _dragging = false;
    _dragDown = null;
    if (down == null) return;
    // 누름이 끝난 뒤에 떼야 순서가 안 뒤집힌다
    if (await down) {
      await widget.input.mouseUp('left');
    } else {
      // 운영 PC 의 inputHandler 에 아직 /mouse/down 이 없음 → 예전처럼 우클릭
      _sendMouseClick('right');
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_pointers == 0) {
      _maxPointers = 0;
      _touchStart = DateTime.now();
      _twoFingerMoved = false;
    }
    _pointers++;
    if (_pointers > _maxPointers) _maxPointers = _pointers;
  }

  void _onPointerUp(PointerEvent event) {
    if (_pointers > 0) _pointers--;
    if (_pointers != 0) return;
    final quick = DateTime.now().difference(_touchStart) < const Duration(milliseconds: 300);
    if (event is PointerUpEvent && _maxPointers == 2 && quick && !_twoFingerMoved) {
      _sendMouseClick('right');
    }
  }

  /// 두 손가락: 확대 안 한 상태면 쓸기(휠)인지 벌리기(확대)인지 먼저 가르고, 확대 상태면 예전처럼 확대·이동
  void _handleTwoFinger(ScaleUpdateDetails details) {
    _twoFingerMoved = true;
    if (_twoFingerMode == null) {
      if (_currentScale > 1.01 || (details.scale - 1).abs() > 0.08) {
        _twoFingerMode = 'zoom';
      } else if ((details.focalPoint - _startFocalPoint).dy.abs() > 12) {
        _twoFingerMode = 'wheel';
        _wheelAccum = 0;
      } else {
        return;
      }
    }
    if (_twoFingerMode == 'zoom') {
      _isPinching = true;
      _handlePinchZoom(details);
      return;
    }
    // 크롬 원격 데스크톱처럼 손가락을 올리면 아래 내용이 올라온다 (= 휠 아래로, 음수)
    _wheelAccum += details.focalPointDelta.dy;
    final notches = (_wheelAccum / _wheelStep).truncate();
    if (notches == 0) return;
    _wheelAccum -= notches * _wheelStep;
    widget.input.wheelBy(notches);
  }

  @override
  void initState() {
    super.initState();
    _currentScale = widget.initialScale;
    _currentOffset = widget.initialOffset;
  }

  @override
  void dispose() {
    // 드래그 중에 화면이 닫히면 버튼이 눌린 채 남지 않게 뗀다
    if (_dragging) unawaited(_finishDrag());
    super.dispose();
  }

  @override
  void didUpdateWidget(MouseMode oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 외부에서 scale/offset이 변경된 경우 동기화
    if (oldWidget.initialScale != widget.initialScale) {
      _currentScale = widget.initialScale;
    }
    if (oldWidget.initialOffset != widget.initialOffset) {
      _currentOffset = widget.initialOffset;
    }
  }

  /// 오프셋 경계 제한 (화면이 스트림 밖으로 나가지 않도록)
  Offset _clampOffset(Offset offset, double scale) {
    if (scale <= 1.0) return Offset.zero;
    
    // 스트림 뷰 사이즈 (없으면 기본값 사용)
    final viewSize = widget.streamViewSize ?? const Size(400, 225);
    
    // 확대된 상태에서 이동 가능한 최대 범위 계산
    final maxOffsetX = (viewSize.width * (scale - 1)) / 2;
    final maxOffsetY = (viewSize.height * (scale - 1)) / 2;
    
    return Offset(
      offset.dx.clamp(-maxOffsetX, maxOffsetX),
      offset.dy.clamp(-maxOffsetY, maxOffsetY),
    );
  }

  /// 핀치 줌 처리 (focal point 기준)
  void _handlePinchZoom(ScaleUpdateDetails details) {
    // 새 스케일 계산
    final newScale = (_startScale * details.scale).clamp(1.0, 5.0);
    
    if (newScale == _currentScale) {
      // 스케일 변화 없으면 팬만 처리
      final panDelta = details.focalPoint - _startFocalPoint;
      final newOffset = _clampOffset(_startOffset + panDelta, newScale);
      
      if (newOffset != _currentOffset) {
        _currentOffset = newOffset;
        widget.onOffsetChanged(_currentOffset);
      }
      return;
    }
    
    // focal point 기준 줌 계산
    // 줌 중심점을 기준으로 오프셋 조정
    final focalPointDelta = details.focalPoint - _startFocalPoint;
    final scaleChange = newScale / _startScale;
    
    // 현재 focal point의 스트림 좌표 계산
    final focalInStream = (details.focalPoint - _startOffset) / _startScale;
    
    // 새 오프셋: focal point가 같은 스트림 좌표를 가리키도록
    var newOffset = details.focalPoint - focalInStream * newScale;
    
    // 시작 오프셋과의 차이로 변환
    newOffset = Offset(
      newOffset.dx - (details.focalPoint.dx - details.focalPoint.dx / scaleChange),
      newOffset.dy - (details.focalPoint.dy - details.focalPoint.dy / scaleChange),
    );
    
    // 더 단순한 방식: 시작 오프셋 + 팬 델타 + 스케일 변화에 따른 조정
    final scaledOffset = _startOffset * scaleChange + focalPointDelta;
    newOffset = _clampOffset(scaledOffset, newScale);
    
    _currentScale = newScale;
    _currentOffset = newOffset;
    
    widget.onScaleChanged(_currentScale);
    widget.onOffsetChanged(_currentOffset);
  }

  /// 더블탭 줌 토글
  void _handleDoubleTapZoom() {
    if (_currentScale > 1.5) {
      // 축소 (원래 크기로)
      _currentScale = 1.0;
      _currentOffset = Offset.zero;
    } else {
      // 확대 (2배)
      _currentScale = 2.0;
      _currentOffset = Offset.zero;
    }
    
    widget.onScaleChanged(_currentScale);
    widget.onOffsetChanged(_currentOffset);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: [
          Expanded(
            child: Listener(
              onPointerDown: _onPointerDown,
              onPointerUp: _onPointerUp,
              onPointerCancel: _onPointerUp,
              child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                // 두 손가락 탭이면 우클릭은 Listener 가 보낸다 — 첫 손가락 탭으로 좌클릭이 같이 나가지 않게
                if (!_isPinching && _maxPointers < 2) {
                  _sendMouseClick('left');
                }
              },
              onDoubleTap: () {
                // 더블탭: 줌 토글 또는 더블클릭
                // 현재 확대 상태면 줌 토글, 아니면 더블클릭
                if (_currentScale > 1.1) {
                  _handleDoubleTapZoom();
                } else {
                  _sendMouseClick('left');
                  _sendMouseClick('left');
                }
              },
              onLongPressStart: _onLongPressStart,
              onLongPressMoveUpdate: _onLongPressMove,
              onLongPressEnd: (details) => unawaited(_onLongPressEnd(details)),
              onScaleStart: (details) {
                _accumDx = 0;
                _accumDy = 0;
                _startScale = _currentScale;
                _startOffset = _currentOffset;
                _startFocalPoint = details.focalPoint;
                _isPinching = false;
                _twoFingerMode = null;
              },
              onScaleUpdate: (details) {
                if (details.pointerCount == 1 && _twoFingerMode == null) {
                  // 한 손가락: 마우스 이동
                  _accumDx += details.focalPointDelta.dx * _pointerScale;
                  _accumDy += details.focalPointDelta.dy * _pointerScale;

                  int dxInt = _accumDx.round();
                  int dyInt = _accumDy.round();

                  if (dxInt == 0 && dyInt == 0) return;

                  _accumDx -= dxInt;
                  _accumDy -= dyInt;

                  _sendMouseMove(dxInt, dyInt);
                } else if (details.pointerCount >= 2) {
                  // 두 손가락: 휠 또는 핀치 줌 & 팬
                  _handleTwoFinger(details);
                }
              },
              onScaleEnd: (details) {
                _isPinching = false;
                _twoFingerMode = null;
              },
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Text(
                      'Trackpad mode',
                      style: TextStyle(
                        color: Colors.black45,
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '탭=좌클릭 | 더블탭=더블클릭\n'
                      '길게 누른 채 이동=드래그 | 길게 눌렀다 떼기=우클릭\n'
                      '두 손가락 탭=우클릭 | 두 손가락 위아래=휠\n'
                      '벌리기=확대 (확대 시 두 손가락=화면 이동, 더블탭=원래 크기)',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.black26,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    // 현재 줌 레벨 표시
                    if (_currentScale > 1.01)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.blue.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '${(_currentScale * 100).round()}%',
                          style: const TextStyle(
                            color: Colors.blue,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            ),
          ),
        ],
      ),
    );
  }
}
