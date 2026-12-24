# Проверка LocalMusic 0.2.5

Проверки выполнены в Ubuntu 24.04 x86_64 / Lima. Локальные проверки сами по себе не подтверждают запуск
на iPhone. Пользователь отдельно подтвердил вход и воспроизведение 0.2.2. Исходный клиент не исполнялся, личные токены не использовались.

## Общий локальный прогон

Команда: `python3 tools/test_all.py`. Все выбранные suite завершились без
ошибок; TCP/TLS-тестам разрешены только необходимые локальные сокеты в среде
выполнения. Скрипты используют фикстуры и не обращаются к реальной учётке.

| Suite | Результат | Что исполняется |
|---|---|---|
| Python unittest | 62 теста прошли | ZIP/Mach-O/ObjC metadata, ARM/Thumb, подписи, импорт PNG, ресурсные отчёты; два теста запускают C harness |
| HTTP rules C harness | 36 проверок прошли | Production Range/request/capability validators |
| Transport rules C harness | 61 проверка прошла | Production числа, домены, framing и размеры |
| Search parser/model | 133 проверки прошли | Production совместимый decoder и нормализация; Unicode, числа, лимиты, большие фикстуры |
| API contract | 200 проверок прошли | Production API-клиент, JSON/XML/URL/MD5, фикстуры сети |
| Credentials contract | 30 проверок прошли | Production Keychain-вызовы с тестовым SecItem backend |
| Device OAuth | 103 проверки прошли | Production state machine: interval, pending, slowdown, expiry, cancellation; фикстуры учётки |
| Diagnostics contract | 105 проверок прошли | Ограниченный собственный NSException-отчёт, очистка и безопасное чтение |
| Content contract | 113 проверок прошли | Production LRC/TEXT/cover/signature/client, фикстуры сети |
| Catalog contract | 47 проверок прошли | Production album/artist/playlist/wave normalization |
| Queue contract | 4811 проверок прошли | Production repeat/shuffle, включая 100 повторных циклов |
| Playback session | 53 проверки прошли | Реальный временный filesystem, account binding, roundtrip и порядок shuffle, повреждённые plist, symlink |
| Download contract | 44 проверки прошли | Production downloader, настоящий временный filesystem |
| Audio coordinator | 24 проверки прошли | Production notifications/remote routing и владение owner |
| Library index | 49 проверок прошли | Production index/filter на настоящих файлах и symlink |
| Proxy integration | 172 проверки прошли | Production loopback server с TCP, фикстура HTTPS upstream |
| Transport integration | 89 проверок прошли | Production mbedTLS/HTTP с локальным TLS-сервером, включая 64 cold/concurrent запроса |
| Profile collector (отдельный дополнительный прогон) | 8 тестов прошли | FakeQMP: bounded pull, getrange, старые отчёты и сохранение ошибок; гостевая iOS не используется |

Количество проверок не является процентом покрытия: несколько тысяч queue
assertions относятся к повторению shuffle. Неподдерживаемые функции не
считаются протестированными. Полный охват описан в `TEST_MATRIX.md`.

## Статический анализ

Все **24 актуальных Objective-C файла** 0.2.5 прошли Clang analyzer против
SDK6.1 без диагностик. SHA256 соответствуют исходникам итоговой сборки.
Результат: `build/analyzer/verified-report.json`; предыдущий отчёт сохранён.
ARMv7-сборка, CodeDirectory SHA1/SHA256 (191 страниц), собственные Keychain
entitlements и их readback проверены. UIKit-компиляция завершилась с `-Werror`.

Воспроизведение для этой x86_64 VM: `python3 tools/analyze.py --timeout 240`.
Таймаут или изменение исходников во время проверки явно означают NOT PASS.

## Что проверили сетевые стенды

- Первый чанк получен до задержанного конца ответа: progressive delivery.
- Range, 206/416, HEAD, корректность Content-Range и Content-Length.
- Свежая и истёкшая ссылка: refresh, coalescing, ошибка API, stop и поздний callback.
- Неверные CA/hostname, отсутствие CA bundle, запрет HTTP и redirect.
- Дублирующиеся длины, TE+CL, chunked, close-delimited, обрыв, oversized и gzip.
- Отказ передачи OAuth на media/resource origin; отсутствие forwarding Cookie.
- Ограничение клиентов, capability/Host validation, отмена активного TCP.

## Сборки

