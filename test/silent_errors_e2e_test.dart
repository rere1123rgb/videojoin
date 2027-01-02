// "완료되었습니다" 라고 하지만 재생해 보면 잘못된 것들을 진짜 ffmpeg 으로 확인한다:
// 소리가 빠짐, 옆으로 누움, 색이 틀어짐, 빗살무늬, 뒷부분이 빔.
//
//   flutter test test/silent_errors_e2e_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:videojoin/engine/encoder_support.dart';
import 'package:videojoin/engine/executor.dart';
import 'package:videojoin/engine/ffmpeg_tools.dart';
import 'package:videojoin/engine/fs_util.dart';
import 'package:videojoin/engine/job_log.dart';
import 'package:videojoin/engine/models.dart';
import 'package:videojoin/engine/planner.dart';
import 'package:videojoin/engine/prober.dart';
import 'package:videojoin/engine/rational.dart';

final _root = Directory.current.path;
final _tools = FFTools(
  ffmpegPath: p.join(_root, 'tools', 'ffmpeg.exe'),
  ffprobePath: p.join(_root, 'tools', 'ffprobe.exe'),
);

void main() {
  late Directory work;
  var made = 0;

  setUpAll(() => work = Directory.systemTemp.createTempSync('vj_조용한_'));
  tearDownAll(() => forceDeleteDir(work));

  Future<String> ff(List<String> args) async {
    final r = await Process.run(
      _tools.ffmpegPath,
      ['-hide_banner', '-nostdin', '-y', ...args],
      workingDirectory: work.path,
      stderrEncoding: const Utf8Codec(allowMalformed: true),
      stdoutEncoding: const Utf8Codec(allowMalformed: true),
    );
    expect(r.exitCode, 0, reason: 'ffmpeg ${args.join(' ')}\n${r.stderr}');
    return r.stderr as String;
  }

  /// 움직이는 화면과 [hz] 소리가 든 영상.
  Future<String> source(
    String name, {
    int hz = 440,
    double len = 2,
    String size = '640x360',
    List<String> video = const [
      '-c:v',
      'libx264',
      '-preset',
      'ultrafast',
      '-g',
      '30',
    ],
    List<String> audio = const ['-c:a', 'aac'],
    int rate = 48000,
  }) async {
    await ff([
      '-f',
      'lavfi',
      '-i',
      'testsrc2=s=$size:r=30:d=$len',
      '-f',
      'lavfi',
      '-i',
      'sine=f=$hz:r=$rate:d=$len',
      '-pix_fmt',
      'yuv420p',
      ...video,
      ...audio,
      name,
    ]);
    return name;
  }

  Future<JobProgress> join(
    List<String> names, {
    bool lossless = false,
    (int, int) size = (640, 360),
    int bitrate = 4000000,
  }) async {
    final specs = await Prober(
      _tools,
    ).probeAll([for (final n in names) p.join(work.path, n)]);
    expect(specs.every((s) => s.ok), isTrue);
    final end =
        await Executor(
          tools: _tools,
          encoders: const EncoderSupport(),
          log: JobLog.create(),
        ).run(
          [
            for (var i = 0; i < specs.length; i++)
              ClipItem(id: '$i', spec: specs[i]),
          ],
          OutputSettings(
            lossless: lossless,
            width: size.$1,
            height: size.$2,
            frameRate: const Rational(30, 1),
            videoBitrate: bitrate,
            useGpu: false,
            outputDir: p.join(work.path, 'out'),
            outputName: '결과 ${made++}',
          ),
        ).last;
    expect(end.stage, JobStage.done, reason: end.errorMessage);
    if (!names.any((n) => n.contains('끊긴'))) expect(end.notice, isNull);
    return end;
  }

  /// [at] 초부터 1초 동안 [hz] 소리의 크기(dB). 소리가 없으면 -90 아래.
  Future<double> level(String path, double at, int hz) async {
    final log = await ff([
      '-ss',
      '$at',
      '-t',
      '1',
      '-i',
      path,
      '-vn',
      '-af',
      'bandpass=f=$hz:width_type=h:w=40,volumedetect',
      '-f',
      'null',
      '-',
    ]);
    final m = RegExp(r'mean_volume: (-?[\d.]+) dB').firstMatch(log);
    return m == null ? -99 : double.parse(m.group(1)!);
  }

  group('소리가 빠지지 않는다', () {
    Future<void> check(
      List<String> names, {
      required bool lossless,
      (int, int) size = (640, 360),
      int bitrate = 4000000,
    }) async {
      final end = await join(
        names,
        lossless: lossless,
        size: size,
        bitrate: bitrate,
      );
      final a = await level(end.outputPath!, 0.5, 440);
      final b = await level(end.outputPath!, 2.5, 1200);
      expect(a, greaterThan(-35), reason: '첫 영상에 소리가 없다');
      expect(b, greaterThan(-35), reason: '둘째 영상에 소리가 없다');
      // 첫 영상의 소리가 둘째 자리까지 넘어가지 않는다.
      expect(await level(end.outputPath!, 2.5, 440), lessThan(a - 15));
      // 어느 기기에서나 나는 소리 형식이어야 한다.
      final out = await Prober(_tools).probe(end.outputPath!);
      expect(out.audioCodec, 'aac');
    }

    // TS 로 담을 수 없는 소리, TS 에는 담기지만 윈도우가 못 읽는 소리.
    for (final (name, ext, codec) in [
      ('PCM(카메라 MOV)', 'mov', ['-c:a', 'pcm_s16be']),
      ('FLAC', 'mkv', ['-c:a', 'flac']),
      ('ALAC', 'mov', ['-c:a', 'alac']),
      ('Opus', 'mkv', ['-c:a', 'libopus']),
      ('MP2', 'mkv', ['-c:a', 'mp2']),
      ('AC-3', 'mkv', ['-c:a', 'ac3']),
    ]) {
      test('그대로 이어붙이기: $name', () async {
        final tag = name.split('(').first;
        await check([
          await source('$tag 0.$ext', audio: codec),
          await source('$tag 1.$ext', hz: 1200, audio: codec),
        ], lossless: true);
      });
    }

    // 화면의 비트레이트가 아주 높으면 소리 정보가 멀리 떨어져 있다.
    for (final lossless in [true, false]) {
      test('비트레이트가 아주 높은 영상(${lossless ? '그대로' : '다시 만들기'})', () async {
        const v = [
          '-vf',
          'noise=alls=100:allf=t',
          '-c:v',
          'libx264',
          '-preset',
          'ultrafast',
          '-qp',
          '4',
          '-g',
          '15',
        ];
        final names = [
          await source('높은 $lossless 0.mp4', size: '1280x720', video: v),
          await source(
            '높은 $lossless 1.mp4',
            size: '1280x720',
            video: v,
            hz: 1200,
          ),
        ];
        final rate = File(p.join(work.path, names.first)).lengthSync() * 8 / 2;
        expect(rate, greaterThan(150e6), reason: '시험이 되려면 높아야 한다');
        await check(
          names,
          lossless: lossless,
          size: (1280, 720),
          bitrate: 250000000,
        );
      });
    }
  });

  test('표본 수가 낮은 소리도 여러 개 이으면서 밀리지 않는다', () async {
    final names = [
      for (var i = 0; i < 8; i++)
        await source('낮은 $i.mp4', len: 1, rate: 22050, hz: i == 7 ? 1200 : 440),
    ];
    final end = await join(names, lossless: true);
    final r = await Process.run(_tools.ffprobePath, [
      '-v',
      'error',
      '-show_entries',
      'stream=duration',
      '-of',
      'csv=p=0',
      end.outputPath!,
    ]);
    final d = LineSplitter.split(r.stdout as String).map(double.parse).toList();
    expect((d[0] - d[1]).abs(), lessThan(0.1));
    // 조각마다 붙는 여백은 0.03초까지.
    expect(d[0], lessThan(names.length * 1.03));
    expect(d[1], lessThan(names.length * 1.03));
    expect(await level(end.outputPath!, 7.3, 1200), greaterThan(-35));
  });

  test('세로로 찍은 영상을 그대로 이어도 눕지 않는다', () async {
    for (var i = 0; i < 2; i++) {
      await source('가로 $i.mp4');
      await ff([
        '-display_rotation:v:0',
        '270',
        '-i',
        '가로 $i.mp4',
        '-c',
        'copy',
        '세로 $i.mp4',
      ]);
    }
    final src = await Prober(_tools).probe(p.join(work.path, '세로 0.mp4'));
    expect(src.containerRotation, isNot(0));
    final end = await join(['세로 0.mp4', '세로 1.mp4'], lossless: true);
    final out = await Prober(_tools).probe(end.outputPath!);
    expect(out.containerRotation, src.containerRotation);
  });

  test('H.265 를 그대로 이어도 애플 기기에서 열리는 방식으로 담는다', () async {
    Future<String> hevc(String name, int ctu) => source(
      name,
      video: [
        '-c:v',
        'libx265',
        '-preset',
        'ultrafast',
        '-tag:v',
        'hvc1',
        '-x265-params',
        'log-level=error:ctu=$ctu',
      ],
    );
    Future<String> tagOf(String path) async {
      final r = await Process.run(_tools.ffprobePath, [
        '-v',
        'error',
        '-select_streams',
        'v:0',
        '-show_entries',
        'stream=codec_tag_string',
        '-of',
        'csv=p=0',
        path,
      ]);
      return (r.stdout as String).trim();
    }

    /// 끝까지 풀어 본다. 깨진 곳이 있으면 오류가 남는다.
    Future<int> frames(String path) async {
      final log = await ff([
        '-v',
        'error',
        '-stats',
        '-i',
        path,
        '-f',
        'null',
        '-',
      ]);
      expect(log, isNot(contains('rror')));
      return int.parse(
        RegExp(r'frame=\s*(\d+)').allMatches(log).last.group(1)!,
      );
    }

    final a = await hevc('애플 0.mp4', 16);
    final b = await hevc('애플 1.mp4', 16);
    final other = await hevc('애플 2.mp4', 64);
    final same = (await join([a, b], lossless: true)).outputPath!;
    expect(await tagOf(same), 'hvc1');
    expect(await frames(same), 120);
    // 머리 정보가 다르면 깨지지 않는 쪽을 고른다.
    final mixed = (await join([a, other], lossless: true)).outputPath!;
    expect(await tagOf(mixed), 'hev1');
    expect(await frames(mixed), 120);
  });

  test('찍는 도중 머리 정보를 바꾸는 폰의 H.265 도 깨지지 않는다', () async {
    // 앞뒤의 압축 방식(PPS)이 다른 영상 하나. 첫 장면의 머리 정보만으로는 뒤쪽을
    // 풀 수 없다.
    for (final (k, hide) in ['signhide=1', 'signhide=0'].indexed) {
      await ff([
        '-f',
        'lavfi',
        '-i',
        'testsrc2=s=640x360:r=30:d=1',
        '-f',
        'lavfi',
        '-i',
        'sine=d=1:r=48000',
        '-pix_fmt',
        'yuv420p',
        '-c:v',
        'libx265',
        '-preset',
        'fast',
        '-x265-params',
        'log-level=error:$hide',
        '-c:a',
        'aac',
        '부분 $k.ts',
      ]);
    }
    File(
      p.join(work.path, '부분.txt'),
    ).writeAsStringSync("file '부분 0.ts'\nfile '부분 1.ts'\n");
    await ff([
      '-f',
      'concat',
      '-safe',
      '0',
      '-i',
      '부분.txt',
      '-c',
      'copy',
      '바뀜.mp4',
    ]);

    /// 풀어 놓은 화면의 지문.
    Future<String> picture(String path) async {
      final r = await Process.run(_tools.ffmpegPath, [
        '-v',
        'error',
        '-i',
        path,
        '-map',
        '0:v:0',
        '-frames:v',
        '60',
        '-f',
        'md5',
        '-',
      ], workingDirectory: work.path);
      expect(r.stderr, isEmpty);
      return r.stdout as String;
    }

    final end = await join(['바뀜.mp4', '바뀜.mp4'], lossless: true);
    expect(await picture(end.outputPath!), await picture('바뀜.mp4'));
    final out = await Process.run(_tools.ffprobePath, [
      '-v',
      'error',
      '-select_streams',
      'v:0',
      '-show_entries',
      'stream=codec_tag_string',
      '-of',
      'csv=p=0',
      end.outputPath!,
    ]);
    expect((out.stdout as String).trim(), 'hvc1');
  });

  test('AVI 에 담긴 H.264 도 그대로 이어붙인다', () async {
    // 순서를 바꿔 담은 프레임(B)이 있으면 AVI 에는 표시 시각이 빠져 있다.
    const v = ['-c:v', 'libx264', '-preset', 'veryfast', '-bf', '3'];
    const a = ['-c:a', 'libmp3lame'];
    await join([
      await source('캠 0.avi', video: v, audio: a),
      await source('캠 1.avi', video: v, audio: a),
    ], lossless: true);
  });

  test('비월주사 영상을 다시 만들면 빗살무늬가 남지 않는다', () async {
    for (var i = 0; i < 2; i++) {
      await ff([
        '-f',
        'lavfi',
        '-i',
        'testsrc2=s=1280x720:r=60:d=2',
        '-f',
        'lavfi',
        '-i',
        'sine=f=440:r=48000:d=2',
        '-vf',
        'tinterlace=interleave_top,fieldorder=tff,format=yuv420p',
        '-c:v',
        'libx264',
        '-preset',
        'veryfast',
        '-flags',
        '+ildct+ilme',
        '-x264opts',
        'tff=1',
        '-c:a',
        'ac3',
        '비월 $i.mts',
      ]);
    }
    final src = await Prober(_tools).probe(p.join(work.path, '비월 0.mts'));
    expect(src.interlaced, isTrue);
    // 세로 크기를 바꾸면 줄이 뭉개져 드러나지 않으므로 같은 크기로 만든다.
    final end = await join(['비월 0.mts', '비월 1.mts'], size: (1280, 720));
    final log = await ff([
      '-i',
      end.outputPath!,
      '-vf',
      'idet',
      '-an',
      '-f',
      'null',
      '-',
    ]);
    final m = RegExp(
      r'Multi frame detection: TFF:\s*(\d+) BFF:\s*(\d+) Progressive:\s*(\d+)',
    ).allMatches(log).last;
    final lined = int.parse(m.group(1)!) + int.parse(m.group(2)!);
    expect(int.parse(m.group(3)!), greaterThan(lined * 10));
  });

  for (final lossless in [true, false]) {
    test(
      '옛 버전이 만들다 만 조각은 버리고 다시 만든다(${lossless ? '그대로' : '다시 만들기'})',
      () async {
        final names = [
          await source('이어 $lossless 0.mts', audio: ['-c:a', 'ac3']),
          await source('이어 $lossless 1.mts', audio: ['-c:a', 'ac3'], hz: 1200),
        ];
        final specs = await Prober(
          _tools,
        ).probeAll([for (final n in names) p.join(work.path, n)]);
        final clips = [
          for (var i = 0; i < 2; i++) ClipItem(id: '$i', spec: specs[i]),
        ];
        final s = OutputSettings(
          lossless: lossless,
          width: 640,
          height: 360,
          frameRate: const Rational(30, 1),
          videoBitrate: 4000000,
          useGpu: false,
          outputDir: p.join(work.path, 'out'),
          outputName: '이어서 $lossless',
        );
        final dir = Directory(
          p.join(s.outputDir, '.videojoin_temp', Executor.jobIdFor(clips, s)),
        )..createSync(recursive: true);
        // 옛 버전의 조각: 소리를 AC-3 그대로 담았다.
        final old = p.join(dir.path, '000.ts');
        await ff(['-i', names.first, '-c', 'copy', '-f', 'mpegts', old]);
        File('$old.done').writeAsStringSync('ok');
        final log = JobLog(File(p.join(work.path, '이어 $lossless.log')));
        var cleared = false;
        late JobProgress end;
        await for (final g in Executor(
          tools: _tools,
          encoders: const EncoderSupport(),
          log: log,
        ).run(clips, s)) {
          if (dir.existsSync() && !File(old).existsSync()) cleared = true;
          end = g;
        }
        expect(end.stage, JobStage.done, reason: end.errorMessage);
        expect(cleared, isTrue);
        expect(log.file.readAsStringSync(), isNot(contains('이미 완료됨')));
        expect(await level(end.outputPath!, 0.5, 440), greaterThan(-35));
        expect(await level(end.outputPath!, 2.5, 1200), greaterThan(-35));
      },
    );
  }

  group('온전하지 않은 원본', () {
    test('모자란 만큼 알려 주고, 이어서 만들어도 잊지 않는다', () async {
      await source('온전 0.mp4', len: 4);
      await source('온전 1.mp4', len: 2);
      await ff([
        '-i',
        '온전 0.mp4',
        '-c',
        'copy',
        '-movflags',
        '+faststart',
        '앞목록.mp4',
      ]);
      final whole = File(p.join(work.path, '앞목록.mp4')).readAsBytesSync();
      File(
        p.join(work.path, '끊긴.mp4'),
      ).writeAsBytesSync(whole.sublist(0, whole.length ~/ 3));
      final end = await join(['끊긴.mp4', '온전 1.mp4']);
      expect(end.notice, contains('끊긴.mp4'));
      expect(end.notice, isNot(contains('온전 1.mp4')));
      expect((await join(['온전 0.mp4', '온전 1.mp4'])).notice, isNull);
    });

    test('모자란 길이 재기', () {
      const cut = 'Packet corrupt\nframe=  70 fps=0.0 q=-1.0 Lsize= 1KiB';
      // 70프레임 가운데 30은 마지막 장면을 늘려 붙인 것이다.
      expect(Executor.missingTail(cut, 4, 30), closeTo(2.67, 0.01));
      // 오류 없이 짧은 것(소리만 더 긴 영상)과, 오류가 있어도 길이가 맞는 것.
      expect(Executor.missingTail('frame=   70 fps=0.0', 4, 30), isNull);
      expect(
        Executor.missingTail('Packet corrupt\nframe=  120 fps=0', 4, 30),
        isNull,
      );
      const copied = 'Error during demuxing\nsize= 1KiB time=00:00:01.50 bit';
      expect(Executor.missingTail(copied, 4, null), closeTo(2.5, 0.01));
      expect(Executor.missingTail('time=00:00:01.50', 4, null), isNull);
    });

    test('알림 문구', () {
      expect(Executor.brokenNotice({}), isNull);
      expect(
        Executor.brokenNotice({'가.mp4': 3.2, '나.mp4': 8}),
        allOf(contains('가.mp4'), contains('약 3초'), contains('외 1개')),
      );
      expect(Executor.brokenNotice({'가.mp4': 83.4}), contains('약 1분 23초'));
    });
  });

  test('만든 파일이 예상과 다르면 알려 준다', () {
    Map<String, dynamic> video(double sec) => {
      'codec_type': 'video',
      'duration': '$sec',
    };
    Map<String, dynamic> audio(double sec) => {
      'codec_type': 'audio',
      'codec_name': 'aac',
      'sample_rate': '48000',
      'nb_frames': '${(sec * 48000 / 1024).ceil()}',
    };
    String? check(
      List<Map<String, dynamic>> s, {
      bool lossless = false,
      bool wantAudio = true,
    }) => Executor.resultNotice(
      s,
      seconds: 60,
      lossless: lossless,
      wantAudio: wantAudio,
    );
    expect(check([video(60.4), audio(60.4)]), isNull);
    expect(check([video(59), audio(59)]), isNull);
    expect(check([video(60)]), contains('소리가 들어 있지 않습니다'));
    expect(check([video(60)], wantAudio: false), isNull);
    expect(check([video(60), audio(40)]), contains('일부'));
    expect(check([video(60), audio(40)], lossless: true), isNull);
    expect(
      check([video(40), audio(40)]),
      allOf(contains('예상 1분'), contains('실제 40초')),
    );
    expect(check([audio(60)]), contains('짧습니다'));
  });

  test('색을 담는 규칙이 다른 영상을 섞어도 색이 같다', () async {
    // (크기, 규칙, 범위, 규칙을 적어 두었는지)
    const kinds = [
      ('1280x720', 'bt709', 'tv', true),
      ('720x480', 'bt601', 'tv', true),
      ('720x480', 'bt601', 'tv', false),
      ('1280x720', 'bt709', 'pc', true),
      ('1280x720', 'bt601', 'pc', true),
    ];
    final names = <String>[];
    for (final (size, matrix, range, tagged) in kinds) {
      final name = '색 ${names.length}.mp4';
      final m = matrix == 'bt709' ? 'bt709' : 'smpte170m';
      await ff([
        '-f',
        'lavfi',
        '-i',
        'color=c=0xC83C28:s=$size:r=30:d=1,format=gbrp',
        '-f',
        'lavfi',
        '-i',
        'sine=f=440:r=48000:d=1',
        '-vf',
        'scale=out_color_matrix=$matrix:out_range=$range,'
            'format=${range == 'pc' ? 'yuvj420p' : 'yuv420p'}'
            '${tagged ? '' : ',setparams=colorspace=unknown:range=unknown'}',
        '-c:v',
        'libx264',
        '-preset',
        'veryfast',
        '-crf',
        '8',
        if (tagged) ...['-colorspace', m, '-color_range', range],
        '-c:a',
        'aac',
        name,
      ]);
      names.add(name);
    }
    final end = await join(names);
    for (var i = 0; i < names.length; i++) {
      final r = await Process.run(_tools.ffmpegPath, [
        '-v',
        'error',
        '-ss',
        '${i * 1.04 + 0.4}',
        '-i',
        end.outputPath!,
        '-frames:v',
        '1',
        '-vf',
        'crop=iw/3:ih/3,scale=1:1:flags=area',
        '-pix_fmt',
        'rgb24',
        '-f',
        'rawvideo',
        '-',
      ], stdoutEncoding: null);
      final c = Uint8List.fromList(r.stdout as List<int>);
      for (final (k, want) in [200, 60, 40].indexed) {
        expect(c[k], closeTo(want, 9), reason: '${names[i]} $c');
      }
    }
  });
}
