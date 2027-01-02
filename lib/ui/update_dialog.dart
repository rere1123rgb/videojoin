import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../engine/release_history.dart';
import '../engine/updater.dart';
import '../state/app_state.dart';
import 'theme.dart';

/// 업데이트 팝업. 켤 때 새 판이 있으면 뜨고, 버전 옆 [업데이트] 버튼으로도 뜬다.
/// [auto] 면 묻지 않고 곧바로 받기를 시작한다(자동 업데이트).
Future<void> showUpdateDialog(
  BuildContext context,
  AppState state, {
  bool auto = false,
  bool atStartup = false,
}) {
  final scale = Dim.of(context).scale;
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => UiScale(
      factor: scale,
      child: _UpdateDialog(state: state, auto: auto, atStartup: atStartup),
    ),
  );
}

class _UpdateDialog extends StatefulWidget {
  final AppState state;
  final bool auto;

  /// 켤 때 뜬 것이면 [이 버전 건너뛰기] 를 보인다.
  final bool atStartup;
  const _UpdateDialog({
    required this.state,
    required this.auto,
    this.atStartup = false,
  });

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  String? _error;
  bool _installing = false;

  AppState get s => widget.state;

  @override
  void initState() {
    super.initState();
    if (widget.auto) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _install());
    }
  }

  Future<void> _install() async {
    if (_installing) return;
    setState(() {
      _installing = true;
      _error = null;
    });
    final err = await s.downloadAndLaunchUpdate();
    if (!mounted) return;
    if (err == null) {
      // 도우미가 이 프로그램이 닫히길 기다린다. 바로 닫는다.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      exit(0);
    }
    setState(() {
      _installing = false;
      _error = err.isEmpty ? null : err;
    });
  }

  Future<void> _recheck() async {
    setState(() => _error = null);
    await s.checkForUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final m = s.updateManifest;
        final available = s.updateAvailable && m != null;
        final progress = s.updateProgress;

        final String title;
        final String body;
        if (s.updateChecking) {
          title = '새 버전을 확인하는 중입니다';
          body = '';
        } else if (available) {
          title = widget.auto ? '새 버전으로 업데이트합니다' : '새 버전이 있습니다';
          body = '${m.date}  ·  ${m.note}';
        } else if (s.updateCheck == UpdateCheck.failed) {
          title = '새 버전을 확인하지 못했습니다';
          body = s.updateFailReason == kCertFailReason
              ? '보안 인증서를 확인하지 못했습니다. 잠시 뒤 [다시 확인]을 눌러 주세요.'
              : '인터넷 연결을 확인한 뒤 [다시 확인]을 눌러 주세요.';
        } else if (s.updateCheck == UpdateCheck.disabled) {
          title = '업데이트를 확인할 수 없는 버전입니다';
          body = '';
        } else {
          title = '지금이 최신 버전입니다';
          body = '';
        }

        final busy = progress != null || _installing;

        return AlertDialog(
          scrollable: true,
          title: Row(
            children: [
              Icon(
                available ? Icons.system_update : Icons.verified_outlined,
                color: available ? AppColors.warning : AppColors.primary,
                size: d.px(30),
              ),
              SizedBox(width: d.px(10)),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: d.px(22),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: d.px(520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (body.isNotEmpty)
                  Text(body, style: TextStyle(fontSize: d.px(17))),
                if (available && m.items.isNotEmpty) ...[
                  SizedBox(height: d.px(6)),
                  _Bullets(items: m.items),
                ],
                if (s.updateChecking) ...[
                  SizedBox(height: d.px(8)),
                  LinearProgressIndicator(minHeight: d.px(6)),
                ],
                if (progress != null) ...[
                  SizedBox(height: d.px(14)),
                  LinearProgressIndicator(value: progress, minHeight: d.px(10)),
                  SizedBox(height: d.px(6)),
                  Text(
                    '새 버전을 다운로드하는 중… ${(progress * 100).toStringAsFixed(0)}%',
                    style: TextStyle(
                      fontSize: d.px(15),
                      color: AppColors.textSub,
                    ),
                  ),
                ] else if (_installing) ...[
                  SizedBox(height: d.px(14)),
                  Text(
                    '프로그램을 닫고 새 버전으로 바꾼 뒤 다시 켭니다.',
                    style: TextStyle(
                      fontSize: d.px(15),
                      color: AppColors.textSub,
                    ),
                  ),
                ],
                if (available && !busy) ...[
                  SizedBox(height: d.px(8)),
                  Text(
                    '[지금 업데이트]를 누르면 프로그램을 닫고 새 버전으로 바꾼 뒤 '
                    '다시 켭니다. 확인 창이 뜨면 [예]를 눌러 주세요.',
                    style: TextStyle(
                      fontSize: d.px(15),
                      color: AppColors.textSub,
                    ),
                  ),
                ],
                if (available && s.queueActive && !busy) ...[
                  SizedBox(height: d.px(10)),
                  Text(
                    '지금 영상을 만드는 중입니다. 다 만든 뒤에 업데이트할 수 있습니다.',
                    style: TextStyle(
                      fontSize: d.px(15),
                      color: AppColors.danger,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (_error != null) ...[
                  SizedBox(height: d.px(10)),
                  Text(
                    _error!,
                    style: TextStyle(
                      fontSize: d.px(15),
                      color: AppColors.danger,
                    ),
                  ),
                ],
                SizedBox(height: d.px(16)),
                const Divider(height: 1),
                SizedBox(height: d.px(6)),
                _Check(
                  label: '업데이트한 뒤 바뀐 내용 보여 주기',
                  note: '새 버전으로 바꾸고 처음 켤 때 무엇이 바뀌었는지 알려 줍니다',
                  value: s.updateShowNotes,
                  onChanged: busy ? null : (v) => s.setUpdateShowNotes(v),
                ),
                _Check(
                  label: '켤 때 업데이트 확인하지 않기',
                  note: '켤 때 인터넷에 접속하지 않습니다. 버전 옆 [업데이트] 버튼을 누를 때만 확인합니다',
                  value: s.updateNoCheck,
                  onChanged: busy ? null : (v) => s.setUpdateNoCheck(v),
                ),
                // 자동 업데이트는 켤 때 확인해야 쓰인다. 체크하지 않기를 켜면 값은
                // 그대로 두고 흐리게만 한다(끄면 원래대로).
                _Check(
                  label: '자동으로 업데이트하기',
                  note: s.updateNoCheck
                      ? '켤 때 확인하지 않으므로 쓰이지 않습니다'
                      : '새 버전이 있으면 묻지 않고 켤 때 바로 업데이트합니다',
                  value: s.updateAuto,
                  onChanged: busy || s.updateNoCheck
                      ? null
                      : (v) => s.setUpdateAuto(v),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: busy ? null : () => _showHistory(context),
                    child: Text(
                      '업데이트 내역 보기',
                      style: TextStyle(fontSize: d.px(14)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (progress != null)
              TextButton(
                onPressed: s.cancelUpdateDownload,
                child: Text('다운로드 취소', style: TextStyle(fontSize: d.px(17))),
              )
            else ...[
              if (!available &&
                  s.updateCheck != UpdateCheck.disabled &&
                  !s.updateChecking)
                TextButton(
                  onPressed: _recheck,
                  child: Text('다시 확인', style: TextStyle(fontSize: d.px(17))),
                ),
              // 켤 때 물은 것이면 이 판은 다시 묻지 않게 할 수 있다(버튼은 노란색 그대로).
              if (available && widget.atStartup && !widget.auto)
                TextButton(
                  onPressed: busy
                      ? null
                      : () {
                          s.skipUpdateVersion(m.version);
                          Navigator.pop(context);
                        },
                  child: Text('이 버전 건너뛰기', style: TextStyle(fontSize: d.px(17))),
                ),
              TextButton(
                onPressed: busy ? null : () => Navigator.pop(context),
                child: Text(
                  available ? '다음에' : '닫기',
                  style: TextStyle(fontSize: d.px(17)),
                ),
              ),
              if (available)
                FilledButton(
                  onPressed: busy || s.queueActive ? null : _install,
                  child: Text(
                    '지금 업데이트',
                    style: TextStyle(
                      fontSize: d.px(17),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ],
        );
      },
    );
  }
}

/// 지난 버전 몇 개에서 바뀐 것을 간단히 보여 주는 창.
Future<void> _showHistory(BuildContext context) {
  final scale = Dim.of(context).scale;
  return showDialog<void>(
    context: context,
    builder: (ctx) => UiScale(
      factor: scale,
      child: Builder(
        builder: (context) {
          final d = Dim.of(context);
          return AlertDialog(
            scrollable: true,
            title: Text(
              '업데이트 내역',
              style: TextStyle(fontSize: d.px(20), fontWeight: FontWeight.w700),
            ),
            content: SizedBox(
              width: d.px(460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, r)
                      in kReleaseHistory.take(kReleaseHistoryShown).indexed) ...[
                    if (i > 0) SizedBox(height: d.px(14)),
                    Text(
                      '${r.date}  ·  ${r.note}',
                      style: TextStyle(
                        fontSize: d.px(15),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (r.items.isNotEmpty) _Bullets(items: r.items, size: 15),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text('닫기', style: TextStyle(fontSize: d.px(17))),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// 업데이트한 뒤 처음 켤 때 바뀐 내용을 보여 주는 창.
/// [restored] 는 업데이트하느라 맡겨 뒀다가 되살린 영상 수.
Future<void> showWhatsNewDialog(
  BuildContext context,
  AppState state,
  WhatsNew wn, {
  int restored = 0,
  String version = '',
}) {
  final scale = Dim.of(context).scale;
  return showDialog<void>(
    context: context,
    builder: (ctx) => UiScale(
      factor: scale,
      child: _WhatsNewDialog(
        state: state,
        wn: wn,
        restored: restored,
        version: version,
      ),
    ),
  );
}

class _WhatsNewDialog extends StatelessWidget {
  final AppState state;
  final WhatsNew wn;
  final int restored;
  final String version;

  const _WhatsNewDialog({
    required this.state,
    required this.wn,
    required this.restored,
    required this.version,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => AlertDialog(
        scrollable: true,
        title: Row(
          children: [
            Icon(Icons.check_circle, color: AppColors.success, size: d.px(30)),
            SizedBox(width: d.px(10)),
            Expanded(
              child: Text(
                version.isEmpty
                    ? '새 버전으로 업데이트했습니다'
                    : '새 버전으로 업데이트했습니다 ($version)',
                style: TextStyle(
                  fontSize: d.px(22),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: d.px(520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (wn.note.isNotEmpty)
                Text(
                  wn.note,
                  style: TextStyle(
                    fontSize: d.px(19),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              if (wn.items.isNotEmpty) ...[
                SizedBox(height: d.px(8)),
                _Bullets(items: wn.items),
              ],
              if (restored > 0) ...[
                SizedBox(height: d.px(12)),
                Text(
                  '하던 목록(영상 $restored개)을 그대로 불러왔습니다.',
                  style: TextStyle(
                    fontSize: d.px(16),
                    color: AppColors.textSub,
                  ),
                ),
              ],
              SizedBox(height: d.px(16)),
              const Divider(height: 1),
              SizedBox(height: d.px(6)),
              _Check(
                label: '업데이트한 뒤 바뀐 내용 보여 주기',
                note: '끄면 다음 업데이트부터 이 창을 띄우지 않습니다',
                value: state.updateShowNotes,
                onChanged: (v) => state.setUpdateShowNotes(v),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              '확인',
              style: TextStyle(fontSize: d.px(17), fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

/// 바뀐 것 목록(• 줄).
class _Bullets extends StatelessWidget {
  final List<String> items;
  final double size;
  const _Bullets({required this.items, this.size = 17});

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final i in items)
          Padding(
            padding: EdgeInsets.only(top: d.px(4)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('•  ', style: TextStyle(fontSize: d.px(size))),
                Expanded(
                  child: Text(i, style: TextStyle(fontSize: d.px(size))),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _Check extends StatelessWidget {
  final String label;
  final String note;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const _Check({
    required this.label,
    required this.note,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    return InkWell(
      onTap: onChanged == null ? null : () => onChanged!(!value),
      borderRadius: BorderRadius.circular(d.px(8)),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: d.px(4)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IgnorePointer(
              child: Checkbox(
                value: value,
                onChanged: onChanged == null ? null : (_) {},
              ),
            ),
            SizedBox(width: d.px(4)),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(top: d.px(10)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: TextStyle(fontSize: d.px(17))),
                    Text(
                      note,
                      style: TextStyle(
                        fontSize: d.px(14),
                        color: AppColors.textSub,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 버전 옆 [업데이트] 버튼. 새 판이 있으면 노란색, 없으면 회색 — 회색도 눌린다.
/// 누르면 한 번 더 확인한 뒤 팝업을 띄운다(바로 설치하지 않는다).
class UpdateButton extends StatelessWidget {
  final AppState state;
  const UpdateButton({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final d = Dim.of(context);
    if (!state.updateEnabled) return const SizedBox.shrink();
    final on = state.updateAvailable;
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final on2 = state.updateAvailable;
        return Tooltip(
          message: on2 ? '새 버전이 있습니다' : '새 버전 확인',
          child: Material(
            color: on2 ? const Color(0xFFFFD54F) : const Color(0xFFE3E7EC),
            borderRadius: BorderRadius.circular(d.px(6)),
            child: InkWell(
              borderRadius: BorderRadius.circular(d.px(6)),
              onTap: () async {
                // 켜 둔 동안 나온 새 판도 찾을 수 있게 누를 때 한 번 더 확인한다.
                unawaited(state.checkForUpdate());
                await showUpdateDialog(context, state);
              },
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: d.px(8),
                  vertical: d.px(3),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      on || on2 ? Icons.system_update : Icons.update,
                      size: d.px(14),
                      color: on2 ? const Color(0xFF5D4300) : AppColors.textSub,
                    ),
                    SizedBox(width: d.px(4)),
                    Text(
                      on2 ? '업데이트 있음' : '업데이트',
                      style: TextStyle(
                        fontSize: d.px(12),
                        fontWeight: on2 ? FontWeight.w700 : FontWeight.w400,
                        color: on2
                            ? const Color(0xFF5D4300)
                            : AppColors.textSub,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
