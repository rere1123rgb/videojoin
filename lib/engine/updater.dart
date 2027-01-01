import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'ca_bundle.dart';

/// 이 빌드의 판 번호(묶은 시각 yyyyMMddHHmm). 0 이면 개발용 빌드.
/// `build_release.ps1` 이 `--dart-define=VJ_BUILD=...` 로 넣는다.
const int kBuildStamp = int.fromEnvironment('VJ_BUILD');

/// 판 정보 json 주소. 개인 배포판은 드라이브, 공개판은 GitHub.
/// 비어 있으면(개발용 빌드) 확인하지 않는다. 판끼리 섞이지 않게 빌드할 때
/// 정하고, 코드에 기본값을 두지 않는다.
const String kUpdateUrl = String.fromEnvironment('VJ_UPDATE_URL');

/// 받을 파일 하나.
class UpdatePackage {
  final String url;
  final int size;
  final String sha256;

  const UpdatePackage({
    required this.url,
    required this.size,
    required this.sha256,
  });

  static UpdatePackage? fromJson(Object? j) {
    if (j is! Map) return null;
    final url = j['url'];
    final size = j['size'];
    final sha = j['sha256'];
    if (url is! String || size is! int || sha is! String) return null;
    if (url.isEmpty || size <= 0 || sha.length != 64) return null;
    return UpdatePackage(url: url, size: size, sha256: sha.toLowerCase());
  }
}

/// 판 정보.
class UpdateManifest {
  final int version;
  final String date;
  final String note;

  /// 이번 판에서 바뀐 것(짧은 문장 몇 줄). 없을 수 있다.
  final List<String> items;
  final UpdatePackage app;
  final UpdatePackage ffmpeg;

  /// ffmpeg.exe 의 sha256. 설치된 것과 같으면 ffmpeg 묶음은 받지 않는다.
  final String ffmpegId;

  const UpdateManifest({
    required this.version,
    required this.date,
    required this.note,
    this.items = const [],
    required this.app,
    required this.ffmpeg,
    required this.ffmpegId,
  });

  /// 알림 문구는 정해진 것 중 하나만 보인다(다른 글이 오면 첫 문구로).
  /// `tool/pack_update.ps1` 의 문구와 같아야 한다(테스트가 견준다).
  static const notes = [
    '버그를 수정했습니다',
    '비정상 동작을 수정했습니다',
    '표시되는 내용의 오류를 수정했습니다',
    '문구를 수정했습니다',
    '기능을 개선했습니다',
    '새로운 기능을 추가했습니다',
  ];

  /// 바뀐 것은 이만큼까지만 보인다.
  static const maxItems = 10;

  static UpdateManifest? parse(String text) {
    try {
      final j = jsonDecode(text);
      if (j is! Map) return null;
      final v = j['version'];
      final version = v is int ? v : int.tryParse('$v');
      final app = UpdatePackage.fromJson(j['app']);
      final ff = UpdatePackage.fromJson(j['ffmpeg']);
      final ffId = (j['ffmpeg'] is Map) ? (j['ffmpeg'] as Map)['id'] : null;
      if (version == null || version <= 0 || app == null || ff == null) {
        return null;
      }
      if (ffId is! String || ffId.length != 64) return null;
      final note = j['note'];
      final rawItems = j['items'];
      final items = <String>[
        if (rawItems is List)
          for (final i in rawItems)
            if (i is String && i.trim().isNotEmpty) i.trim(),
      ].take(maxItems).toList();
      return UpdateManifest(
        version: version,
        date: (j['date'] as String?) ?? '',
        note: notes.contains(note) ? note as String : notes.first,
        items: items,
        app: app,
        ffmpeg: ff,
        ffmpegId: ffId.toLowerCase(),
      );
    } on Object {
      return null;
    }
  }

  bool isNewerThan(int build) => build > 0 && version > build;
}

/// 업데이트한 뒤 처음 켤 때 보여 주는 바뀐 내용.
class WhatsNew {
  /// 정해진 알림 문구([UpdateManifest.notes] 중 하나).
  final String note;
  final List<String> items;
  const WhatsNew({required this.note, this.items = const []});
}

/// 확인 결과.
enum UpdateCheck { none, available, failed, disabled }