`python3 tools/build.py` создаёт ARMv7 Mach-O, minimum iOS6.0 / SDK6.1 и
подписывает исполняемый файл через ldid. Результат `build/LocalMusic.ipa`.
`build/build-manifest.json` содержит SHA256 исходников, библиотеки и IPA.

`python3 tools/verify_build.py build/LocalMusic.ipa` проверяет архитектуру,
метаданные, ресурсы, execute mode и SHA1/SHA256 CodeDirectory page hashes.
Это не проверка Apple trust chain или установки на stock iOS.

`python3 tools/build_ios_contract_tests.py --suite all` успешно собирает
семь Foundation CLI для ARMv7. Manifest помечает их `BUILT_NOT_RUN_ON_IOS`.

## Следующий уровень

Реальный iPhone нужен для новых UIKit-функций, AVPlayer, фона,
аудиопрерываний и давления памяти. **Работа над эмулятором отменена пользователем**;
состояние и частичные результаты сохранены в `EMULATOR.md`. Эмуляторные замеры
ресурсов и полный запуск UI не завершены. Проверка телефона идёт по обратной связи.

## Проверка пользователем и исправление 0.2.1

Пользователь подтвердил установку и запуск 0.2.0 на iPhone 3GS / iOS 6.1.6.
При входе получена ошибка сохранения Keychain; также отмечены недоступная
кнопка отмены меню и отсутствие закрытия клавиатуры. Это пользовательский
отчёт, не результат автоматического стенда.

Для 0.2.1 подпись дополнена собственными application-identifier и
keychain-access-groups с обязательной проверкой ldid readback. Три теста
подписи прошли; 30 контрактов Credentials после добавления OSStatus прошли.
Меню получают обработчик тапа снаружи; клавиатура закрывается по тапу вне
поиска, прокрутке и другим действиям UI. Позднее пользователь подтвердил успешный вход и закрытие клавиатуры свайпом.

Итоговый IPA 0.2.1: `build/releases/LocalMusic-0.2.1.ipa`, SHA256
`17e5e4ba1aad052a149723145ff24cea99c91f1d19ae00c89cb09df3f7d5b6a0`.
У полного локального прогона после перевода — 54 Python tests и те же
контракты API72/Credentials30/OAuth103/Content59/Catalog47/Queue4799/Download44/
Audio24/Library49/Proxy154/TLS53, все без ошибок.

## Воспроизведение: исправление 0.2.2

Пользователь подтвердил успешный вход и чтение сохранённого аккаунта в 0.2.1.
Список треков загрузился, но запуск остановился на `Unsupported download response format`.
Найдена ошибочная десятичная проверка строкового `ts`; добавлены HEX и flat JSON
наряду с XML. MD5, HTTPS и изоляция OAuth от CDN сохранены. Полный сырой path
участвует в подписи, включая query при его наличии. API-контракт: 110 проверок,
без ошибок. LMAPIClient и LMOnlineController повторно прошли Clang analyzer;
все 18 актуальных source SHA совпали с чистыми записями анализа.

0.2.2 показывает прогресс/ошибку воспроизведения в видимой области и проверяет
сохранённый аккаунт при старте. Обработчики клавиатуры 0.2.1 не изменены по
указанию пользователя. Вылет поиска `lil peep` пока не воспроизведён/не исправлен.

IPA: `build/releases/LocalMusic-0.2.2.ipa`, SHA256
`9f6daf0b047b1106fd8bc25d0b9edafd7b195f0218dde3cb60b66b04f9c96084`.
Сборка ARMv7, CodeDirectory SHA1/SHA256, entitlement readback и соответствие
исходникам проверены. Пользователь подтвердил: музыка воспроизводится на iPhone 3GS.

## Итоговая сборка 0.2.3

`build/releases/LocalMusic-0.2.3.ipa`, 733003 байта, версия 0.2.3 / build 5.
SHA256: `fff647276000876936595d51ebba7bf439cda71d850a59b32cf7cd60f8a3dd4a`.
Архивный executable совпадает с проверенным бинарником; source hashes manifest
соответствуют App/third_party. Обычная сборка без profile и local-library.
Итоговый локальный прогон: `build/release-0.2.3-tests.log`, все suite PASS.

Проверены отмена составного stream-запроса, остановка активного TLS-сокета,
выделенная полоса подготовки при занятых обычных workers, отмена proxy refresh,
Like/Unlike и валидация revision, нормализация Liked Albums, Prev и отсутствие lyrics.
Протоколы: `REQUEST_CANCELLATION.md`, `LIKES_PROTOCOL.md`, `DIAGNOSTICS.md`.

