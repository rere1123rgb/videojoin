# 영상 합치기 (videojoin)

> **화면은 한국어만 지원합니다. / This program is available in Korean only.** [English summary](#english)

나뉘어 찍힌 영상 여러 개를 하나로 이어 붙이는 무료 윈도우 프로그램입니다. 같은 카메라로 찍은 영상은 다시 변환하지 않고 그대로 이어 붙입니다. 윈도우 10/11(64비트)에서 쓸 수 있습니다.

![영상 합치기 사용 예](docs/demo.gif)

## 이럴 때 쓰세요

- 바디캠·액션캠이 여러 개로 나눠 저장한 영상을 한 파일로 합치고 싶을 때
- 크기나 프레임레이트가 다른 영상을 이어 붙이고 싶을 때
- 앞뒤 자르기, 소리·밝기 조절, 회전, 전환 효과 정도의 간단한 편집만 필요할 때

자막 넣기나 여러 영상을 겹치는 편집은 되지 않습니다. 맥은 지원하지 않습니다.

## 다운로드

1. [최신 버전](https://github.com/rere1123rgb/videojoin/releases/latest)에서 `videojoin-날짜.zip`을 받아 압축을 풉니다.
2. `videojoin.exe`를 실행합니다.

코드 서명(유료 인증서)이 없는 개인 프로그램이라 처음 실행할 때 "Windows의 PC 보호" 창이 뜰 수 있습니다. **추가 정보 → 실행**을 누르면 됩니다.

사용 방법과 화면 사진: [티스토리](https://you-jam.tistory.com/1) · [네이버 블로그](https://blog.naver.com/rererek1/224495148199)

## 자주 묻는 질문

**바디캠·액션캠 영상이 여러 개로 나뉘어 저장됐어요. 화질 그대로 합칠 수 있나요?**
네. 같은 카메라, 같은 설정으로 찍은 영상을 편집 없이 합치면 다시 변환하지 않고 그대로 이어 붙입니다. 형식이 다르거나 편집을 넣으면 새로 변환합니다.

**크기나 프레임레이트가 다른 영상도 합칠 수 있나요?**
네. 넣은 영상 중 가장 좋은 화질에 맞춘 설정을 추천해 줍니다. 직접 바꿀 수도 있습니다.

**영상 순서가 뒤섞였어요. 찍은 순서대로 정렬할 수 있나요?**
네. [찍은 날짜순]을 누릅니다. 이름순으로 정렬하거나 끌어서 바꿀 수도 있습니다.

**고프로 영상은 순서가 섞이지 않나요?**
고프로는 길게 찍으면 영상이 여러 파일로 나뉩니다. [이름순]을 누르고 [녹화별로 묶기]를 고르면 녹화한 순서대로 놓입니다.

- 이름순: GX010139 → GX010140 → GX020139 (139번 녹화가 중간에 끊김)
- 녹화별로 묶기: GX010139 → GX020139 → GX010140

**어떤 파일을 넣을 수 있나요?**
mp4, mov, avi, mkv, webm, wmv 등을 넣을 수 있고, 형식이 섞여 있어도 합칠 수 있습니다.

**어떤 때는 금방 끝나고 어떤 때는 오래 걸려요.**
새로 변환해야 할 때 오래 걸립니다. 흔들림 줄이기 같은 효과는 특히 오래 걸립니다.

**인터넷 연결이 필요한가요?**
기본적으로 필요 없습니다. 새 버전을 확인하고 받을 때만 접속하고, PC에서 보내는 정보는 없습니다.

## English

**Korean only.** A free Windows 10/11 (64-bit) desktop app that joins multiple video files into one. Clips in the same format are joined without re-encoding; mixed sizes, frame rates and formats are converted to match. Split GoPro recordings can be sorted by recording. Also does basic trimming, volume and brightness adjustment, rotation and transitions. Download the zip from [Releases](https://github.com/rere1123rgb/videojoin/releases/latest), unzip it and run `videojoin.exe` (ffmpeg included).

## 빌드 (Build)

Requirements: Flutter (Windows desktop), Visual Studio Build Tools (C++), `tools/ffmpeg.exe` and `tools/ffprobe.exe` (not included in the repository).

```powershell
flutter pub get
flutter test
powershell -ExecutionPolicy Bypass -File build_release.ps1 -Web
```

Output: `dist/web/videojoin/`

## 라이선스 (License)

프로그램은 [MIT 라이선스](LICENSE)입니다. 함께 들어 있는 ffmpeg는 GPL v3이며, 버전과 소스 위치는 [licenses/THIRD_PARTY_NOTICES.txt](licenses/THIRD_PARTY_NOTICES.txt)에 있습니다.
