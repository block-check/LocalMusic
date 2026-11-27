# Статический разбор исходного клиента 1.1.60

Исследован официальный ARMv7 IPA для jailbreak, релиз 1.1.60.
Точное исходное имя файла, URL релиза и оригинальный текст отчёта сохранены
локально в `audit/` вне Git; ниже используется нейтральное обозначение клиента.
SHA256 скачанного IPA совпал с digest GitHub:

```text
0986ec3f2f18181e349aa7b440315a1670e582f040488349835da3fb60a7e13e
```

Это анализ байтов и метаданных без запуска оригинального приложения, запросов
на SixLabs или использования личного OAuth-токена. Он подтверждает передачу
учётного токена в определённом сетевом пути, но не устанавливает, как сервер
обрабатывает или хранит полученный токен и каков умысел автора.

## Что исследовано

- Executable `<original executable>`, thin Mach-O, ARMv7, 32 bit.
- Bundle `com.legacyymusic.ios6`, версия 1.1.60 / build 1166, minimum iOS 5.0.
- `LC_ENCRYPTION_INFO.cryptid = 0`: исполняемый код доступен статическому разбору.
- Извлечены **56 Objective-C классов и 920 методов**, включая class methods.
  Все найденные IMP имеют Thumb bit. C-код и стартовая точка могут использовать ARM.
- Извлечены selector references, CFString literals, список dylib и 31 URL literal.
- Выполнено линейное декодирование всей секции `__text` в обоих режимах ARM
  и Thumb с Cortex-A8/NEON через установленную libLLVM-18. Секция начинается
  по VA `0x81e0`, file offset `0x41e0`, размер `0xaedc8` байт.
- Созданы аннотированные листинги всех найденных Objective-C методов.

Локальные артефакты в `audit/` (не включены в Git): `original.json`, `objc.json`,
`network-methods.txt`, `all-methods.txt`, `full-text/text-arm.txt`,
`full-text/text-thumb.txt`. Режимы в полном линейном листинге являются
альтернативными интерпретациями, а не доказанным control flow. В секции могут
быть данные и literal pools. Границы метода в листинге ограничены следующим
известным IMP и иногда включают соседний C-код. Автоматические constant hints
не учитывают все переходы и не заменяют ручное прослеживание регистров.

**Полное семантическое восстановление программы не выполнено.** Исходные имена
локальных переменных, комментарии, архитектура проекта и поведение всех ветвей
из метаданных не восстанавливаются. Реализованные инструменты позволяют
воспроизводить разбор и продолжать проверку конкретных методов.

## Подтверждённый путь передачи токена SixLabs

Все адреса ниже — virtual addresses из скачанного Mach-O. Для этих секций
file offset равен VA минус `0x4000`. Thumb bit убран из адреса инструкции.

`-[YMAPIClient onlineSearchForText:type:error:]` начинается в `0x5d10a`:

| Адрес | Наблюдение |
|---|---|
| `0x5d12a`–`0x5d14a` | Class reference `YMCredentials`, selector `token`, результат сохранён в `r11` |
| `0x5d208`–`0x5d252` | Для типов `album`, `playlist`, `book` вызывается отдельный `catalogSearchForText:type:token:error:` |
| `0x5d26e`–`0x5d296` | Проверяются строки типов `track` и `artist`; только они проходят в следующую ветвь |
| `0x5d2b6` | `formEscape:` кодирует поисковую строку |
| `0x5d2ce` | В `r2` помещён CFString `https://<original-third-party-host>/v1/search?q=%@&type=%@` (объект `0xe58cc`) |
| `0x5d2da` | `stringWithFormat:` формирует URL, результат сохранён в `r4` |
| `0x5d2e8` | `mov r2, r11`: токен передаётся аргументом `headers:` |
| `0x5d2f0` | Вызов `headers:`; результат затем перенесён в `r3` |
| `0x5d306`–`0x5d310` | Class reference `YMNativeHTTP`, `r2 = r4` (URL), selector `GETWithoutRedirects:headers:`; вызов с заголовками в `r3` |