Новые UIKit-кнопки, landscape и реальная мутация лайков ожидают проверки на
телефоне. Причина вылета поиска `lil peep` не установлена; NSException-диагностика
не ловит Jetsam или native signals. Клавиатура не менялась. Полный паритет,
ресурсные замеры и автоматическое тестирование UIKit не заявляются.

## Итоговая сборка 0.2.4

IPA: `build/releases/LocalMusic-0.2.4.ipa`, версия 0.2.4 / build 6,
759719 байт. SHA256:
`7e8b33b0a520e9b74aa21da4a1c8f3a07f03575c4b92059f0a3d426c2d3fc286`.
Проверены ARMv7/iOS6, entitlement readback, CodeDirectory SHA1/SHA256
(191 страниц), совпадение executable в ZIP и всех source SHA manifest.
Обычная сборка без profile/local-library. ARM mbedTLS SHA256:
`3d602f5ab5017ec1f12d9525207babdf843f6ba174e635945dc28629bfcd519b`.

На локальном стенде действительно воспроизведён native SIGSEGV в PSA crypto
при параллельных TLS-запросах. Исправлены общие threading flags, ABI библиотек
и потребителей и однократная PSA-инициализация. TLS1.3 сохранён. Регрессия:
89 TLS-проверок, включая 64 cold/concurrent запроса, без ошибок.
Причина конкретного вылета телефона не считается доказанной этим стендом.
Доказательства и конфигурация: `TLS_THREADING.md`, `BUILD_TOOLCHAIN.md`.

Кэш и account boundary: Content113; постоянная metadata session и точный
shuffle-порядок: Session53 и Queue4811. Search API165; диагностика103;
Python62 (включая C-модель закрытия landscape и 6 ABI/cache-проверок).
Поведение UIKit, Done, обложек, реального Search и seek после восстановления
нужно подтвердить на iPhone. Сигналы и Jetsam не перехватываются; новая bounded
Search trace сохраняет этапы/bytes/items/RSS без запроса и токена.

Особенности: восстановление на паузе, явный Play получает свежую media-ссылку;
checkpoint пишется при pause/background/переключениях, без постоянных записей
на диск. Кэш обложки/lyrics живёт в памяти; после relaunch картинка загружается
заново. Источники: `PLAYBACK_SESSION.md`, `PLAYER_CACHE.md`, `DIAGNOSTICS.md`.

При итоговом запуске `tools/test_all.py` все несетевые suite прошли, но sandbox
запретил даже `socket()` (`EPERM`), поэтому proxy-suite не смог создать стенд.
Этот неуспешный запуск сохранён в `build/release-0.2.4-tests.log`; он не объявляется
PASS. Сетевые proxy/TLS suite повторены отдельно с разрешённым loopback в
`build/release-0.2.4-network-tests.log`. Реальные токены и внешние серверы не нужны.

Итог: 23/23 актуальных Objective-C source SHA совпали с чистым полным анализом.
Повтор сетевых suite: Proxy172/0, TLS89/0. Остальные suite полного прогона
прошли до запрета socket, включая Session53/0; суммарная квитанция сохранена
в `build/releases/LocalMusic-0.2.4.validation.json`. Новая сборка на iPhone
этим не считается проверенной.

## Итоговая сборка 0.2.5

`build/releases/LocalMusic-0.2.5.ipa`, version 0.2.5 / build 7, 763283 байта.
SHA256: `08d18e25169efbdf87ea67d29a7cdb73c18f5b2591d117603226d68543a2fe53`.
ARMv7/iOS6, CodeDirectory SHA1/SHA256 по 191 странице, own Keychain entitlements
и manifest source SHA проверены. TLS-библиотека и её threading ABI остались
как в 0.2.4. Статический анализ: 24 актуальных .m; чистые новые результаты
объединены с неизменёнными файлами 0.2.4 только после совпадения source SHA.
UI3 и optional-library branch отдельно прошли SDK6.1 -Werror.

Реальный отчёт телефона 0.2.4 остановился после получения 78698 байт и
json-parse-start. Исправление TLS не устранило Search crash. Для /search
добавлен собственный bounded decoder и нормализатор; системный NSJSON decode
там больше не используется. Это замена наблюдаемого проблемного пути, а не
доказательство дефекта Foundation. Parser133/API200/Catalog47 прошли,
Diagnostics105 прошли после добавления json-check-passed.