class UpdateCheckResult {
  final UpdateCheck kind;
  final UpdateManifest? manifest;

  /// 확인하지 못한 이유(화면에 짧게 보인다). 알 수 없으면 null.
  final String? reason;
  const UpdateCheckResult(this.kind, [this.manifest, this.reason]);
}

/// 인증서 확인 실패를 사람이 읽을 말로.
const kCertFailReason = '보안 인증서를 확인하지 못했습니다';

/// 업데이트 확인·받기·설치 시작.
class Updater {
  final String url;
  final int build;

  /// 받은 파일과 도우미를 두는 곳(%LOCALAPPDATA%\videojoin\update).
  final Directory workDir;

  /// 설치 폴더(실행 파일이 있는 곳).
  final Directory installDir;

  Updater({
    this.url = kUpdateUrl,
    this.build = kBuildStamp,
    required this.workDir,
    required this.installDir,
    this.stallTimeout = const Duration(seconds: 30),
    SecurityContext Function()? securityContext,
    Future<void> Function(String url)? primeRoots,
  }) : _securityContext = securityContext ?? _bundledContext,
       _primeRoots = primeRoots ?? primeWindowsRoots;

  final SecurityContext Function() _securityContext;
  final Future<void> Function(String url) _primeRoots;

  /// Windows 목록 + 앱에 넣은 Mozilla 목록([kCaBundle]).
  static SecurityContext? _bundled;
  static SecurityContext _bundledContext() {
    final c = _bundled;
    if (c != null) return c;
    final ctx = SecurityContext(withTrustedRoots: true);
    try {
      ctx.setTrustedCertificatesBytes(utf8.encode(kCaBundle));
    } on Object {
      // 못 넣으면 Windows 목록만으로 접속한다(아래에서 한 번 더 시도).
    }
    return _bundled = ctx;
  }

  /// Windows 에 들어 있는 curl.exe 로 [url] 에 한 번 접속한다. curl.exe 는 Windows
  /// 의 접속 방식(schannel)을 써서, 모자란 최상위 인증서를 Windows 가 받아 온다.
  static Future<void> primeWindowsRoots(String url) async {
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final curl = p.join(root, 'System32', 'curl.exe');
    if (!File(curl).existsSync()) return;
    try {
      await Process.run(curl, [
        '-s',
        '-I',
        '--max-time',
        '15',
        url,
      ]).timeout(const Duration(seconds: 20));
    } on Object {
      // 받아 오지 못해도 다시 시도는 한다.
    }
  }

  /// [f] 가 인증서 오류로 실패하면 Windows 가 인증서를 받아 오게 한 뒤 한 번 더.
  Future<T> _certRetry<T>(String url, Future<T> Function() f) async {
    try {
      return await f();
    } on TlsException catch (e) {
      note('인증서 확인 실패: $e → Windows 인증서 받아 오기 후 다시');
      await _primeRoots(url);
      try {
        return await f();
      } on TlsException catch (e2) {
        note('다시 해도 인증서 확인 실패: $e2');
        rethrow;
      }
    }
  }

  /// 받는 중 이만큼 아무것도 안 오면 끊긴 것으로 본다.
  final Duration stallTimeout;

  static Updater forThisApp() {
    final local =
        Platform.environment['LOCALAPPDATA'] ??
        p.join(Platform.environment['USERPROFILE'] ?? '.', 'AppData', 'Local');
    return Updater(
      workDir: Directory(p.join(local, 'videojoin', 'update')),
      installDir: File(Platform.resolvedExecutable).parent,
    );
  }

  bool get enabled => url.isNotEmpty && build > 0;

  /// 업데이트 기록(workDir/update.log). 문제 보고 때 같이 본다.
  void note(String line) {
    try {
      workDir.createSync(recursive: true);
      File(p.join(workDir.path, 'update.log')).writeAsStringSync(
        '${DateTime.now().toIso8601String()} $line\n',
        mode: FileMode.append,
        encoding: utf8,
      );
    } on Object {
      // 기록 실패는 무시한다.
    }
  }

  HttpClient _client() => HttpClient(context: _securityContext())
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'videojoin-updater';