Проверка длины токена и запроса находится перед этой ветвью. Запрос обрезает
пробелы по краям; непустая длина допускается до 120 символов.

`-[YMAPIClient headers:]` начинается в `0x5bb64`:

```text
0x5bb72  mov r4, r2          ; сохранить переданный token
0x5bc0a  mov r3, r4          ; token — аргумент форматирования
0x5bc28  add r2, pc          ; CFString 0xe574c = "OAuth %@"
0x5bc2a  blx ...             ; stringWithFormat:
0x5bc2e  mov r2, r0          ; сформированный заголовок
0x5bc42  add r3, pc          ; CFString 0xe4b7c = "Authorization"
0x5bc48  blx ...             ; setObject:forKey:
```

Следовательно, предоставленное пользователем описание этого пути независимо
подтверждено. Отказ от следования redirect не предотвращает передачу токена
исходному адресату: заголовок добавлен ещё до первого запроса на SixLabs.
В этом методе не обнаружен fallback поиска треков/артистов на прямой API.

## Прямой API уже используется оригиналом

`catalogPageForText:group:token:error:` (`0x5c1dc`) строит строку:

```text
https://api.music.yandex.net/search?text=%@&type=%@&page=0&playlist-in-best=true
```

CFString загружается в `0x5c318`, затем вызывается `headers:` и в `0x5c368`
`GETWithoutRedirects:headers:`. Это показывает, что архитектурно сторонний
поисковый proxy не является единственным HTTP-путём программы. Работоспособность
прямого поиска с конкретной учётной записью и актуальной серверной политикой
статическим анализом не проверяется.

Другие найденные прямые пути:

| Область | URL / методы |
|---|---|
| Аккаунт | `/account/status` |
| Треки | `/tracks`, `/tracks/{id}/download-info`, `/tracks/{id}/lyrics` |
| Коллекция | `/users/{uid}/likes/tracks`, `/likes/albums`, `/likes/artists` |
| Изменение лайков | `add-multiple`, `remove` для треков и артистов |
| Плейлисты | `/users/{uid}/playlists/list`, `/playlists/{kind}` |
| Альбомы | `/albums`, `/albums/{id}/with-tracks` |
| Артисты | `/artists`, `/artists/{id}/tracks`, `/direct-albums`, `/brief-info` |
| Волна | `/rotor/session/new`, `/rotor/session/{id}/tracks`, `/rotor/station/{seed}/tracks` |

Наличие строк и методов в этой таблице само по себе не подтверждает выполнение
каждого пути. Для реконструкции нужно отдельно проверять форматы запросов и ответов.

## Получение аудио

`audioSourceForTrack:token:error:` — `0x660cc`; `downloadMetaFromURL:token:` —
`0x655ac`; `downloadTrack:token:error:` — `0x668e4`.

1. В `0x66174` загружается строка
   `https://api.music.yandex.net/tracks/%@/download-info?can_use_streaming=false`.
   Выполняется авторизованный запрос с `headers:`.
2. Проверяются `codec`, `preview`, `direct`, `downloadInfoUrl`, `container`,
   `bitrateInKbps`. Рассматривается MP3, исключаются preview и HLS/`.m3u8`.
   В коде есть отдельные сообщения отказа, если доступен только HLS или нет
   полного MP3. Это не механизм обхода ограничений сервиса.
3. `downloadMetaFromURL:token:` сначала запрашивает metadata с `format=json`,
   при необходимости разбирает XML. Ищет `host`, `path`, `ts`, `s`.
4. В `0x666ae` проверяется ведущий `/` в path; в `0x666c6` он удаляется из
   строки для вычисления digest. Исходный path сохраняется для итогового URL.
5. В `0x666e4` используется format `XGRlBW9FXlekgbPrRHuSiA%@%@`, затем в
   `0x66700` — метод `md5:` (`0x65500`). Digest вычисляется из фиксированного
   префикса, path без первого slash и `s`.