Нативное Collection без Repeat восстановлено; Player/Shuffle используют
UIBarButtonItemStyleBordered. Строка ползунка/времени заполнена до правого
отступа, Repeat находится под ней справа, статус lyrics — ниже. Данные
последнего трека/очереди восстанавливаются на паузе, автоматический push
Player удалён. Эти взаимодействия собраны и проанализированы, но не исполнены
локально в UIKit. Поиск и интерфейс новой 0.2.5 ещё требуют проверки телефона.

Connected Search: **133/0, 15 сценариев**, полный выбранный набор прошёл.
Отчёт `build/search-integration-report.json` скопирован в
`build/releases/LocalMusic-0.2.5.search-tests.json`; SHA исходников сверены.
Данные 78698 байт проверены и с Content-Length, и с chunked; отложенные main
callbacks исполняются после worker pool drain. System JSON decoder вызван
ноль раз. Есть строгий barrier-тест ответов вне порядка и malformed/UTF8/
HTTP/API/size/model errors. Host adapters, обнаруженный GNUstep queue startup
и ограничения описаны в `SEARCH_TESTING.md`: **это не исполнение UIKit UX**.
Итоговая квитанция: `build/releases/LocalMusic-0.2.5.validation.json`.

## Итоговая сборка 0.2.6

IPA: `build/releases/LocalMusic-0.2.6.ipa`, version 0.2.6 / build 8,
767461 байт. SHA256:
`5a4f52cb2d9ae15170f0a384f97bd4ee2f65066d919c079a5429838566504250`.
Проверены source SHA, ARMv7/iOS6, подпись CodeDirectory SHA1/SHA256
(191 страниц) и own Keychain entitlements. 24 актуальных Objective-C source SHA
совпадают с чистыми analyzer records; изменённые файлы проверены заново.

Repeat: оригинальные 21×16/20×16 и Retina-ресурсы не растягиваются; размещение
привязано к пикселям, центр — к фактической ширине текста времени, hit area44×44.
Production C placement проверен для размеров/скейлов/разной длины времени,
границ и invalid inputs. Python63 PASS; UI SDK6.1 -Werror PASS.

Настоящие запросы Search/account из Lima прошли через production mbedTLS,
реальные DNS:443/SNI с точным App/cacert.pem, без OAuth или test CA. Search:
HTTP200 JSON76937bytes. В нём20 повторных albums; strict duplicate policy
воспроизвела ошибку нового парсера. Last-member-wins исправил этот отказ;
точный сохранённый ответ теперь даёт20треков. Это не доказательство причины
прежнего native crash. API221/0, parser151/0 или152/0 с этим настоящим ответом.
Дополнительно есть проверка HTTP/MIME/prefix и подробные безопасные причины decode.

Connected Search198/0,22сценария: валидные дубли albums и MIME/HTML/text/JSON
проверены через настоящий local TLS, queued main callbacks и worker pool drain.
Live CA SHA256427c064216761a1e72a8b30f0d954d08cb6e4435a82091fb865afd20c8497285
совпадает с CA внутри итогового IPA0.2.6. Auth/login и UIKit/нажатия на iPhone
этими тестами не проверены. Отчёты: `LIVE_API_CHECK.md`, `SEARCH_TESTING.md`,
`SEARCH_COMPATIBILITY.md` и `build/releases/LocalMusic-0.2.6.validation.json`.

## Итоговая сборка 0.2.7

IPA: `build/releases/LocalMusic-0.2.7.ipa`, version0.2.7/build9,774231байт.
SHA256: `75d483c84b2ba12c5fbaa46bf6e4dacd778d561ed9a27d0d1c37dc86d8a44c8b`.
ARMv7/iOS6, CodeDirectory SHA1/SHA256196страниц, Keychain entitlements,
все App/third_party source SHA и executable архива проверены. Объединённые
24 актуальных Objective-C SHA соответствуют чистым analyzer records;
6 изменённых файлов проверены заново. Ранний analyzer выявил неподходящее
семейство имени newTracksFromBatch для autoreleased результата: метод
переименован tracksFromBatch, исходные предупреждения сохранены отдельно.