  /// 판 정보를 받아 이 빌드보다 새 판인지 본다. 인터넷이 안 되면 failed.
  Future<UpdateCheckResult> check() async {
    if (!enabled) return const UpdateCheckResult(UpdateCheck.disabled);
    try {
      return await _certRetry(url, _checkOnce);
    } on TlsException {
      return const UpdateCheckResult(UpdateCheck.failed, null, kCertFailReason);
    } on Object catch (e) {
      note('새 버전 확인 실패: $e');
      return const UpdateCheckResult(UpdateCheck.failed);
    }
  }

  Future<UpdateCheckResult> _checkOnce() async {
    final client = _client();
    try {
      // 이름 찾기(DNS)·연결은 connectionTimeout 이 다 잡지 못할 수 있어 따로 끊는다.
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 20));
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return const UpdateCheckResult(UpdateCheck.failed);
      }
      final text = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      final m = UpdateManifest.parse(text);
      if (m == null) return const UpdateCheckResult(UpdateCheck.failed);
      return m.isNewerThan(build)
          ? UpdateCheckResult(UpdateCheck.available, m)
          : UpdateCheckResult(UpdateCheck.none, m);
    } finally {
      client.close(force: true);
    }
  }

  /// 설치된 ffmpeg 가 판 정보와 같으면 ffmpeg 묶음을 받지 않아도 된다.
  Future<bool> needsFfmpeg(UpdateManifest m) async {
    final f = File(p.join(installDir.path, 'ffmpeg.exe'));
    final probe = File(p.join(installDir.path, 'ffprobe.exe'));
    if (!f.existsSync() || !probe.existsSync()) return true;
    final have = await fileSha256(f.path);
    return have != m.ffmpegId;
  }

  /// 받을 바이트 수(진행률 표시용).
  Future<int> downloadSize(UpdateManifest m) async =>
      m.app.size + (await needsFfmpeg(m) ? m.ffmpeg.size : 0);

  /// [pkg] 를 받아 크기·SHA-256 을 확인한다. 맞지 않으면 지우고 예외.
  /// 이미 받아 둔 같은 파일이 있으면 다시 받지 않는다.
  Future<File> download(
    UpdatePackage pkg,
    String name, {
    void Function(int received)? onProgress,
    bool Function()? cancelled,
  }) async {
    workDir.createSync(recursive: true);
    final dest = File(p.join(workDir.path, name));
    if (dest.existsSync() &&
        dest.lengthSync() == pkg.size &&
        await fileSha256(dest.path) == pkg.sha256) {
      onProgress?.call(pkg.size);
      return dest;
    }
    try {
      return await _certRetry(
        pkg.url,
        () => _downloadOnce(pkg, dest, onProgress, cancelled),
      );
    } on TlsException {
      throw UpdateException(kCertFailReason);
    }
  }

  Future<File> _downloadOnce(
    UpdatePackage pkg,
    File dest,
    void Function(int received)? onProgress,
    bool Function()? cancelled,
  ) async {
    final part = File('${dest.path}.part');
    final client = _client();
    // [그만 받기] 를 누르면 데이터가 안 오는 중에도 바로 끊는다.
    var stopped = false;
    final watch = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (cancelled?.call() ?? false) {
        stopped = true;
        client.close(force: true);
      }
    });
    try {
      final req = await client.getUrl(Uri.parse(pkg.url)).timeout(stallTimeout);
      final res = await req.close().timeout(stallTimeout);
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw UpdateException('다운로드 실패(${res.statusCode})');
      }
      final sink = part.openWrite();
      var got = 0;
      try {
        // 받다가 인터넷이 끊겨 데이터가 안 오면 기다리지 않고 실패로 끝낸다.
        await for (final chunk in res.timeout(
          stallTimeout,
          onTimeout: (sink) {
            sink.addError(UpdateException('인터넷 연결이 끊겼습니다'));
            sink.close();
          },
        )) {
          if (cancelled?.call() ?? false) throw const UpdateCancelled();
          sink.add(chunk);
          got += chunk.length;
          if (got > pkg.size) throw UpdateException('파일 크기가 맞지 않습니다');
          onProgress?.call(got);
        }
      } finally {
        await sink.close();
      }
      if (got != pkg.size) throw UpdateException('파일 크기가 맞지 않습니다');
      if (await fileSha256(part.path) != pkg.sha256) {
        throw UpdateException('다운로드한 파일이 손상되었습니다');
      }
      if (dest.existsSync()) dest.deleteSync();
      part.renameSync(dest.path);
      return dest;
    } catch (_) {
      watch.cancel();
      if (part.existsSync()) {
        try {
          part.deleteSync();
        } on Object {
          // 다음에 덮어쓴다.
        }
      }
      if (stopped) throw const UpdateCancelled();
      rethrow;
    } finally {
      watch.cancel();
      client.close(force: true);
    }
  }

  /// 설치 폴더에 그냥 쓸 수 있는지(아니면 관리자 권한이 필요).
  bool installDirWritable() {
    try {
      final probe = File(p.join(installDir.path, '.vj_write_test'));
      probe.writeAsStringSync('x', flush: true);
      probe.deleteSync();
      return true;
    } on Object {
      return false;
    }
  }

  /// 도우미를 띄운다. 도우미는 이 프로그램이 닫히길 기다렸다가 받은 zip 을
  /// 설치 폴더에 풀어 덮어쓰고 프로그램을 다시 켠다. 부른 쪽은 곧바로
  /// 프로그램을 닫아야 한다.
  Future<void> launchInstaller({
    required File appZip,
    File? ffmpegZip,
    // 시험용: 기다릴 프로세스와 다시 켤 실행 파일.
    int? waitPid,
    String? exePath,
    Map<String, String>? environment,
  }) async {
    workDir.createSync(recursive: true);
    final exe = exePath ?? Platform.resolvedExecutable;
    final params = File(p.join(workDir.path, 'install.json'));
    params.writeAsStringSync(
      jsonEncode({
        'pid': waitPid ?? pid,
        'appZip': appZip.path,
        'ffmpegZip': ffmpegZip?.path ?? '',
        'dest': installDir.path,
        'exe': exe,
        'log': p.join(workDir.path, 'install.log'),
      }),
      encoding: utf8,
      flush: true,
    );
    final helper = File(p.join(workDir.path, 'install.ps1'));
    helper.writeAsStringSync(kInstallScript, flush: true);
    final launcher = File(p.join(workDir.path, 'launch.ps1'));
    launcher.writeAsStringSync(kLaunchScript, flush: true);

    await Process.start('powershell.exe', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-WindowStyle',
      'Hidden',
      '-File',
      launcher.path,
      helper.path,
      params.path,
      exe,
      installDirWritable() ? '0' : '1',
    ], environment: environment);
    // detached 로 띄우면(콘솔 없음) PowerShell 도우미가 돌지 않는다.
    // 보통 방식으로 띄워도 이 프로그램이 닫힌 뒤까지 살아 있다
    // (ProcessGuard 는 ffmpeg 처럼 직접 묶은 것만 함께 끝낸다).
  }
}

