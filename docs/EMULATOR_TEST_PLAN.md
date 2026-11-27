# Headless iOS 6.1.6 execution

> Работа над эмулятором отменена пользователем. Этот документ сохраняет
> историю и инструменты; команды ниже не являются текущим планом запуска.
> Гость n88 приостановлен с сохранением состояния. UIKit/AVPlayer и замеры
> ресурсов не завершены; отдельная подготовка n81 остановлена.

Research date: 2026-11-27. Use **blake-lucas/LightTouch v0.0.15**, not the cached fork README describing v0.0.9. Its Rust CLI includes headless execution and FirmwareKit; no desktop, X server, SSH daemon in iOS, or physical phone is required by that route.

**Persistent session preference:** keep the current iOS engine running between
tests, including failures/timeouts. Use its recorded PID/QMP handoff and
`tools/continue_emulator_tests.py`; do not launch another QEMU or use upstream
`run --seconds`/`run --install` against the current instance. The upstream CLI
examples below document available interfaces, not permission to replace or stop
the already running guest. `run_emulator_tests.py` now keeps new guests alive by
default too. Only a separately requested `tools/request_guest_shutdown.py`
operation may ask iOS to halt. See `docs/EMULATOR.md` for the live handoff paths.

## Evidence and current limits

The extracted v0.0.15 `firmwarekit` and bundled `libqemu-arm.so` have actually executed here: `oneshot '{"mode":{"machines":{}}}'` exited 0 and returned nine board descriptions. `oneshot LightTouch -M n88,help` also exited 0 and listed the n88 machine properties. These are engine/load smoke tests, **not evidence of an iOS boot or our application's execution**. Firmware preparation, guest boot, application assertions and screenshot results must be recorded separately in the test report.