Полный `tools/test_all.py` прошёл с разрешённым loopback:
Python63, Parser151, API221, Credentials30, OAuth103, Diagnostics105,
Content160, Catalog47, Queue6446, Session76, Download44, Audio24, Library49,
Proxy172, TLS102, Search198/22сценария, Lyrics227/27сценариев. Лог:
`build/release-0.2.7-tests.log`. Нет утверждения об исполнении UIKit или AVPlayer.

Lyrics: metadata-header реально передаётся только точному API GET lyrics;
неправильные paths/values/CDN/OAuth и redirects проверены на проводе.
Небольшой error body сохраняется только для lyrics metadata (до64KiB),
HTTP-статус остаётся главным даже при повреждённом/oversized теле. Формат
выбирается по двум явным boolean hints, cache учитывает формат, hints
сохраняются в session. EmptyLRC fallback и x-lrc MIME проверены.
Реальная сеть:8signed metadata-запросов без OAuth дали401 при корректной
проверке CA/hostname. CA итогового IPA совпадает с проверенным bundle.
Это НЕ доказывает успешный authenticated lyrics или причину user403.
Протокол, стенд и ограничения: `LYRICS.md`, `LYRICS_TESTING.md`.

Wave: партии5→10→15 не теряют старую permutation/cursor/history и session;
Previous переходит назад через обе границы. Результаты других страниц не
перезаписываются продолжением Wave. Текущий трек выделяется, query очищается
при уходе из Search context; keyboard gestures не менялись. Эти UI actions
компилировались и проверялись по коду, физическая проверка ещё нужна.
Описание: `WAVE_QUEUE.md`. Итоговые квитанции — в `build/releases/`.
# Release 0.2.8

IPA `build/releases/LocalMusic-0.2.8.ipa`, 775040 bytes, SHA256
`b3159fd5394a097334d30436e89b767822830122cace4bfa44dd8a59b44403a8`.
ARMv7/iOS6 package metadata and SHA1/SHA256 CodeDirectory page hashes verified;
all App/resource source hashes match its immutable manifest. The packaged binary
contains the explicit music-only scope and no payments/messaging scope strings.

Full local suite passed (`build/release-0.2.8-tests.log`): Python81,
Parser151/API221/Credentials30/OAuth134/Diagnostics105/Content223/Catalog47,
Queue6446/Session76/Download44/Audio24/Library49/Proxy172/TLS102,
connectedSearch198 (22 cases), connectedLyrics257 (30 cases).
Changed OAuth source analyzed clean in41.17s. Changed Content source exceeded
its first60s analyzer budget; a180s-budget rerun completed clean in99.81s.
SDK compilation and static/host tests do not establish iPhone runtime behavior.

Before the user logged out, a read-only music-only token and actual production
TLS/AppCA successfully reached the singular `music-lyric.s3-private.mds.yandex.net`
resource. Its parsed59-character/two-line LRC may be a placeholder; complete
song lyrics are not declared verified. No account mutation was performed.


## Release 0.2.9

IPA: `build/releases/LocalMusic-0.2.9.ipa`, 803809 bytes. SHA256:
`60339b09d40093a22ba7253d03450247f71f9797e7c76b52c3eea2a095373ac0`.
Version/build0.2.9/11, ARMv7/iOS6.0; SHA1 and SHA256 CodeDirectory207 pages
verified. Settings.bundle, music-only scope, feature classes, license notices
and every application/source input hash were checked against this exact IPA.

Full local suite passed (`build/release-0.2.9-tests.log`): Python81, Parser151,
API221, Credentials30, OAuth134, Diagnostics110, DiskCache609, Content233,
Catalog47, Prefetch33, Queue6549, Session76, Download44, Audio24, Library49,
Proxy239, Transport154, ConnectedSearch198/22 cases, ConnectedLyrics257/30 cases.
Cache accounting includes completed files and open temporary writers; ordinary
append is constant-time. Partial files, stale generations, account changes,
clearing before headers/midstream and canceled work cannot promote audio.

SDK compilation succeeded. Initial targeted transport/proxy/online/queue/diagnostic
analysis passed; final Online scheduling/pin fixes were clean. Content exceeded
a60s analyzer budget; its longer retry and the final Proxy/cache analysis were
externally terminated with exit143. No complete all-source analysis pass is
claimed. All functional contracts passed after the final source freeze.

The pre-fix authenticated production transport resolved audio then returned
HTTP308 with zero bytes. Post-fix account retesting was rejected by automatic
approval review because retained-token reuse after the prior logout lacked
renewed authorization. No successful live redirect playback or physical iPhone
run of0.2.9 is claimed. The diagnostic client was rebuilt without loading a token
or making account requests. UIKit, Settings and AVPlayer need phone feedback.

