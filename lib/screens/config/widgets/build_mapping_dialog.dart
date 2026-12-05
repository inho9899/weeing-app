import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:weeing_app/gateway/gateway.dart';

import '../models/device_info.dart';

// ── 공통 팔레트 (config 화면과 통일) ──
const Color _kBg = Color(0xFFF3F3F5);
const Color _kAccent = Color(0xFF3B82F6);
const Color _kBorder = Color(0xFFE4E4EA);
const Color _kMuted = Color(0xFF8A8A8E);
const Color _kText = Color(0xFF1A1A1C);
const Color _kGreen = Color(0xFF16A34A);
const Color _kFill = Color(0xFFF6F6F8);

class BuildMappingDialog extends StatefulWidget {
  final List<DeviceInfo> devices;
  final Map<String, List<String>> initialMappings;

  const BuildMappingDialog({
    super.key,
    required this.devices,
    required this.initialMappings,
  });

  @override
  State<BuildMappingDialog> createState() => _BuildMappingDialogState();
}

class _BuildMappingDialogState extends State<BuildMappingDialog> {
  bool _isLoading = true;
  String? _errorText;
  final Map<String, List<_MacroOption>> _accountsByDevice = {};
  final Map<String, List<String>> _buildsByDevice = {};
  // 계정(캐릭터명) → 고른 빌드들. 사냥터마다 빌드가 따로라 여럿 고를 수 있고, 고른 순서를 지킨다
  final Map<String, List<String>> _selectedBuildsByAccount = {};

  @override
  void initState() {
    super.initState();
    _loadOptions();
  }

  Future<void> _loadOptions() async {
    try {
      // 빌드 목록은 기기마다 따로 받는다 — PC 마다 업데이트 시점이 달라 띄워져 있는 빌드가 다를 수 있다
      // (한 기기 목록을 전 기기에 쓰면, 먼저 응답한 기기가 옛 버전일 때 새 빌드가 안 보였다)
      final results = await Future.wait(
        widget.devices.map((device) async {
          final fetched = await Future.wait([
            _fetchAccounts(device.ip),
            _fetchBuilds(device.ip),
          ]);
          return MapEntry(device.ip, fetched);
        }),
      );

      if (!mounted) return;

      for (final entry in results) {
        _accountsByDevice[entry.key] = entry.value[0] as List<_MacroOption>;
        _buildsByDevice[entry.key] = entry.value[1] as List<String>;
      }

      _applyInitialSelections();

      setState(() {
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = e.toString();
        _isLoading = false;
      });
    }
  }

  void _applyInitialSelections() {
    // 저장된 빌드 중 이 기기 빌드 목록에 있는 것만 남긴다
    for (final device in widget.devices) {
      final accounts = _accountsByDevice[device.ip] ?? const <_MacroOption>[];
      final builds = _buildsByDevice[device.ip] ?? const <String>[];

      for (final account in accounts) {
        _selectedBuildsByAccount[account.key] = [
          for (final b in widget.initialMappings[account.key] ?? const <String>[])
            if (builds.contains(b)) b,
        ];
      }
    }
  }

  Future<List<_MacroOption>> _fetchAccounts(String ip) async {
    try {
      final res = await Gateway.call(
        ip,
        'subaction/weeing/macros',
        method: 'GET',
      );
      if (res.statusCode != 200) return [];

      final body = jsonDecode(res.body);
      final dynamic rawAccounts = body is Map
          ? (body['resp'] ?? body['data'])
          : body;

      if (rawAccounts is List) {
        return rawAccounts
            .whereType<Map>()
            .map(
              (item) => _MacroOption.fromJson(Map<String, dynamic>.from(item)),
            )
            .toList();
      }
    } catch (_) {}
    return [];
  }

  Future<List<String>> _fetchBuilds(String ip) async {
    try {
      final res = await Gateway.call(
        ip,
        'mainAction/build/list',
        method: 'GET',
      );
      if (res.statusCode != 200) return [];

      final body = jsonDecode(res.body);
      final dynamic rawBuilds = body is Map
          ? (body['data'] ?? body['resp'])
          : body;

      if (rawBuilds is List) {
        return rawBuilds.map((e) => e.toString()).toList();
      }
    } catch (_) {}
    return [];
  }