The commands below come from the pinned [CLI implementation](https://github.com/blake-lucas/LightTouch/blob/v0.0.15/crates/lighttouch/src/cli.rs), [worker protocol](https://github.com/blake-lucas/LightTouch/blob/v0.0.15/crates/lighttouch-core/src/protocol.rs), [resource paths](https://github.com/blake-lucas/LightTouch/blob/v0.0.15/crates/lighttouch-core/src/paths.rs), and [FirmwareKit oneshot implementation](https://github.com/blake-lucas/LightTouch/blob/v0.0.15/crates/lighttouch-firmware/src/oneshot.rs). Availability in source does not establish successful execution of every command in this environment.

## Isolated local resources

From the `legacy-player` directory, use the already extracted files. No system package installation is needed for this recipe. Missing ELF dependencies have been extracted under `deps`, rather than installed globally.

```sh
EMU="$PWD/toolchain/emulator"
APP="$EMU/appimage-0.0.15"
export LD_LIBRARY_PATH="$EMU/deps/usr/lib/x86_64-linux-gnu:$APP/usr/lib:$APP/usr/lib/lighttouch"
export LIGHTTOUCH_RESOURCES="$APP/usr/lib/lighttouch"
export LIGHTTOUCH_DATA="$EMU/data"
export LTM_QEMU_DYLIB="$APP/usr/lib/lighttouch/libqemu-arm.so"
LT="$APP/usr/bin/lighttouch"
FW="$APP/usr/lib/lighttouch/firmwarekit"
"$FW" oneshot '{"mode":{"machines":{}}}'
```

Do not repurpose `HOME`; `LIGHTTOUCH_DATA` provides a supported separate library, cache, logs and pairing directory. Record the release/source/firmware checksums alongside results.

## Exact device and preparation

Catalog ID `n88ap-10B500` is iPhone 3GS (`iPhone2,1`), iOS **6.1.6**, build **10B500**, 320×480. Catalog marks it experimental. Its IPSW is `iPhone2,1_6.1.6_10B500_Restore.ipsw`, 822970962 bytes, expected SHA-1 `eb7f495760a500bb284b07f11492a4fadf687802`. The official Apple URL is recorded in the pinned release's firmware catalog. `n81ap-10B500` is a fallback iPod touch 4G with the same OS, not an equivalent 3GS hardware test.

```sh
"$LT" prepare n88ap-10B500 \
  --ipsw "$EMU/downloads/iPhone2,1_6.1.6_10B500_Restore.ipsw" \
  --name 'LocalMusic iOS 6.1.6' --ipa "$PWD/build/LocalMusic.ipa"
"$LT" list
```

Use the **record ID printed by `list`**, which differs from the firmware catalog ID. High-level preparation automatically requests `--skip-setup`; `--ipa` installs during preparation. Optional `--jailbreak` adds the jailbreak bootstrap, but is not required merely to execute the guest agent. Preserve preparation JSON/logs on failure rather than claiming a completed boot. The runtime smoke IPA being built separately should be used when ready, followed by the final application IPA.

## Boot, launch and capture without a display

`run` itself is headless; there is no `--headless` argument. For a fixed test, create a script whose lines contain elapsed seconds followed by command JSON:

```text
90 {"cmd":"guest","operation":12,"argument":"","timeout_ms":30000}
100 {"cmd":"guest","operation":11,"argument":"org.localmusic.legacy","timeout_ms":30000}
115 {"cmd":"guest","operation":1,"argument":"","timeout_ms":30000}
130 {"cmd":"screenshot","path":"/ABSOLUTE/PATH/localmusic.bmp"}
```

Replace the bundle identifier with the actual IPA's `CFBundleIdentifier`, and use an absolute screenshot path. Operation 11 launches an arbitrary installed app; operation 2 is restricted to builtin apps. Operation 1 reports the frontmost app; operation 12 reports lock status. Timings are a starting budget, not proof of boot readiness; increase them or use live `--control` and wait for guest readiness.

```sh
"$LT" run RECORD_ID --seconds 180 --no-audio \
  --script "$EMU/test-script.txt" --shot "$EMU/final-frame.ppm" \
  > "$EMU/run-events.jsonl" 2> "$EMU/run-stderr.log"
```

`--shot` writes PPM from the final shared-memory frame. The screenshot command writes BMP. Neither needs VNC. With `--control`, stdin accepts the same JSON commands without the timestamps, stdout reports event JSON, and `{"cmd":"stop"}` requests a clean guest shutdown. Closing stdin also requests shutdown. Keep stdin open while interacting. Do not launch two sessions against one device state.

For later IPA installation, `run RECORD --install /abs/App.ipa --seconds 180 --no-audio` uses the bundled private USB/usbmux bridge and installation_proxy, not an external device. It requires the bundled `usbmuxd-qemu` resource. `LIGHTTOUCH_SYSLOG=/abs/syslog.txt` captures guest syslog with `--install` or `--services`; `LIGHTTOUCH_SERVICES_AFTER=90` delays service work until boot settles. USB socket location is reported by an event. `lighttouch guest SOCKET` lists installed apps; `lighttouch guest SOCKET crash LocalMusic` retrieves the latest matching crash report.

## Running the signed Foundation contract binaries

Typed LightTouch guest commands do not expose arbitrary executable spawn. The bundled QEMU engine has generic guest-agent QOM properties (`agent-request`, `agent-result`, `agent-status`, `agent-cancel`) on `/machine`. The upstream [agent protocol](https://github.com/samhenrigold/qemu-ios/blob/main/contrib/it-agent/README.md) documents file transfer and shell-free `spawn`; this is source-confirmed but must be probed on the actual bundled agent with `ping` before use.

The standalone route is `firmwarekit oneshot LightTouch <QEMU arguments>`, adding `-qmp unix:/abs/private/qmp.sock,server=on,wait=off`. Use a private Unix socket. Preserve the prepared device's exact boot arguments: `-M n88,kboot=BASE/kboot.bin,nand=BASE/nand,nand-overlay=STATE/nand,nor-rw=STATE/nor.bin,die-id=WORD:WORD,baseband=on`, plus allowed identity options from `device.lock.json`. Identity words come from `base/identity.json`. Preparation bakes `it_boot` and the seed guest package into the system volume, so first boot needs no separate offer. High-level runtime can generate `guest-package=STATE/work/guest-offer` for updates; do not invent that directory. Other arguments used by the preparer include `-accel tcg,cross-page-chain=on,indirect-cache=on -display none -monitor none -no-reboot -audio driver=none -serial file:/abs/serial.log`. Exact argv is defined by [Storage.cpp](https://github.com/blake-lucas/LightTouch/blob/v0.0.15/Portable/src/Storage.cpp) and the preparation [boot implementation](https://github.com/blake-lucas/LightTouch/blob/v0.0.15/crates/lighttouch-firmware/src/boot.rs).

The repository driver `python3 tools/run_emulator_tests.py --prepared toolchain/emulator/prepared/n88ap-10B500` implements this route, refuses an unsealed output, preserves the base with separate writable state, disables Wi-Fi for the fixture tests, and writes `build/emulator-report.json`. Start it only after FirmwareKit emitted `done` and exited successfully. This driver must itself be runtime-qualified; its existence is not a passed emulator test.

If the current smoke IPA is also installed, add `--smoke-bundle org.localmusic.legacy.smoke --smoke-seconds 180`. The driver retrieves its actual `Documents/runtime-smoke.json`, checks progressive playback/seek/Range, artwork and Keychain fixture results, and preserves `build/emulator-state/runtime-smoke.json` plus a screenshot. Preinstalled containers use FirmwareKit's deterministic UUID; USB-installed containers are resolved from the MobileInstallation cache. Test flags require actual results, while VM lifecycle is independent: the guest remains running afterwards. An unsealed experiment always remains `UNSEALED_NOT_QUALIFIED`, even when individual native assertions pass. Separate fields retain partial successes when another stage fails.

After the QMP greeting, negotiate `qmp_capabilities`. Requests:

```json
{"execute":"qom-get","arguments":{"path":"/machine","property":"agent-status"}}
{"execute":"qom-set","arguments":{"path":"/machine","property":"agent-request","value":"1 ping \n"}}
{"execute":"qom-get","arguments":{"path":"/machine","property":"agent-result"}}
```

Request string format is `ID OP ARGUMENTS\nBASE64_BODY`; response string is `ID STATUS\nBASE64_OUTPUT`. Poll until the matching ID appears, bound the wait, and decode output. `ping` reports supported operations. Status zero is success; spawn status is the child exit status; negative values are errno failures.

For a test executable, send `put /var/tmp/NAME 755` with the file bytes as base64 body. Large binaries need `putpart OFFSET FINAL MODE PATH`, chunks of at most 128 KiB, sequential offsets and `FINAL=1` on the last chunk. Probe support first: requests are capped at 256 KiB. Then `spawn` with empty argument text and a base64 body containing the **NUL-terminated argv**, for example `b"/var/tmp/LocalMusicRulesTests\0"`. No shell is involved. Collect every test's stdout/stderr and status, preserving the build manifest. The agent caps output around 1 MiB and child lifetime around 60 seconds. Use agent `get`/`getrange` for smoke-test report files. Agent `launch` can start the installed UIKit smoke app; `frontmost` checks launch. This needs no iOS SSH service or network credentials.

Generic QMP `screendump` can be tried with the raw engine, but the high-level screenshot API is the source-confirmed primary path. Do not assume this release enables VNC or the portable debug-QMP frontend flag: the latter is disabled in release builds. A raw-engine QMP option is separate from that frontend feature.

## Acceptance and what the emulator can establish

Required evidence is: successful preparation; iOS version/device identity; SpringBoard readiness; installed bundle list; application frontmost and screenshot; all signed contract binary exit statuses/output; UIKit smoke report proving real Keychain and progressive AVPlayer behavior (play before final chunk, seek/range, completion, cancellation). Shutdown/reboot persistence qualification is deferred until the user separately requests that lifecycle operation. Use no real OAuth token and no external music service for these tests. The smoke fixture supplies local media.

`--no-audio` disables the host sink. It can still exercise AVPlayer state, time advancement and decoding, but establishes no audible playback. Upstream audio support claims vary by device; the 3GS uses the S5L8930 I2S model, so the older iPod model's `IT_I2S_DUMP` variable must not be assumed to work. A working guest does not establish physical 3GS speaker/headphone routing, battery use, memory pressure or speed. Nested translation in this x86_64 Lima VM on Apple Silicon also makes emulator timing unsuitable as a physical performance benchmark. Record these limits explicitly alongside passed runtime checks.

## Frozen application/profile postboot queue

The following artifacts were built and hash-checked on 2026-11-27. The profile
shares the final release's complete core source/resource SHA map and adds only
`tests/ios/ResourceSampler.m`; its bundle identifier, executable and container
are separate. None of this table establishes a guest launch or resource result.

| Purpose | IPA | Bundle ID | SHA256 |
|---|---|---|---|
| Final application UI/auth QA | `build/LocalMusic.ipa` | `org.localmusic.legacy` | `18a47f07f7b97696c0fb27a0ac584964b5757c7084cd49a1fbcfeccc8bbcaa07` |
| Production resource profiling | `build/profile/LocalMusicProfile.ipa` | `org.localmusic.legacy.profile` | `0d836d24a336ab2299709c9ced0144c07d57291b9dd4647caacf0ff091b7a923` |
| Isolated 20-switch UIKit/MP3/resource benchmark | `build/runtime-smoke-profile/LocalMusicSmokeProfile.ipa` | `org.localmusic.legacy.smoke.profile` | `86d71ddb9e95d30c78e4db56d33ff2430e86dabebed5ccb15228e121892fb9fa` |

The current experimental driver owns its QMP socket exclusively. Do not open a
second client, launch another QEMU, issue guest requests during its native test
stage, or treat an unsealed preparation as qualified. Install these IPAs through
the already documented preparation/private USB installation route after the
owner declares the guest/UI stage ready. The queue does not execute by itself.

For the profile benchmark, the existing driver's old initial-playback success
condition is insufficient: it can become true before the 20-switch scenario.
Use the helpers below **inside the driver that already owns `qmp`**, after a
qualified boot and installation. The helpers neither connect nor launch QEMU.
They use the source-confirmed `get path` and `getrange offset length path`
protocol from the upstream agent README. `getrange` handles CSV snapshots above
the agent's one-shot 1 MiB limit in bounded 128 KiB chunks, up to the sampler's
2 MiB cap. Every request is serialized on the same QMP object.

```python
from collect_profile_resources import (
    snapshot_profile_files, wait_profile_benchmark,
    collect_profile_resources, benchmark_passed,
)

bundle = 'org.localmusic.legacy.smoke.profile'
before = snapshot_profile_files(qmp, bundle)
status, output = qmp.agent('launch', bundle, timeout=35)
if status != 0:
    raise RuntimeError('Profile launch failed')
smoke = wait_profile_benchmark(
    qmp, bundle, host_timeout=900,
    previous_report_sha256=before['runtime-smoke.json'],
)
evidence = collect_profile_resources(
    qmp, bundle, ROOT / 'build/emulator-state/profile-smoke',
    require_benchmark=True,
    previous_csv_sha256=before['resource.csv'],
)
if not benchmark_passed(smoke) or not evidence['functional_benchmark_passed']:
    raise RuntimeError('Profile benchmark failed; raw evidence was preserved')
```

Use a new process/fresh boot for a repeated benchmark. Merely bringing an already
finished app to the front does not restart its stopped benchmark timer. The
pre-launch hashes prevent a stale completed JSON report or unchanged CSV from
passing as a new execution. A host wait budget of 900 seconds is distinct from
the fixture's explicit 210 **guest-second** deadline. Timeouts and app errors
remain failures; the helpers never replay guest commands automatically.

The collector preserves `resource.csv`, the guest's `resource-summary.json`,
`runtime-smoke.json`, derived `resource-analysis.json` and `collection.json`.
A partial/truncated CSV or read error leaves `collection_complete=false`; a failed
functional scenario remains `PARTIAL_OR_FAILED`. Missing Mach counters are
reported through `resource_counters_available/resource_measurement_complete`,
not filled with fabricated zero measurements. File transfer success alone is
not successful profiling or a performance verdict.

Re-run the offline summary independently with:

```sh
python3 tools/summarize_resources.py \
  build/emulator-state/profile-smoke/resource.csv \
  --output build/emulator-state/profile-smoke/resource-analysis.json
```

For `org.localmusic.legacy.profile`, record manual scenario markers described in
`RESOURCE_TEST_PLAN.md`, then call `collect_profile_resources` with that bundle
and `require_benchmark=False` from the same existing owner. Its raw reports are
in its own Documents container; do not substitute results from the smoke bundle.
Smoke profile metadata has `fixture_transport=true`: its external HTTPS is a
synthetic fixture, so these measurements **do not include mbedTLS handshake CPU**.
Host QEMU RSS/CPU belongs in a separate driver report. No data has yet been
collected by these instructions; native/runtime and resource results must be
recorded after actual execution.


### Installing into an already running guest

Read-only inspection of pinned LightTouch v0.0.15 confirms that installation
uses its private USB/usbmux bridge, AFC and `com.apple.mobile.installation_proxy`.
The generic QMP `it_agent` operations do not include an install command.
`lighttouch guest SOCKET` lists the target/apps and optionally retrieves a crash;
it does not accept an install action. `lighttouch run RECORD --install IPA`
starts a run and must not be used to attach to the currently owned VM.

With an **existing** running bridge, a small caller of the pinned Rust crates
can perform the supported attach path without restarting QEMU:

```rust
let mut guest = lighttouch_services::apps::Guest::connect(
    existing_mux_socket, std::time::Duration::from_secs(120))?;
let target = guest.target()?;
let info = lighttouch_catalog::ipa::prepare(source_ipa, temporary_copy, &target)?;
let installed = guest.install(
    temporary_copy, &info.bundle_id, Some(info.unpacked), &mut |_| true)?;
assert_eq!(installed.bundle_id, info.bundle_id);
```

This is a source-level recipe, not an implemented CLI or a completed live
installation. The current driver owner must first establish whether its VM
already has the bridge; the QMP socket is not a usbmux socket. Do not start a
second VM or change a mounted live NAND to work around a missing bridge.
`apps.rs` stages the IPA under AFC `PublicStaging`, checks free space of at least
`2 * IPA bytes + 16 MiB`, submits an `Install` plist with `PackagePath` and empty
`ClientOptions`, waits for `Complete`, then confirms the bundle with `Browse`
and removes the staged package. The source references are
`crates/lighttouch/src/cli.rs:74`,
`crates/lighttouch-services/src/apps.rs:267` and
`crates/lighttouch-services/src/instproxy.rs:60` under the pinned source tree.


### VM-only private-framework installer fallback

When a running raw guest has no USB bridge, the separately signed diagnostic
`build/guest-installer/LocalMusicGuestInstaller` can ask the guest's own
MobileInstallation framework to install an already uploaded IPA. It is not part
of either application. Build it with `python3 tools/build_guest_installer.py`.
The ABI is documented by the implementing authors' primary source:
[AppSync appinst, iOS 5–7 branch](https://github.com/akemin-dayo/AppSync/blob/master/appinst/appinst.m)
and [MobileInstallation reversed header](https://github.com/davidmurray/ios-reversed-headers/blob/master/MobileInstallation/MobileInstallation.h).
These are reverse-engineered interfaces, not a supported Apple SDK contract.

The existing driver owner may upload the helper mode 0755 and the chosen IPA
mode 0644 under `/var/tmp`, using the already documented bounded `putpart`
protocol, then spawn NUL-separated argv:

```python
argv = b"/var/tmp/LocalMusicGuestInstaller\0/var/tmp/LocalMusicSmokeProfile.ipa\0"
status, output = qmp.agent("spawn", "", argv, timeout=75)
```

The helper accepts one flat `/var/tmp/[A-Za-z0-9_-]+.ipa` path, a regular
non-symlink file between 22 bytes and 16 MiB, with a ZIP local-header signature.
It uses only `dlopen`, `dlsym` and the four-argument install API; the entitlement
is `com.apple.private.mobileinstall.allowedSPI = [Install]`. It sets a 45-second
process alarm and emits bounded status JSON. Exit codes are 2 invalid path,
3 invalid file, 4 unavailable framework, 5 unavailable symbol, 6 returned API or
callback error, and 124 timeout. Successful API return exits zero but all helper
reports retain `installed_verified=false`: installation requires independent
bundle/cache/binary evidence and launch by the owner. No cache entry is ever
written by this helper. The API may consume the uploaded IPA. A timeout leaves
the installation outcome unknown; inspect before retrying and preserve output.

The initial helper SHA-256 is
`4d0ce7a306987065d6b25b4962339a3161906eeb09dfe4e094a1855dc97ceb17`;
`build/guest-installer/manifest.json` records source hashes and limitations.
Its ARMv7 compile and SHA-1/SHA-256 CodeDirectory page validation succeeded;
**the helper has not yet been executed on iOS**.
