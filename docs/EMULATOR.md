# Проверка без настоящего телефона: LightTouch / QEMU-iOS

> Работа над эмулятором отменена пользователем. Этот документ сохраняет
> историю и инструменты; команды ниже не являются текущим планом запуска.
> Гость n88 приостановлен с сохранением состояния. UIKit/AVPlayer и замеры
> ресурсов не завершены; отдельная подготовка n81 остановлена.

Для отдельной тестовой среды выбран настоящий ARM-эмулятор, а не iOS Simulator:
LightTouch Linux v0.0.15 с QEMU-iOS. Поддерживаемая машина `n88` соответствует
целевому iPhone 3GS, прошивка `iPhone2,1` — iOS 6.1.6 / 10B500, экран 320×480.
Проект никак не подключается к физическому телефону.

## Источники и фиксация версий

- [LightTouch v0.0.15](https://github.com/blake-lucas/LightTouch/releases/tag/v0.0.15),
  опубликован 26 ноября 2026. Приведённый ранее fork bohonghuang сам не выпускает
  binary releases; его README направляет на blake-lucas. Кэшированное описание
  v0.0.9 устарело: в том AppImage не было firmwarekit. В v0.0.15 он включён.
- [Исходники FirmwareKit](https://github.com/blake-lucas/LightTouch/tree/v0.0.15/crates/lighttouch-firmware)
  и [firmware catalog](https://github.com/blake-lucas/LightTouch/blob/v0.0.15/Portable/firmware/firmware-catalog.json).
- [QEMU-iOS](https://github.com/samhenrigold/qemu-ios) — upstream эмуляции устройств.

Pinned SHA256 из GitHub release API:

| Файл | SHA256 |
|---|---|
| LightTouch-v0.0.15-Linux-x86_64.AppImage | `305e64f5cc7b49d9895759e3f10c664379bc509692ac01e7d3b2e1b8879496ae` |
| LightTouch-v0.0.15-source.tar.gz | `e3720727eac50aff68e3b02069b47a4f0a0b421ff9030389a3a1a9b183787552` |

IPSW получается только с `secure-appldnld.apple.com` по URL каталога:
`https://secure-appldnld.apple.com/iOS6.1/091-3457.20140221.Btt3e/iPhone2,1_6.1.6_10B500_Restore.ipsw`.
Проверяются размер 822970962 байта и catalog SHA1
`eb7f495760a500bb284b07f11492a4fadf687802`. Дополнительно записывается фактический
SHA256 в `toolchain/emulator/downloads/firmware-verified.json`. SHA1 здесь сверяет
исторический каталог, а не заменяет современную проверку транспорта HTTPS.

## Подготовка

```bash
python3 tools/bootstrap_emulator.py
python3 tools/bootstrap_emulator.py --firmware --parallel 8
python3 tools/bootstrap_emulator.py --prepare --parallel 8 --ipa build/LocalMusic.ipa
```

Первый запуск проверяет и распаковывает AppImage через `unsquashfs`, без FUSE.
Локальные Mesa/GL/Wayland runtime deb-пакеты распаковываются в
`toolchain/emulator/deps`; их версии и SHA256 закреплены в
`tools/emulator_packages.json`. Системные пакеты и конфиги не изменяются.
Понадобится минимум 8 GiB свободного места; перед началом здесь было 91 GiB.

IPSW можно загружать частями до восьми соединений. Полностью полученные части
сохраняются, сборка файла всегда завершается проверкой catalog size/SHA1.
FirmwareKit запускается с `--skip-setup`; `--ipa` относится только к своему IPA.
Firmware preparation выполняет необходимые первые загрузки гостевой iOS и создаёт
базу в `toolchain/emulator/prepared/n88ap-10B500`.

Переменные XDG направлены внутрь `toolchain/emulator`, как и firmware cache.
Для программного GL используется локальный Mesa llvmpipe и `EGL_PLATFORM=surfaceless`.
`SDL_AUDIODRIVER=dummy` отключает вывод звука в колонки хоста; такая настройка сама
по себе не доказывает наличие правильного звукового сигнала внутри гостя.

## Что подтверждено фактическим запуском

Проверены хеши AppImage и исходников. `firmwarekit oneshot` реально загрузил
`libqemu-arm.so` и вернул список девяти машин, включая `n88` с экраном 320×480.
Этот smoke test подтверждает работоспособность loader/runtime зависимостей;
он **не означает**, что iOS загрузилась или приложение уже протестировано.
Результаты последующей подготовки и гостевого запуска фиксируются отдельно.

Firmware, подготовленные образы и персональные данные гостя исключены из Git
директорией `toolchain/`. Они не входят в распространяемый IPA. LightTouch/QEMU
сохраняют собственные лицензии и notices в распакованном AppImage; это отдельные
инструменты разработки, не код приложения LocalMusic.

## Фактическая проверка software GL

```bash
python3 tools/probe_emulator_egl.py
```

Проверяется настоящий EGL/OpenGL context через ctypes, а не только `ldd`.
В этой среде получены EGL 1.5, Mesa desktop OpenGL 4.5 Core (запрошен context 3.3 core) и renderer
`llvmpipe (LLVM 20.1.2, 128 bits)`. Выполнены clear/readPixels и подтверждены
RGBA `[51, 102, 153, 255]`. Результат сохранён в `build/emulator-egl-probe.json`.

Это позволило найти пропущенную runtime-зависимость Mesa `libpciaccess.so.0`,
которая не требовалась простому списку машин, но препятствовала загрузке EGL vendor.
Она добавлена в локальный package manifest. Старый уже запущенный процесс, успевший
получить пустой vendor list GLVND, может не увидеть исправление до перезапуска.
Поэтому статус самой подготовки/первой iOS-загрузки проверяется отдельно от GL probe.

## Отдельный frontend record

После успешного `firmwarekit done` и завершения подготовки:

```bash
python3 tools/create_emulator_record.py
```

Скрипт копирует подготовленную базу в приватную библиотеку
`toolchain/emulator/data/library/records/localmusic-ios6` с reflink при наличии
поддержки и сохранением sparse ranges. Hardlinks/symlinks между базами не
создаются; исходная подготовленная база не перемещается и не меняется.
Существующий record/state не сбрасывается. Формат record.json соответствует
pinned LightTouch v0.0.15 `Portable/src/Library.cpp`; его SHA256 pin относится
к скопированному device.lock.json. Одновременно нельзя запускать два runtime
на одном writable state. Отдельные записи/overlay изолируют исследования.

Первая подготовка действительно создала data-protection keybag:
`MKBKeyBagCreateSystem -> 0`, systembag 1495 байт и проверенная запись effaceable
в NOR. Однако её seal boot стартовал до исправления отсутствующей libpciaccess,
получил отказ GL context и завершился SIGTERM примерно у upstream лимита 900 секунд.
Готовой базой эта попытка **не считается**: done/lock/clean-halt не получены.
Она сохранена отдельно (`prepared/n88ap-10B500-failed-attempt-1` и
`bootstrap-firmware.attempt-1.log`). Затем запущена новая штатная подготовка в
исправленной и проверенной EGL среде, без патчей бинарника эмулятора или таймаутов.

Опцию `--ipa` можно повторять, например для production и отдельного fixture Smoke:

```bash
python3 tools/bootstrap_emulator.py --prepare \
  --ipa build/LocalMusic.ipa --ipa build/runtime-smoke/LocalMusicSmoke.ipa
```

Существующая завершённая база с device.lock.json не перезаписывается bootstrap.
Для обновления приложений следует использовать отдельный writable guest record.

Перед новой подготовкой `--prepare` теперь автоматически выполняет настоящий
EGL pixel probe, чтобы ошибка software rendering обнаруживалась до длительных
первых загрузок iOS. Импорты или результаты kernel-only smoke не заменяют эту проверку.

Attempt 2 also ended with the explicit upstream error `seal boot: no clean halt
 after 900 s` (exit 1). Its full files remain in
`toolchain/emulator/prepared/n88ap-10B500-failed-attempt-2`; there is no completed
`device.lock.json`. Unlike attempt 1, actual guest GL initialization succeeded
with Mesa llvmpipe, so the earlier missing vendor dependency was resolved.

The exact bundled engine/helper revision is
`1e102acd973c530519bcb5e640ffba095cb37760`. Its `it_seal.c` has two independent
600-second readiness waits plus settling time. The pinned LightTouch 0.0.15
host recipe nevertheless allows only 900 seconds for the entire boot. On this
slow nested VM that can expire before the guest's own permitted waits finish.
`tools/build_emulator_firmwarekit.py` rebuilds the pinned release source using
verified official Ubuntu Rust 1.91 packages unpacked locally. The auditable
patch `tools/patches/lighttouch-v0.0.15-seal-deadline.patch` changes only the host
recipe deadline from 900 to 3600 seconds. Guest readiness checks, keybag creation,
clean-halt requirement, and final device-lock validation remain intact. All
other source files are checked against the original. The original release
binaries are retained unchanged; the new binary and patch hashes are recorded
in `toolchain/emulator/firmwarekit-timeout3600.json`. Build uses one job and no
LTO to limit memory consumption.

```sh
python3 tools/build_emulator_firmwarekit.py
python3 tools/bootstrap_emulator.py --prepare --extended-deadline \
  --ipa build/LocalMusic.ipa --ipa build/runtime-smoke/LocalMusicSmoke.ipa
```

Do not run preparation alongside another QEMU instance on this 4 GiB host. The
failed images are preserved as diagnostic artifacts, not qualified bases. An
explicitly marked disposable unsealed experiment may collect native CLI
observations, but cannot establish completed sealing, first-unlock behavior,
UI readiness, or an overall emulator pass.

The optional fallback iPod touch 4 iOS 6.1.6 (`n81ap-10B500`) firmware was also
fully downloaded from the pinned catalog's Apple URL. Its 888,894,104 bytes match
catalog SHA1 `693bb78c8f6baf4186f7797bf3a0ef7d3b18255e`; independently computed
SHA256 is `1f6096c3298c87172f431e4924a4cf3c53298e5920f4b6c817929aa32d90c5ff`.
It has not been prepared or booted. This remains a fallback; the primary image
is the requested iPhone 3GS (`n88ap`) build.


## Живой гость сохраняется между тестами

По просьбе пользователя дорогую загрузку iOS не повторяем между проверками.
`run_emulator_tests.py` теперь по умолчанию оставляет QEMU работающей при успехе,
ошибке и истечении времени ожидания; `--keep-running` явно обозначает тот же режим.
Результат теста и жизненный цикл гостя разделены: тестовая ошибка не вызывает
`halt`, `terminate`, `kill`, паузу или перезагрузку. Родительский stdin EOF также
не должен завершать новый one-shot; новые процессы запускаются в отдельной сессии.

Текущее подключение сохранено в
`build/emulator-experimental/live-handoff.json` (PID и время старта процесса,
QMP, признак прежнего супервизора) и `build/emulator-experimental-report.json`.
Для следующих запусков обычный runner пишет `state/live-handoff.json` рядом с
serial/QMP. Не создавайте вторую QEMU и не удаляйте сокет живого экземпляра.
После освобождения единственного QMP-клиента продолжение подключается так:

```sh
python3 tools/continue_emulator_tests.py --handoff build/emulator-experimental/live-handoff.json
```

Этот continuation не создаёт гостя, проверяет тот же PID/время старта и никогда
не останавливает его. После появления agent сначала пытается остановить только
подготовительный job `com.qemu.it-seal`, который иначе может сам завершить iOS;
успех этого действия нельзя объявлять до получения результата guest RPC.
До agent внутреннее автозавершение гостя ещё не гарантированно предотвращено.
Экспериментальная система остаётся `UNSEALED_NOT_QUALIFIED`, даже если отдельные
нативные тесты прошли. UI/подготовка не считаются проверенными по одному kernel log.

Чистое завершение вынесено в отдельный `tools/request_guest_shutdown.py`.
Его не вызывают тесты; запускать только после отдельной просьбы пользователя
остановить iOS. Он просит guest-agent выполнить halt и не применяет принудительные
сигналы при неудаче. Сейчас такая остановка **не запрошена**.

The user subsequently requested that the running experimental iOS guest remain
alive because booting it is slow. Finishing a test does not authorize stopping
that guest or starting another preparation VM. The source build runs separately;
the preparation command above is a reproducibility reference, not an automatic
next step while the guest is running. Its unsealed status remains explicit.

For future authorized fresh preparation, repeated `--ipa` arguments accept the
release and isolated test/profile apps. The bootstrap records exact IPA SHA256,
size, bundle identifier and version, firmware SHA256, preparer hash/deadline,
start/end and exit status in
`toolchain/emulator/preparation-inputs-<device-id>.json`. A successful status
requires both firmwarekit exit 0 and the completed device lock; its hash is also
recorded. The immutable prepared base itself is not annotated or modified by
this input manifest.

An offline fallback can be staged without creating another QEMU guest:

```sh
python3 tools/bootstrap_emulator.py --stage-volumes --device-id n81ap-10B500 \
  --ipa build/LocalMusic.ipa \
  --ipa build/runtime-smoke/LocalMusicSmoke.ipa \
  --ipa build/runtime-smoke-profile/LocalMusicSmokeProfile.ipa
```

This uses a separate `toolchain/emulator/staged/n81ap-10B500` directory and a
`staging-inputs-n81ap-10B500.json` provenance manifest. The pinned upstream
`create.rs` returns immediately after `board.volumes`, before the NAND store,
keybag or sealing steps. It writes `fit.json`, not `device.lock.json`. Its status
is therefore `STAGED_VOLUMES_NOT_BOOTED`; it is not an admissible prepared base.
There is no upstream CLI resume option: a later full preparation must use a
fresh output and may reuse the shared firmware cache. Staging suppresses engine
machine enumeration and the GL probe as well, so it never creates a guest VM.

The catalog specifies a 16 GiB sparse store and a 1280 MiB system partition,
not a host RAM requirement. The pinned `kboot.rs` default guest DRAM is
`0x10000000` (256 MiB). The running 3GS QEMU process was observed at roughly
0.52–0.65 GiB RSS; that host process figure includes translation and device
state and is distinct from the emulated device RAM. A second guest must still
be assessed against current available memory and CPU contention.

The n81 offline run completed with exit 0 on 2026-11-27. `fit.json` SHA256 is
`6a6e7bb3cc4397aabfab0f53754375e6d27bea0321055564520352425aba0e38`.
It evaluated the current English 0.2.1 release (IPA SHA256
`17e5e4ba1aad052a149723145ff24cea99c91f1d19ae00c89cb09df3f7d5b6a0`)
and two isolated Smoke fixtures, all recorded in the staging manifest. Upstream
removes its temporary HFS images after this survey: only `fit.json`,
`identity.json`, and `kboot.bin` remain in the output, plus the shared decrypted
firmware cache. Thus this is a cache/sizing checkpoint, not a resumable NAND
image or proof of an iOS boot. The existing 3GS guest was not stopped or changed.

The source build has now completed with exit 0. The separate 3600-second
preparer is `toolchain/emulator/firmwarekit-timeout3600` (SHA256
`ea84b2b28e0d4a7bb9d4e003d118ec5b7c44466c81312ceb4103c55d93156e37`).
The one-line patch SHA256 is
`9218c03284f66860f7cc0edfa01c81302c2309caa27f1dac19269c7f1817812b`.
Its actual loader probe enumerated nine boards including n81ap and n88ap, saved
in `toolchain/emulator/sourcebuild-machines.json`. This probes library loading
and board availability only; it does not claim a guest boot or a successful
seal. Original release preparer SHA256 remains
`94eb156faa877628be157fcf58505330ed94972bf49656e4bc21989c90daed92`.
All compiler/source/Cargo.lock/output hashes are recorded in the provenance
JSON. A first build was interrupted by SIGTERM without compiler diagnostics;
its log is retained and the resumed build reused the verified Cargo cache.
No running 3GS guest was stopped, paused or replaced.

The optional next full n81 preparation, in its own fresh output, is:

```sh
python3 tools/bootstrap_emulator.py --prepare --extended-deadline \
  --device-id n81ap-10B500 --ipa build/LocalMusic.ipa \
  --ipa build/runtime-smoke/LocalMusicSmoke.ipa \
  --ipa build/runtime-smoke-profile/LocalMusicSmokeProfile.ipa
```

That command starts preparation guests and has deliberately not been run as
part of offline staging. The existing guest remains under its current owner's
control. The fit survey had 21/22 matching checks, no warnings, and one
unmatched MobileStorageMounter USB-notice suppression hook (the corresponding
USBDeviceArbitrator hook matched); these are static findings, not runtime proof.

After the separate source build finished, a full fresh n81 preparation was
explicitly authorized while preserving the existing 3GS. It started at
2026-11-27 18:11:45 UTC in `prepared/n81ap-10B500`, with the verified 3600-second
helper and only the immutable English 0.2.1 IPA. Preflight available memory was
2,472,176 KiB (above the required 1.5 GiB). The protected guest remains PID
26350/start ticks 783436; its NOR/NAND/state paths are separate. The fresh input
manifest is `preparation-inputs-n81ap-10B500.json`. Flash creation completed and
the new image entered its own keybag boot; this is still
`PREPARING_NOT_READY`, not a sealed or runnable-base result. Old Smoke packages
were deliberately excluded because updated Keychain fixtures are pending.

Native continuation uses a 600-second minimum **host** budget for each agent
request. Guest cold process startup has taken several minutes. A timeout leaves
the request pending and preserves its ID in the report; it does not cancel the
request or stop iOS. Do not submit another operation until the pending result
has been collected by the sole QMP owner.

For remaining suites, after the current owner has disconnected:

```sh
python3 tools/continue_emulator_tests.py --rpc-timeout 600 --skip-seal-stop \
  --suite catalog --suite content --suite download --suite library \
  --suite queue --suite crypto
```

Each new result records the executable SHA256, build-time source SHA256 map,
start UTC and total host transfer/execution duration. Earlier result batches
remain in `native_history`. API 72-check and audio 24-check experimental native
passes belong to the earlier 0.2.1 baseline; they do not establish a pass for
the changed 0.2.2 API implementation. Current-source checks are required again
before attributing a result to a later release. None of these Foundation
fixtures prove SpringBoard readiness, app playback or a live TLS handshake.

**Latest state: CANCELLED_BY_USER.** The user explicitly cancelled emulator work
on 2026-11-27. The separate n81 preparation and its seal worker received graceful
SIGTERM; no images, cache, NOR/NAND or logs were deleted. The worker reported
`NAND synced on stop in 42 ms` and `QEMU returned 0`. The supervisor's technical
exit was SIGTERM (-15), but the run is classified as user cancellation, not a
preparation failure. Keybag creation had succeeded; a clean `it_seal` halt and
completed `device.lock.json` were not obtained. The preserved state is a
checkpoint, not a qualified sealed base. The input manifest and cancellation
record retain this distinction. The old 3GS PID26350 was never signalled by this
agent; its owner manages its preserved RAM state separately. No further
preparation, probes, emulator launches or retries are scheduled.