class UpdateException implements Exception {
  final String message;
  UpdateException(this.message);
  @override
  String toString() => message;
}

class UpdateCancelled implements Exception {
  const UpdateCancelled();
}

/// 파일 SHA-256(소문자 16진). 큰 파일(ffmpeg 138MB)이라 다른 isolate 에서 잰다.
Future<String> fileSha256(String path) => Isolate.run(() async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
});

/// 도우미를 (필요하면 관리자 권한 확인 창을 띄워) 실행하고 끝날 때까지
/// 기다린 뒤, 프로그램을 **일반 권한으로** 다시 켠다. 관리자 권한 쪽에서
/// 다시 켜면 프로그램도 관리자로 떠서 탐색기에서 끌어다 놓기가 막힌다.
///
/// 되돌리기: 새 판이 켜지자마자(20초 안에) 비정상 종료하면 도우미를 다시
/// 불러 백업해 둔 옛 판으로 되돌리고 옛 판을 켠다(`--update-failed`).
/// 글자는 ASCII 만(PowerShell 5.1 인코딩).
const String kLaunchScript = r'''
param([string]$Helper, [string]$Params, [string]$Exe, [string]$Elevate)
$result = Join-Path (Split-Path -Parent $Params) 'install.result'
function Run-Helper([string]$Mode) {
  Remove-Item -LiteralPath $result -Force -ErrorAction SilentlyContinue
  $a = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Helper`" `"$Params`" $Mode"
  try {
    if ($Elevate -eq '1') {
      $proc = Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList $a -PassThru -ErrorAction Stop
    } else {
      $proc = Start-Process powershell.exe -WindowStyle Hidden -ArgumentList $a -PassThru -ErrorAction Stop
    }
    $proc.WaitForExit()
  } catch {
    Start-Sleep -Seconds 2
  }
  if (-not (Test-Path -LiteralPath $result)) { return 'none' }
  return (Get-Content -LiteralPath $result -Raw).Trim()
}
$r = Run-Helper 'install'
if ($r -ne 'ok') {
  Start-Process -FilePath $Exe -ArgumentList '--update-failed'
  return
}
$app = Start-Process -FilePath $Exe -ArgumentList '--updated' -PassThru
if ($app.WaitForExit(20000) -and $app.ExitCode -ne 0) {
  [void](Run-Helper 'restore')
  Start-Process -FilePath $Exe -ArgumentList '--update-failed'
}
''';