6. В `0x66714` format итогового URL:
   `https://%@/get-mp3/%@/%@%@` = host / digest / ts + исходный path.
7. Для возвращаемого media source создаётся **новый** словарь заголовков:
   `User-Agent`, `Referer: https://music.yandex.ru/`, `Accept: audio/mpeg,*/*;q=0.8`.
   В просмотренном блоке подготовки media headers OAuth не добавляется.

Отдельный риск реконструкции: `downloadMetaFromURL:token:` получает URL из
ответа API и передаёт туда авторизованные headers. Новая реализация должна
иметь явную политику адресатов токена и не пересылать его произвольным CDN.

## OAuth и хранение

`requestDeviceCode:` — `0x5b5fe`, `pollDeviceToken:error:pending:` — `0x5b866`.
Используются `https://oauth.yandex.ru/device/code` и `https://oauth.yandex.ru/token`,
form-urlencoded, параметры `client_id`, `device_id`, `device_name`; polling
передаёт `grant_type=device_code`, `code`, `client_id`, `client_secret`.
Обрабатываются `authorization_pending` и `slow_down`.

В бинарнике встроены идентификатор и secret OAuth-приложения. Они являются
учётными данными чужой клиентской регистрации; для независимой реализации
предпочтительны собственная регистрация или ввод уже полученного токена.
Значение secret в отчёт не включено.

`+[YMCredentials token]` — `0x4ae84`, `setToken:` — `0x4b130`.
Используются Security.framework и Keychain-запрос с service
`com.legacyymusic.ios6`, account `yandex-music-token`. Есть fallback key
`YM6OAuthToken` (`fallbackKey`, `0x4ade0`). В `setToken:` ветвь после ошибки
Keychain записывает токен в defaults через `setObject:forKey:` (`0x4b2fe`)
и `synchronize`. В новой реализации не следует повторять plaintext fallback.

## TLS и перенаправления

`YMNativeHTTP requestOnce:method:headers:body:` — `0x4c1b0`.
`caPath` (`0x4be54`) ищет `cacert.pem` в bundle, затем
системный каталог исходного клиента. IPA также содержит `cacert.pem`.
Без CA bundle выдаётся ошибка; URL, method, serialized headers, body и CA path
передаются нативной C-функции через вызов в `0x4c3fc`.

В исполняемом файле многочисленные специфические имена и диагностические
строки mbedTLS (`mbedtls_x509_crt_parse_der`, TLS1.3 handshake и др.), при этом
отдельной TLS dylib в import list нет. Это свидетельствует о встроенном TLS
backend на основе mbedTLS. Все проверки сертификатов внутри него в этом
аудите полностью не восстановлены. На iOS 6 замена на системный HTTP stack
может иметь другие возможности TLS; это нужно проверять на устройстве.

`request:method:headers:body:` (`0x4c60c`) обрабатывает HTTP redirects,
отклоняет HTTP downgrade, ограничивает число переходов. В блоке `0x4c91e`–
`0x4c970` сравнивает имена заголовков и удаляет `Authorization`/`Cookie`
при переходе на другой адресат. `GETWithoutRedirects:headers:` (`0x4ca38`)
проверяет HTTPS и возвращает ошибку для 3xx вместо следования Location.

## Воспроизведение анализа

```bash
python3 tools/audit_ipa.py ../original-1.1.60.ipa --output audit/original.json
# original.bin — executable, прочитанный из ZIP; исходный IPA не исполняется.
python3 tools/objc_inventory.py audit/original.bin \
  --output audit/objc.json \
  --disassembly audit/network-methods.txt \
  --class-name YMAPIClient --class-name YMCredentials --class-name YMNativeHTTP
python3 tools/objc_inventory.py audit/original.bin \
  --output audit/objc.json --disassembly audit/all-methods.txt \
  --all-text audit/full-text
python3 -m unittest discover -s tests -v
```

Инструменты не выполняют оригинал, не используют реальные токены и не
предоставляют динамическую проверку запросов. Новое приложение следует
проверить отдельно на устройстве с сетевой трассировкой.
