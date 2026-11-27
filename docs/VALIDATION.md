# Проверка LocalMusic 0.2

Проверки выполнены в Ubuntu 24.04 x86_64 / Lima. Они не подтверждают запуск
на iPhone. Исходный клиент не исполнялся, личные токены не использовались.

## Общий локальный прогон

Команда: `python3 tools/test_all.py`. Все выбранные suite завершились без
ошибок; TCP/TLS-тестам разрешены только необходимые локальные сокеты в среде
выполнения. Скрипты используют фикстуры и не обращаются к реальной учётке.

| Suite | Результат | Что исполняется |
|---|---|---|
| Python unittest | 39 тестов прошли | ZIP/Mach-O/ObjC metadata, ARM/Thumb, подписи, импорт PNG, ресурсные отчёты; два теста запускают C harness |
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

Количество проверок не является процентом покрытия: несколько тысяч queue
assertions относятся к повторению shuffle. Неподдерживаемые функции не
считаются протестированными. Полный охват описан в `TEST_MATRIX.md`.

## Статический анализ

Все 18 актуальных Objective-C файлов приложения проверены Clang analyzer
против настоящих SDK6.1 headers без диагностик; SHA256 совпадают с исходниками.
Первый bounded-прогон дал таймаут на `LMContentClient`; отдельная повторная
проверка с большим лимитом завершилась успешно. История не скрыта:
`build/analyzer/verified-report.json` содержит объединённый результат и prior attempts.
Синтаксическая ARMv7-проверка всех `.m`/`.c` также завершилась без диагностик.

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