/// 실제로 덮어쓰는 도우미.
///   install: 프로그램이 닫히길 기다린 뒤 지금 판을 backup 에 복사해 두고,
///            zip 을 풀어 설치 폴더에 덮어쓴다(잠긴 파일은 몇 번 다시 시도).
///            덮어쓰다 실패하면 곧바로 백업으로 되돌린다.
///   restore: 백업을 설치 폴더에 되돌린다.
/// 결과는 install.result 에 'ok' / 'failed' / 'restored' 로 남긴다.
const String kInstallScript = r'''
param([string]$Params, [string]$Mode = 'install')
$ErrorActionPreference = 'Stop'
$p = Get-Content -LiteralPath $Params -Raw -Encoding UTF8 | ConvertFrom-Json
$work = Split-Path -Parent $Params
$result = Join-Path $work 'install.result'
$backup = Join-Path $work 'backup'
function Log($m) { Add-Content -LiteralPath $p.log -Value ((Get-Date -Format s) + ' ' + $m) -Encoding UTF8 }
function Restore {
  robocopy $backup $p.dest /E /R:10 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "restore failed $LASTEXITCODE" }
  Log 'restored previous version'
}
if ($Mode -eq 'restore') {
  try {
    Log 'new version crashed at start; restoring'
    for ($i = 0; $i -lt 20; $i++) {
      if (-not (Get-Process -Name videojoin -ErrorAction SilentlyContinue)) { break }
      Start-Sleep -Milliseconds 500
    }
    Restore
    Set-Content -LiteralPath $result -Value 'restored'
  } catch {
    Log ("restore failed: " + $_)
    Set-Content -LiteralPath $result -Value 'failed'
  }
  return
}
$copied = $false
try {
  Log "start pid=$($p.pid) dest=$($p.dest)"
  for ($i = 0; $i -lt 120; $i++) {
    if (-not (Get-Process -Id $p.pid -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 500
  }
  Start-Sleep -Milliseconds 800
  $stage = Join-Path $work 'stage'
  if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
  Expand-Archive -LiteralPath $p.appZip -DestinationPath $stage -Force
  if ($p.ffmpegZip) { Expand-Archive -LiteralPath $p.ffmpegZip -DestinationPath $stage -Force }
  if (-not (Test-Path -LiteralPath (Join-Path $stage 'videojoin.exe'))) { throw 'videojoin.exe missing in package' }
  # Back up the current version (ffmpeg only when it will be replaced).
  if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Recurse -Force }
  if ($p.ffmpegZip) {
    robocopy $p.dest $backup /E /R:3 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  } else {
    robocopy $p.dest $backup /E /XF ffmpeg.exe ffprobe.exe /R:3 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  }
  if ($LASTEXITCODE -ge 8) { throw "backup failed $LASTEXITCODE" }
  $copied = $true
  robocopy $stage $p.dest /E /R:10 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "robocopy failed $LASTEXITCODE" }
  Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $p.appZip -Force -ErrorAction SilentlyContinue
  if ($p.ffmpegZip) { Remove-Item -LiteralPath $p.ffmpegZip -Force -ErrorAction SilentlyContinue }
  Log 'done'
  Set-Content -LiteralPath $result -Value 'ok'
} catch {
  Log ("failed: " + $_)
  if ($copied) { try { Restore } catch { Log ("restore failed: " + $_) } }
  Set-Content -LiteralPath $result -Value 'failed'
}
''';
