# Локальная сборочная среда ARMv7 / iOS 6

На Ubuntu 24.04 x86_64 загружены и распакованы только в `toolchain/`:

- LLVM/Clang 11.1.0, commit `210562a8907c5f1ec4a02c7ac969d26d81d304a0`,
  ld64-609 и ldid из [L1ghtmann/llvm-project release test-210562a](https://github.com/L1ghtmann/llvm-project/releases/tag/test-210562a).
  Этот поставщик указан в [официальном установщике Theos](https://github.com/theos/theos/blob/master/bin/install-theos).
- iPhoneOS6.1 SDK из [growtopiajaw/iPhoneOS-SDK release v1.0](https://github.com/growtopiajaw/iPhoneOS-SDK/releases/tag/v1.0).
  Это сторонний архив SDK Apple, не официальный дистрибутив Apple. Публичный URL
  не означает разрешение на использование или распространение; пользователь должен
  иметь соответствующие права на Apple SDK. SDK не включён в Git и IPA.

Никакие системные пакеты не устанавливались; sudo не использован. Clang и ld64
запускаются с уже имеющимися системными libstdc++, libtinfo6, libz и libc.

## Воспроизведение

```bash
python3 tools/bootstrap_toolchain.py
export SDKROOT="$PWD/toolchain/iPhoneOS6.1.sdk"
export CLANG="$PWD/toolchain/linux/iphone/bin/clang"
export LD64="$PWD/toolchain/linux/iphone/bin/ld"
export LDID="$PWD/toolchain/linux/iphone/bin/ldid"
python3 tools/build.py --check
python3 tools/build.py
```

Для bootstrap требуется разрешённая сеть. Архивы сначала сохраняются локально,
проверяются по SHA256, затем распаковываются. Скрипты из архивов не запускаются.

SHA256 архивов, полученных по HTTPS:

| Архив | SHA256 |
|---|---|
| iOSToolchain-x86_64.tar.xz | `a72a7a577e2fbe2838b6b5e9c72034fa7d114af96f0e1d4b016f18730ce4056e` |
| iPhoneOS6.1.sdk.zip | `2696df17fc48e1b6ea3f7acd346b5f2356fb5c6cc60b0f3aaca0c24522d761de` |

Хеши закрепляют полученные байты для повторяемости. Подписи издателя независимо
не проверялись; хеш сам по себе не подтверждает подлинность стороннего SDK.

`ld -v` подтверждает поддержку armv7, `clang --version` — версию 11.1.0.
Полная сборка начальной реализации успешно завершилась: Objective-C скомпилирован,
ARMv7 исполняемый файл слинкован и подписан ldid; создан `build/LocalMusic.ipa`.
`otool` подтвердил ARM V7, minimum iOS 6.0, SDK 6.1, LC_MAIN и LC_CODE_SIGNATURE.
Единственное предупреждение линкера: deployment iOS 6.0 deprecated.
После добавления независимого TLS транспорта требуется повторная итоговая сборка.

Ad-hoc подпись рассчитана на настроенную среду jailbreak; без испытания на реальном
устройстве нельзя утверждать, что IPA устанавливается и воспроизводит музыку.

## TLS для старой iOS

Системный TLS iOS 6 не считается проверенным для современных серверов.
В `toolchain/mbedtls-3.6.8` распакован официальный исходный архив
[Mbed TLS 3.6.8 LTS](https://github.com/Mbed-TLS/mbedtls/releases/tag/mbedtls-3.6.8).
SHA256 `bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b`
совпал с опубликованным в том же релизе `mbedtls-3.6.8-sha256sum.txt`.

```bash
python3 tools/bootstrap_toolchain.py
python3 tools/build_mbedtls.py
```

Результат: `toolchain/mbedtls-armv7/libmbedtls-all.a`; публичные заголовки
`toolchain/mbedtls-3.6.8/include`. Собираются C-исходники `library/*.c` с
конфигурацией upstream и `MBEDTLS_PLATFORM_MS_TIME_ALT`, без генераторов или скриптов установки.
Штатный `clock_gettime` недоступен в iOS 6, поэтому `tools/mbedtls_ios6_time.c`
реализует монотонные миллисекунды через `mach_absolute_time`. Проверка сроков
действия X.509 по обычному системному времени сохраняется.
Используется iPhoneOS6.1 SDK, ARMv7 Thumb, deployment iOS 6.0. Выбрана
лицензия Apache-2.0 из upstream dual license; соответствующие уведомления
должны сопровождать распространяемое приложение.

CA bundle загружен с https://curl.se/ca/cacert.pem (данные Mozilla от
5 ноября 2026). SHA256 полученного файла:
`427c064216761a1e72a8b30f0d954d08cb6e4435a82091fb865afd20c8497285`.
В отличие от pinned архива, URL bundle обновляется; для повторяемой сборки
следует использовать проверенный файл из исходников приложения. Обновления
корней должны проверяться и вноситься явно, а не приниматься безусловно.

## Выполнение API-контрактов на Linux

GNUstep Base 1.29, GNU Objective-C runtime, BlocksRuntime и GNU ELF linker из
официальных Ubuntu Noble deb-пакетов распакованы в `toolchain/host`, без установки
системных пакетов. Точные версии и SHA256 перечислены в `tools/host_packages.json`.
Повторная загрузка использует `apt-get download` и проверку закреплённых хешей;
если старая версия удалена из зеркала, manifest необходимо обновить явно.

```bash
python3 tools/bootstrap_host_tests.py
python3 tools/run_host_api_tests.py
```

Runner компилирует настоящие `App/LMAPIClient.m` и `App/LMTransportRules.c` вместе
с `tests/host/APIContractTests.m`. Сеть и Keychain заменены fixtures; dispatch shim
выполняет callbacks синхронно. Он не проверяет GCD timing, UIKit, MRC удержание
блоков между потоками или воспроизведение на iOS. CommonCrypto MD5 для Linux
адаптирован к системной OpenSSL libcrypto.so.3; production использует Apple API.

Отдельный smoke test GNUstep/NSJSONSerialization на этой среде реально
скомпилирован, слинкован в Linux ELF и успешно выполнен.

Фактический итог проверки на этой среде: `run_host_api_tests.py` выполнил
72 контрактные проверки с нулём ошибок, включая malformed JSON/XML, hostile
origins, отсутствие токена, Unicode/reserved URL characters, MD5 test vector,
NSNull/string/dictionary/array в полях download variants и некорректные bitrate.
Статический архив mbedTLS 3.6.8 также успешно собран из всех 109 upstream C-файлов
и независимого адаптера времени; `llvm-nm` подтвердил определение `mbedtls_ms_time`
и отсутствие зависимости от недоступного в iOS 6 `clock_gettime`.

Отдельно `python3 tools/run_host_credentials_tests.py` компилирует настоящий
`App/LMCredentials.m` с in-memory Security shim из `tests/credentials/include`.
Фактически выполнены 30 проверок, все прошли: scoped service/account/class,
update/add/read/delete, распространение отказов, отсутствие fallback при отказе,
device-only accessibility, nil/NSNull, запрещённые символы/переносы строк,
граница длины 8192, malformed UTF8. Это проверка вызовов и данных приложения;
она не подтверждает гарантии шифрования, изоляции или доступности реального
Keychain на iOS. Настоящие пользовательские токены не используются.

## ARMv7 Foundation test executables для телефона

```bash
python3 tools/build_ios_contract_tests.py                # default: all 7 suites
python3 tools/build_ios_contract_tests.py --suite content
```

Допустимые suite: `all`, `api`, `content`, `catalog`, `queue`, `audio`, `library`,
`download`. Для каждой создаётся отдельный Foundation CLI, ad-hoc подписанный
`ldid`, с manifest.json (SHA256, исходники, явный статус BUILT_NOT_RUN_ON_IOS):

| Suite | Исполняемый файл в build/ios-contract-tests/ |
|---|---|
| api | api/LocalMusicAPITests |
| content | content/LocalMusicContentTests |
| catalog | catalog/LocalMusicCatalogTests |
| queue | queue/LocalMusicQueueTests |
| audio | audio/LocalMusicAudioTests |
| library | library/LocalMusicLibraryTests |
| download | download/LocalMusicDownloadTests |

Используются те же настоящие исходники приложения и Foundation-fixture harness,
которые выполняются на GNUstep. При ARMv7 сборке берутся настоящие Apple Foundation
и CommonCrypto из SDK; Linux OpenSSL/Objective-C/Security adapters не добавляются
в include path. Единственный скопированный shim — синхронный dispatch adapter.
Library/download tests используют временные файлы и fake network. Реальные токены
и Keychain не нужны. Credentials suite специально не включена: её fake Security
ABI относится к Linux и не должна подменять настоящий CoreFoundation на телефоне.

**Эти ARMv7 executables только собраны, а не выполнены на iOS.** Скопируйте нужный
CLI в доступную для запуска директорию телефона и запустите через SSH при
настроенном jailbreak. До фактического запуска нельзя считать проверенными
Apple Foundation runtime, особенности файловой системы и вывод assertion suites.
CLI также не проверяют UIKit, AVAudioPlayer/AVPlayer, аудиооборудование, настоящую
сетевую авторизацию и планирование GCD.

Фактическая cross-сборка `--suite all` завершилась успешно для всех семи suites.
Проверены SHA256 каждого manifest, архитектура ARMv7, отсутствие шифрования и
зависимости от UIKit. Линкер предупреждает о deprecated target iOS 6.0;
fixture callbacks содержат неиспользуемые параметры. Ошибок компиляции/линковки
нет. Ни один из семи CLI пока не запускался на iOS.

Конфигурация mbedTLS теперь общая для всех архивов и потребителей:
`App/mbedtls_user_config.h`, подключаемая через
`-DMBEDTLS_USER_CONFIG_FILE="mbedtls_user_config.h"` и include path `App`.
Она включает `MBEDTLS_THREADING_C` и `MBEDTLS_THREADING_PTHREAD`; TLS1.3 и PSA
сохранены и проверяются compile-time guard. Это необходимо даже для независимых
TLS-контекстов в разных потоках, как указано в
[исходной конфигурации Mbed TLS 3.6.8](https://github.com/Mbed-TLS/mbedtls/blob/mbedtls-3.6.8/include/mbedtls/mbedtls_config.h#L1889).
Сам transport дополнительно выполняет первый `psa_crypto_init` через
`pthread_once` и не освобождает глобальное PSA-состояние между запросами.
Одного once-init без mutex поддержки библиотеки недостаточно.

`tools/mbedtls_config.py` выдаёт одинаковые compiler argv flags для ARM archive,
Linux archive, приложения, analyzer, crypto CLI и transport integration runner.
Pthread меняет размеры публичных context structs: нельзя смешивать новый архив
со старыми заголовками/defines или наоборот. Старые executables должны быть
пересобраны. Обе версии библиотеки создаются максимум двумя compile workers,
под файловой блокировкой и с атомарной заменой готового архива. Manifest рядом
с `.a` содержит hashes user config, всех C/header inputs, compiler binary,
flags, upstream archive и готовой библиотеки. Cache инвалидируется при изменении
любого из этих inputs; app/crypto builders отвергают stale/mismatched архив.
`python3 -m unittest discover -s tests -p test_mbedtls_config.py -v` проверяет
шесть сценариев invalidation/ABI gate без изменения настоящего toolchain.

Проверены все271 upstream C/header файла: совпадают с pinned release archive;
third-party исходники не патчились. Общий config SHA256:
`be92d6a78bff25aaa7a300e16de596237512e8f82ec160d33e5f85fc9fed3f62`.
Threaded ARM archive SHA256:
`3d602f5ab5017ec1f12d9525207babdf843f6ba174e635945dc28629bfcd519b`;
Linux archive SHA256:
`10026cd1f4d5ec6a23d3bb164a05099092326d07e7da185f949e7a2c1be052ff`.
Host TLS integration прошла89 checks, включая64 concurrent requests в четырёх
холодных процессах. Это host regression evidence, не проверка на iPhone.
Crypto CLI пересобран с тем же ARM archive/config; его новый manifest явно
содержит статус BUILT_NOT_RUN_ON_IOS. Новых emulator/device запусков не было.
