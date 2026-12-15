# Anahtar early test guide

[한국어 안내](#anahtar-초기-테스트-안내)

## English

### Before you start

- This is an early test version. macOS cannot yet confirm who made this copy, and an independent security specialist has not reviewed it.
- Use a new disposable vault or a copy of an existing password file. Never use the only copy of an important file.
- Save another copy somewhere safe before testing changes.
- Ask the person who shared the build for its long verification code through a separate message. Open `artifact-files.sha256.sha256` with TextEdit and confirm its first long code matches. If you are unfamiliar with this, ask that person to help before opening the app.
- From Terminal, run `shasum -a 256 -c artifact-files.sha256.sha256` and then `shasum -a 256 -c artifact-files.sha256`. Every line should end in `OK`. Stop if any code or result differs.

### Install and open

1. Copy `Anahtar.app` to a temporary folder or Applications.
2. Try opening it normally.
3. If macOS blocks it, continue through **System Settings > Privacy & Security** only when you trust the person who sent this exact build. Never turn off macOS security checks for every app.
4. Browser password filling and passkey sign-in are marked **Coming Soon** and are not available in this build.

### What to try

- Create a disposable vault, or open a copied test vault.
- Browse folders and search saved items.
- Add or edit a test item and confirm it can be opened again.
- Copy a test password or login code and confirm it clears after the time selected in Settings.
- Leave Anahtar unused and confirm it locks after five minutes by default.
- Use only the keyboard: `j`/`k` or the arrow keys move, `h`/`l` switch between folders and items, `Enter` copies the password, `Control-Enter` copies the username, `Command-Enter` opens the item in its own window, and `Esc` closes it. Press `/` or `Command-F` to search, then `Enter` to jump to the first result. You can change these keys in **Settings › Keyboard**.
- Delete a test item, open **Recycle Bin**, and try deleting it again (permanent) or **Empty Recycle Bin**.
- Install the `anahtar` command from **Settings › General › Command Line**, open Terminal, and run `anahtar status`. With the vault unlocked, try `anahtar read anahtar://<item title>/username` and approve or deny the request in Anahtar.

Settings also offers **Never** for automatic locking and clipboard clearing. These choices leave information exposed for longer, so use them only for a deliberate test and restore a timed setting afterward.

### Send feedback safely

Choose **File > Copy Support Information**. Review the copied text, then send it to the person who shared the build with:

1. what you expected;
2. what happened;
3. the steps that led to it; and
4. whether the vault was open or locked.

Never send a vault, password, key file, private screenshot, app support folder, browser profile, or raw browser test output.

### If something goes wrong

1. Lock and quit Anahtar.
2. Keep the affected test file only if you need it for your own recovery; do not send it to anyone.
3. Restore a fresh copy from your backup.
4. Delete `Anahtar.app` when testing is complete. This version has no installer or automatic updater.

---

# Anahtar 초기 테스트 안내

## 시작하기 전에

- 이 버전은 초기 테스트용입니다. 아직 macOS가 이 사본을 누가 만들었는지 확인할 수 없고, 외부 보안 전문가의 검토도 거치지 않았습니다.
- 새 테스트용 보관함을 만들거나 기존 비밀번호 파일의 복사본을 사용하세요. 중요한 파일의 유일한 사본은 절대 사용하지 마세요.
- 변경 기능을 시험하기 전에 다른 안전한 곳에 복사본을 하나 더 보관하세요.
- 이 빌드를 전달한 사람에게 긴 확인 코드를 별도의 메시지로 받으세요. `artifact-files.sha256.sha256`을 텍스트 편집기로 열고 첫 번째 긴 코드가 같은지 확인하세요. 익숙하지 않다면 앱을 열기 전에 전달한 사람에게 도움을 요청하세요.
- 터미널에서 `shasum -a 256 -c artifact-files.sha256.sha256`을 실행한 다음 `shasum -a 256 -c artifact-files.sha256`을 실행하세요. 모든 줄이 `OK`로 끝나야 합니다. 코드나 결과가 하나라도 다르면 사용을 중단하세요.

## 설치하고 열기

1. `Anahtar.app`을 임시 폴더나 응용 프로그램 폴더에 복사하세요.
2. 먼저 평소처럼 앱을 여세요.
3. macOS가 차단하면, 이 빌드를 직접 전달한 사람을 신뢰하는 경우에만 **시스템 설정 > 개인정보 보호 및 보안**에서 계속하세요. 모든 앱에 대한 macOS 보안 확인을 끄면 안 됩니다.
4. 브라우저 비밀번호 자동 입력과 패스키 로그인은 **곧 제공 예정**이며 이 빌드에서는 사용할 수 없습니다.

## 사용해 볼 기능

- 테스트용 보관함을 새로 만들거나 복사해 둔 테스트 보관함을 여세요.
- 폴더를 둘러보고 저장된 항목을 검색하세요.
- 테스트 항목을 추가하거나 편집한 뒤 다시 열리는지 확인하세요.
- 테스트 암호나 로그인 코드를 복사하고, 설정에서 선택한 시간이 지나면 복사된 값이 지워지는지 확인하세요.
- Anahtar를 사용하지 않고 두어 기본값인 5분 후에 잠기는지 확인하세요.
- 키보드만으로 써 보세요. `j`/`k`나 방향키로 이동하고, `h`/`l`로 폴더와 항목 사이를 오갑니다. `Enter`는 암호, `Control-Enter`는 사용자 이름을 복사하고, `Command-Enter`는 항목을 별도 창으로 열며 `Esc`로 닫습니다. `/`나 `Command-F`로 검색한 뒤 `Enter`를 누르면 첫 결과로 이동합니다. 이 키들은 **설정 › 키보드**에서 바꿀 수 있습니다.
- 테스트 항목을 삭제한 뒤 **휴지통**을 열어 한 번 더 삭제(영구 삭제)하거나 **휴지통 비우기**를 해 보세요.
- **설정 › 일반 › 명령줄**에서 `anahtar` 명령을 설치하고, 터미널에서 `anahtar status`를 실행해 보세요. 보관함이 열린 상태에서 `anahtar read anahtar://<항목 이름>/username`을 실행하고 Anahtar에 뜨는 요청을 허용하거나 거부해 보세요.

설정에서 자동 잠금과 복사한 값 지우기를 **안 함**으로 선택할 수도 있습니다. 정보가 더 오래 노출되므로 의도적인 테스트에만 사용하고, 끝난 뒤 시간이 지정된 설정으로 되돌리세요.

## 안전하게 의견 보내기

**파일 > 지원 정보 복사**를 선택하세요. 복사된 내용을 직접 확인한 뒤, 이 빌드를 전달한 사람에게 다음 내용과 함께 보내세요.

1. 기대한 결과
2. 실제 결과
3. 문제가 나타나기까지의 순서
4. 당시 보관함이 열려 있었는지 또는 잠겨 있었는지

보관함, 암호, 키 파일, 개인 정보가 보이는 화면, 앱 지원 폴더, 브라우저 프로필, 브라우저 테스트 원본은 절대 보내지 마세요.

## 문제가 생기면

1. Anahtar를 잠그고 종료하세요.
2. 문제가 생긴 테스트 파일은 본인의 복구에 필요한 경우에만 보관하고 다른 사람에게 보내지 마세요.
3. 백업해 둔 새 복사본으로 되돌리세요.
4. 테스트가 끝나면 `Anahtar.app`을 삭제하세요. 이 버전에는 설치 프로그램이나 자동 업데이트가 없습니다.