## Release 0.2.10

IPA: `build/releases/LocalMusic-0.2.10.ipa`, 804363 bytes. SHA256:
`78a52cd745bf66d8ad4d1f9177a6ea0453044b37e9e3e8c66005bb3617d795b3`.
Version/build0.2.10/12. ARMv7/iOS6 package and SHA1/SHA256 CodeDirectory211
pages verified; all manifest application/resource hashes match frozen inputs.

Targeted local regressions passed: Python81, TransportTLS159, Proxy239,
ConnectedSearch198/22 cases and ConnectedLyrics257/30 cases. The new TLS cases
cover the observed API-host signed-MP3 origin, Range preservation, credential-free
handoff and rejecting Authorization before the initial media request. Transport
SDK6.1 static analysis completed clean in46.39s. Unchanged cache, prefetch and
queue components retain the full0.2.9 local baseline; those suites were not rerun.

Renewed user authorization permitted real read-only account/CDN testing.
The0.2.9 origin-policy failure was reproduced and corrected for the signed
`api.music.yandex.net/get-mp3/` route. The known-track run passed. A final
search-selected run passed search20, album14, artist88, cover8336 bytes, stream
resolution, proxy GET/HEAD for the first2 bytes, GET65536 bytes, GET last32 bytes
and a direct65536-byte MP3 sample. Range responses had consistent206 framing.
The exact app CA and production TLS implementation were used.

Earlier runs also recorded proxy502 and a TLS read timeout (-26624). The final
explicit rerun passed without a code change or automatic retry; these failures
remain recorded. Cached content and a parsed59-character/two-line LRC do not
prove a fresh lyrics-resource request or complete song lyrics. Empty collections
skip dependent checks. No full-track download, account mutation, iOS decoding
or phone-runtime success is claimed.

## Release 0.2.11

IPA: `build/releases/LocalMusic-0.2.11.ipa`, 808440 bytes. SHA256:
`0095002ee1af2cbbfdacb07ef5985180d581db4bbe3ae44d9cc602d6a39633b6`.
Version/build0.2.11/13. ARMv7/iOS6 and SHA1/SHA256 CodeDirectory216 pages
verified. All application/resource hashes match the frozen build manifest.

Targeted local checks passed: Python82 (including the shipped recovery policy),
Content/artwork244, audio coordinator24, queue6549 and session76. The new
Foundation artwork helper is exercised through the production content client:
completed current artwork survives cancel and client-cache purge without a new
network request; incomplete loading can retry; stale pre-lock callbacks cannot
replace a newer cover. The recovery C helper covers256 foreground combinations,
bounded delayed checks, Pause/new-selection cancellation and interruption order.

SDK6.1 static analysis completed clean: artwork loader2.33s, portrait15.67s,
landscape16.37s and final online controller88.67s. Final Online analysis includes
the empty-buffer check, so a positive nominal AVPlayer rate alone does not count
as healthy output. The interrupted earlier build was discarded before changing
that condition; the final package was rebuilt from the complete frozen sources.

No additional account-network requests were made for this lifecycle fix. The
transport retains the live-tested0.2.10 implementation. Host checks cannot
simulate physical iOS suspension, AVPlayer timing or a real Wi-Fi reconnection.
The cause of the reported device network loss is not established; known artwork
reset and failed-item recovery gaps are addressed. Actual lock/unlock and
playback recovery on iPhone still require confirmation.

## Release 0.2.12

IPA: `build/releases/LocalMusic-0.2.12.ipa`, 814092 bytes. SHA256:
`8fbb8e67f90f708aff7d1db93cc815ba5a2d10f14a503af6c51e513350ccf61c`.
Version/build0.2.12/14. ARMv7/iOS6 and SHA1/SHA256 CodeDirectory216 pages
verified. All application/resource and preview input hashes match frozen inputs.

Targeted local regressions passed: Python83 (including the production C layout
and recovery policies), Content244, Catalog88, Queue6549, Session126 and Proxy239.
The shared geometry harness checks thousands of bounds for centered progress/time,
nonoverlapping controls and visible touch areas. Recovery tests include transient
buffer/stall flags with an advancing clock and bounded delayed recovery. Session
tests cover the fixed radio seed and optional validated duration metadata.

