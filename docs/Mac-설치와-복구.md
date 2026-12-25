# BlurAction 맥 설치 안내

BlurAction은 사진·PDF·영상 속 얼굴과 글자를 찾아 블러·모자이크·단색으로 가리는 앱입니다. 모든 처리는 이 Mac 안에서 합니다. 앱 코드에는 인터넷으로 파일을 보내는 기능이 없습니다.

## 필요한 것

- Apple Silicon(M1 이상) Mac
- macOS 14 이상
- Intel Mac은 지원하지 않습니다.

## 받은 파일 확인 (선택)

다운로드 페이지에 적힌 SHA-256 값과 비교하면 파일이 바뀌지 않았는지 알 수 있습니다. 터미널에서 다음을 실행하고, 나온 값이 페이지의 값과 같은지 봅니다.

```sh
shasum -a 256 ~/Downloads/BlurAction-*-macos-arm64.zip
```

## 설치

1. 받은 zip을 더블클릭해 압축을 풉니다.
2. 나온 **BlurAction** 앱을 **응용 프로그램** 폴더로 끌어 옮깁니다.
3. 응용 프로그램 폴더에서 BlurAction을 엽니다.

## 처음 열 때 "열 수 없습니다" 경고가 나오면

이 앱은 Apple 개발자 인증서(Developer ID) 서명과 Apple 공증을 받지 않았습니다. 그래서 처음 열 때 macOS가 경고를 띄웁니다. 아래 순서대로 한 번만 허용하면 다음부터는 바로 열립니다. 보안 설정을 끄거나 터미널 명령을 쓸 필요는 없습니다.

**macOS 15 이상**

1. 경고 창에서 **완료**를 누릅니다(**휴지통으로 이동**은 누르지 않습니다).
2. **시스템 설정** › **개인정보 보호 및 보안**으로 갑니다.
3. 아래쪽 보안 칸에 "BlurAction이(가) 차단되었습니다"가 보이면 **그래도 열기**를 누릅니다.
4. Mac 암호나 Touch ID로 확인하고, 다시 뜨는 창에서 **그래도 열기**를 누릅니다.

**macOS 14**

1. Finder에서 BlurAction을 **Control-클릭**(또는 오른쪽 클릭)하고 **열기**를 고릅니다.
2. 뜨는 창에서 **열기**를 누릅니다.

## 새 버전으로 바꾸기

1. 하던 작업을 프로젝트 파일(⌘S)로 저장하고 BlurAction을 종료합니다.
2. 새 버전 앱을 응용 프로그램 폴더로 옮기고 **대치**를 고릅니다.
3. 원본 사진·영상과 프로젝트 파일은 앱과 따로 있으므로 그대로 남습니다.

## 지우기

응용 프로그램 폴더의 BlurAction을 휴지통으로 옮깁니다. 프로젝트 파일과 내보낸 파일은 지워지지 않습니다.

## 알아 둘 것

- 여러 쪽 문서를 PDF로 내보내면 각 쪽이 그림으로 저장됩니다. 가린 글자를 되살릴 수 없게 하려는 것이며, 내보낸 PDF에는 검색·복사할 수 있는 글자 층이 없습니다.
- 프로젝트 파일(`.bluraction`)에는 원본의 경로와 지문만 기록하고 원본 자체는 넣지 않습니다.

## 라이선스와 소스

- BlurAction 앱 소스: MIT 라이선스(`LICENSE.txt`), https://github.com/piman-code/bluraction
- HEIC 저장 보조 인코더는 libheif·libde265(LGPL-3.0)와 Kvazaar(BSD-3-Clause)를 고치지 않은 채 공유 라이브러리로 씁니다. 각 라이선스 전문은 앱 안 `Contents/Resources/HEICCPU/licenses/`에 있습니다.
- 이 라이브러리들의 원본 소스, 빌드 설정, 라이브러리를 바꿔 끼우는 방법은 GitHub Release 페이지에서 받을 수 있습니다: https://github.com/piman-code/bluraction/releases

---

## English (short)

BlurAction blurs, pixelates or fills faces and text in photos, PDFs and videos. Everything runs on your Mac; the app has no code that uploads files.

- Requires an Apple Silicon Mac with macOS 14 or later.
- Unzip, move **BlurAction** to **Applications**, and open it.
- The app is not signed with an Apple Developer ID and not notarized, so macOS warns on first launch. On macOS 15+, click **Done**, then go to **System Settings › Privacy & Security** and click **Open Anyway**. On macOS 14, Control-click the app and choose **Open**.
- Multi-page PDF export saves each page as an image, so covered text cannot be recovered and the PDF has no selectable text layer.
- App source (MIT): https://github.com/piman-code/bluraction. The HEIC fallback encoder uses unmodified libheif and libde265 (LGPL-3.0) and Kvazaar (BSD-3-Clause) as shared libraries; their sources, build settings and relinking notes are on the GitHub Releases page.
