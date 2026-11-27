# Проверка LocalMusic 0.2

Проверки выполнены в Ubuntu 24.04 x86_64 / Lima. Они не подтверждают запуск
на iPhone. Исходный клиент не исполнялся, личные токены не использовались.

## Общий локальный прогон

Команда: `python3 tools/test_all.py`. Все выбранные suite завершились без
ошибок; TCP/TLS-тестам разрешены только необходимые локальные сокеты в среде
выполнения. Скрипты используют фикстуры и не обращаются к реальной учётке.

| Suite | Результат | Что исполняется |
|---|---|---|
| Python unittest | 54 теста прошли | ZIP/Mach-O/ObjC metadata, ARM/Thumb, подписи, импорт PNG, ресурсные отчёты; два теста запускают C harness |
| HTTP rules C harness | 36 проверок прошли | Production Range/request/capability validators |
| Transport rules C harness | 61 проверка прошла | Production числа, домены, framing и размеры |
| API contract | 72 проверки прошли | Production API-клиент, JSON/XML/URL/MD5, фикстуры сети |
| Credentials contract | 30 проверок прошли | Production Keychain-вызовы с тестовым SecItem backend |
| Device OAuth | 103 проверки прошли | Production state machine: interval, pending, slowdown, expiry, cancellation; фикстуры учётки |
| Content contract | 59 проверок прошли | Production LRC/TEXT/cover/signature/client, фикстуры сети |
| Catalog contract | 47 проверок прошли | Production album/artist/playlist/wave normalization |
| Queue contract | 4799 проверок прошли | Production repeat/shuffle, включая 100 повторных циклов |
| Download contract | 44 проверки прошли | Production downloader, настоящий временный filesystem |
| Audio coordinator | 24 проверки прошли | Production notifications/remote routing и владение owner |
| Library index | 49 проверок прошли | Production index/filter на настоящих файлах и symlink |
| Proxy integration | 154 проверки прошли | Production loopback server с TCP, фикстура HTTPS upstream |
| Transport integration | 53 проверки прошли | Production mbedTLS/HTTP с настоящим локальным TLS-сервером |
| Profile collector (отдельный дополнительный прогон) | 8 тестов прошли | FakeQMP: bounded pull, getrange, старые отчёты и сохранение ошибок; гостевая iOS не используется |

Количество проверок не является процентом покрытия: несколько тысяч queue
assertions относятся к повторению shuffle. Неподдерживаемые функции не
считаются протестированными. Полный охват описан в `TEST_MATRIX.md`.

## Статический анализ

Все 18 актуальных Objective-C файлов английского 0.2.1 проверены Clang analyzer
против настоящих SDK6.1 headers без диагностик; SHA256 совпадают с текущими
исходниками.
Первый bounded-прогон дал таймаут на `LMContentClient`; отдельная повторная
проверка с большим лимитом завершилась успешно. История не скрыта:
`build/analyzer/verified-report.json` содержит объединённый результат и prior attempts.
Текущий 0.2.1 успешно собран для ARMv7; подпись и entitlement readback проверены.
Ветка `LM_ENABLE_LOCAL_LIBRARY=1` отдельно прошла ARMv7/SDK6.1 syntax check.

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

Реальная iOS6 среда нужна для UIKit, AVPlayer, системного Keychain, фона,
аудиопрерываний и давления памяти. Готовится отдельный qemu-ios/LightTouch
эмулятор; состояние запуска фиксируется в `EMULATOR.md` отдельно от локальных
тестов. Телефон не изменялся.

## Проверка пользователем и исправление 0.2.1

Пользователь подтвердил установку и запуск 0.2.0 на iPhone 3GS / iOS 6.1.6.
При входе получена ошибка сохранения Keychain; также отмечены недоступная
кнопка отмены меню и отсутствие закрытия клавиатуры. Это пользовательский
отчёт, не результат автоматического стенда.

Для 0.2.1 подпись дополнена собственными application-identifier и
keychain-access-groups с обязательной проверкой ldid readback. Три теста
подписи прошли; 30 контрактов Credentials после добавления OSStatus прошли.
Меню получают обработчик тапа снаружи; клавиатура закрывается по тапу вне
поиска, прокрутке и другим действиям UI. Нового подтверждения Keychain/жестов
на iOS пока нет.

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
исходникам проверены. Подтверждение воспроизведения на телефоне ожидается.