Final SDK6.1 static analysis was clean: portrait37.17s, landscape23.57s and online
controller93.05s. Catalog/Session SDK syntax with `-Werror` also passed. All final
controllers compiled with `-Werror` before the full package build.

The authenticated read-only production-transport run returned5 initial track-radio
items and5 continuation items. Proxy GET/HEAD Range checks and the direct65536-byte
MP3 sample passed using the exact app CA. No radio feedback/account writes were
added. This does not establish recommendation quality, complete lyrics or phone
runtime behavior.

The normal build generated4 PNG and4 SVG preview images, HTML gallery and hash
manifest. Portrait and landscape were visually reviewed; preview input/artifact
hashes were checked. The separate377773-byte UI-preview ZIP is approximate:
rectangles come from the same shipped C layout, while fonts/control decoration
and sample content are rendered offline. It is not UIKit or an emulator.
Physical audio continuity, lock/unlock timing and flip animation smoothness
remain unverified on iPhone3GS.

## Release 0.2.13

IPA: `build/releases/LocalMusic-0.2.13.ipa`, 817102 bytes. SHA256:
`c5222b7b665f2802c6aa17ca3511286eed66353eb134fc13af2de0336c2a5da6`.
Version/build0.2.13/15. ARMv7/iOS6 and SHA1/SHA256 CodeDirectory217 pages
verified. App/resource hashes and final PNG input/artifact hashes match.

Final targeted suites: Python86, Liked433, Queue6549, Session126. Liked fixtures
exercise old-session save/load followed by fresh membership, unlike/re-like
projections, unknown membership, bounded traversal, Previous restart, shuffle
wrap/peek consistency and a2000-track queue. Trusted in-memory NSCopying has no
serialized-session1000-track cap. Fresh authoritative reads reconcile visible
pages and prefetch without replacing the active audio item.

SDK6.1 syntax with `-Werror` passed. Final static analysis was clean:
online98.85s, liked helper3.21s, queue7.06s; landscape23.13s. Portrait recovery,
radio API/session and transport retain the tested0.2.12 baseline: Content244,
Catalog88, Proxy239, actual read-only radio5+5, proxy Range and direct MP3 sample.
No live account writes were performed to test unlike. Actual force-quit and
unlike on a physical phone remain unverified.

`build/previews/` contains only version directories; each contains only PNGs.
The0.2.13 PNG-only ZIP is351333 bytes and contains four images. Technical
manifests live in `build/preview-manifests/`. Both orientations were reviewed;
landscape has no Wave/Shuffle and plain-blue Done/Liked share the right column.
These are approximate shared-geometry previews, not UIKit screenshots. Actual
audio continuity, lock/unlock timing and flip smoothness still need3GS feedback.


## Release 0.2.14

IPA: `build/releases/LocalMusic-0.2.14.ipa`, 822625 bytes. SHA256:
`f88f7e3e91e43c7b5b80b4d37d7f911adc123891a21383bd19b34755b2532d12`.
Version/build0.2.14/16. ARMv7/iOS6 and SHA1/SHA256 CodeDirectory222 pages
verified. All frozen application/resource and preview input hashes match.

Final local suites passed: Python87, Selection32, Content253, Liked433,
Queue6549 and Session126. Selection contracts cover immediate observer updates,
superseded generations, reentrant selection, pause/retry and checkpoints. The
content integration warms cover/lyrics in disk cache, creates a fresh client,
selects a track without complete cached audio and verifies cached metadata is
available while the selection remains preparing. Late audio completion cannot
mark a newer selection ready. Artwork-loader tests cover pending/completed state.
These are host contracts with fixtures, not a UIKit/AVPlayer execution test.

Final SDK6.1 static analysis was clean: Online95.31s, Selection2.19s,
portrait47.34s, landscape38.91s, ArtworkLoader1.78s. The final package compiled
against SDK6.1. No new live account requests were made for this presentation/state
change; unchanged Catalog/transport retain the0.2.12 baseline described above.

The PNG-only preview archive is518729 bytes and contains six images, including
portrait and landscape preparation scenes; both loading images were visually
reviewed. Inputs and artifacts are hash checked. These remain approximate shared
geometry previews, visibly labeled NOT UIKIT. Physical selection feedback,
audio arrival, lock/unlock timing and flip smoothness still need3GS confirmation.
Only complete MP3s are reusable cache entries; partial audio resume/reassembly
was not added in this release.