  void _resetAll() {
    setState(() {
      for (final builds in _selectedBuildsByAccount.values) {
        builds.clear();
      }
    });
  }

  /// 계정(캐릭터명) → 빌드 목록. 하나도 안 고른 계정은 넣지 않는다
  Map<String, List<String>> _buildResult() {
    final result = <String, List<String>>{};
    for (final device in widget.devices) {
      final accounts = _accountsByDevice[device.ip] ?? const <_MacroOption>[];
      for (final account in accounts) {
        final builds = _selectedBuildsByAccount[account.key] ?? const <String>[];
        if (builds.isNotEmpty) result[account.key] = List<String>.from(builds);
      }
    }
    return result;
  }

  int _mappedCount(List<_MacroOption> accounts) => accounts
      .where((a) => (_selectedBuildsByAccount[a.key] ?? const <String>[]).isNotEmpty)
      .length;

  // =========================================================
  // UI
  // =========================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        title: const Text(
          '빌드 매핑',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: Colors.white,
        foregroundColor: _kText,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
        actions: [
          TextButton.icon(
            onPressed: _isLoading ? null : _resetAll,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('초기화'),
            style: TextButton.styleFrom(foregroundColor: _kMuted),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            _helperBanner(),
            Expanded(child: _content()),
            _bottomBar(),
          ],
        ),
      ),
    );
  }

  Widget _helperBanner() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 2),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: _kAccent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Row(
        children: [
          Icon(Icons.info_outline, size: 18, color: _kAccent),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              '각 기기의 계정에 사용할 빌드를 지정하세요. 사냥터별로 빌드를 여러 개 고를 수 있습니다.',
              style: TextStyle(fontSize: 12.5, color: _kText, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  Widget _content() {
    if (_isLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            SizedBox(height: 14),
            Text(
              '계정·빌드 목록 불러오는 중...',
              style: TextStyle(color: _kMuted, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (_errorText != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline,
                color: Color(0xFFDC2626),
                size: 40,
              ),
              const SizedBox(height: 12),
              Text(
                _errorText!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFDC2626)),
              ),
            ],
          ),
        ),
      );
    }

    if (widget.devices.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.devices_other_outlined, size: 44, color: _kMuted),
            SizedBox(height: 12),
            Text('등록된 원격 기기가 없습니다.', style: TextStyle(color: _kMuted)),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      itemCount: widget.devices.length,
      itemBuilder: (context, index) => _deviceCard(widget.devices[index]),
    );
  }

  Widget _deviceCard(DeviceInfo device) {
    final accounts = _accountsByDevice[device.ip] ?? const <_MacroOption>[];
    final builds = _buildsByDevice[device.ip] ?? const <String>[];
    final mapped = _mappedCount(accounts);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _kBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 헤더
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: _kAccent.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.desktop_windows_outlined,
                    size: 20,
                    color: _kAccent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        device.ip,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: _kText,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '계정 ${accounts.length}개 · 빌드 ${builds.length}개',
                        style: const TextStyle(fontSize: 12, color: _kMuted),
                      ),
                    ],
                  ),
                ),
                if (accounts.isNotEmpty) _countChip(mapped, accounts.length),
              ],
            ),
          ),
          const Divider(height: 1, color: _kBorder),
          // 계정 목록
          if (accounts.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(14, 14, 14, 16),
              child: Text('계정 정보가 없습니다.', style: TextStyle(color: _kMuted)),
            )
          else
            ...List.generate(
              accounts.length,
              (idx) => _accountRow(
                accounts[idx],
                builds,
                isLast: idx == accounts.length - 1,
              ),
            ),
        ],
      ),
    );
  }

  Widget _countChip(int mapped, int total) {
    final done = mapped == total && total > 0;
    final color = done ? _kGreen : _kMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            done ? Icons.check_circle : Icons.remove_circle_outline,
            size: 13,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            '$mapped/$total',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountRow(
    _MacroOption account,
    List<String> builds, {
    required bool isLast,
  }) {
    final selected = _selectedBuildsByAccount.putIfAbsent(account.key, () => <String>[]);
    final isMapped = selected.isNotEmpty;

    return Padding(
      padding: EdgeInsets.fromLTRB(14, 12, 14, isLast ? 14 : 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: isMapped ? _kGreen : const Color(0xFFCFCFD4),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  account.label,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: _kText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildPicker(account, builds, selected),
          if (!isLast)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Divider(height: 1, color: _kBorder),
            ),
        ],
      ),
    );
  }

  /// 고른 빌드는 칩(× 로 뺀다), 그 아래 드롭다운은 아직 안 고른 빌드를 더한다.
  Widget _buildPicker(
    _MacroOption account,
    List<String> builds,
    List<String> selected,
  ) {
    final remaining = builds.where((b) => !selected.contains(b)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (selected.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final b in selected)
                  InputChip(
                    label: Text(b, style: const TextStyle(fontSize: 13, color: _kText)),
                    backgroundColor: _kAccent.withValues(alpha: 0.08),
                    side: const BorderSide(color: _kBorder),
                    deleteIconColor: _kMuted,
                    onDeleted: () => setState(() => selected.remove(b)),
                  ),
              ],
            ),
          ),
        if (remaining.isNotEmpty) _addBuildDropdown(account, remaining, selected),
      ],
    );
  }

  Widget _addBuildDropdown(
    _MacroOption account,
    List<String> remaining,
    List<String> selected,
  ) {
    final items = [
      for (final b in remaining)
        DropdownMenuItem<String>(
          value: b,
          child: Text(b, overflow: TextOverflow.ellipsis),
        ),
    ];

    // 고를 때마다 고른 값이 목록에서 빠지므로, 키를 바꿔 새 상태(빈 값)로 다시 만든다
    return DropdownButtonFormField<String>(
      key: ValueKey('${account.key}|${selected.join('|')}'),
      value: null,
      hint: Text(
        selected.isEmpty ? '빌드 선택' : '빌드 추가',
        style: const TextStyle(color: _kMuted),
      ),
      isExpanded: true,
      icon: const Icon(Icons.expand_more, color: _kMuted),
      style: const TextStyle(fontSize: 14, color: _kText),
      decoration: InputDecoration(
        prefixIcon: const Icon(
          Icons.widgets_outlined,
          size: 18,
          color: _kMuted,
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 40,
          minHeight: 40,
        ),
        filled: true,
        fillColor: _kFill,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 13),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _kBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _kAccent, width: 1.5),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _kBorder),
        ),
      ),
      items: items,
      onChanged: (value) {
        if (value == null) return;
        setState(() => selected.add(value));
      },
    );
  }

  Widget _bottomBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: _kBorder)),
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => Navigator.of(context).pop(),
              style: OutlinedButton.styleFrom(
                foregroundColor: _kMuted,
                side: const BorderSide(color: _kBorder),
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('취소'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: FilledButton(
              onPressed: _isLoading
                  ? null
                  : () => Navigator.of(context).pop(_buildResult()),
              style: FilledButton.styleFrom(
                backgroundColor: _kAccent,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text(
                '저장',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MacroOption {
  final String key;
  final String label;

  const _MacroOption({required this.key, required this.label});

  factory _MacroOption.fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString().trim() ?? '';
    final name = json['name']?.toString().trim() ?? '';
    final label = name.isNotEmpty
        ? (id.isNotEmpty && id != name ? '$name ($id)' : name)
        : (id.isNotEmpty ? id : 'Unknown');
    // 캐릭터명(name) 기준으로 키를 잡는다 — 이제 모든 기기의 빌드 목록이 동일하므로
    // 계정(id) 대신 캐릭터명으로 빌드를 매핑한다.
    final key = name.isNotEmpty ? name : (id.isNotEmpty ? id : label);

    return _MacroOption(key: key, label: label);
  }
}
