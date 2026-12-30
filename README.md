# FramePilot — Sony field monitor

**Independent, open-source native iOS field-monitor project**, specifically for the first-generation Sony ZV-E10. It does not contain Sony or Monitor+ proprietary source code, does not require an account, and does not change camera firmware.

**Status:** native iOS release build and simulator-tested development preview. A tester installed FramePilot 0.2.0 on a physical iPhone and confirmed a USB connection to the first-generation ZV-E10. Camera Wi-Fi discovery failed in the same test; 0.3.0 addresses the discovery and numeric-control UI issues. A passing simulator test is not proof of Sony hardware interoperability. See [feature matrix](Docs/FEATURES.md), [testing plan](Docs/TESTING.md), and [protocol provenance](FramePilot/Camera/Reference/PROVENANCE.md).

## What it does

- USB-C PTP via Apple's ImageCaptureCore, and Wi-Fi Direct / local PTP-IP with an explicit local camera IP. Original-camera identity is checked before any Sony commands.
- Receives the native original camera Live View JPEG stream; reports real dimensions and incoming FPS. No 4K/60 marketing promise, no upscaling presented as extra camera quality.
- Exposure controls, battery, autofocus, touch AF and relative focus steps, camera shutter and movie REC **only if the camera actually advertises the relevant controls**. Read-only legacy mode is deliberately conservative.
- Zebra with adjustable range, False Color with legend, Focus Peaking, RGB/luma histogram, waveform, RGB parade, vectorscope; pre/post-LUT scopes, status and stale-frame feedback.
- Local library of up to 16 imported standard 3D .cube LUTs (2–65 points, DOMAIN_MIN/MAX or LUT_3D_INPUT_RANGE), intensity, bypass. Uses an explicit display-oriented color space and resamples LUT to device filter limit if needed. No in-camera LUT write.
- Framing guides, anamorphic desqueeze, zoom, pixel inspector, reference image overlay, green-screen chroma key, interface lock.
- Local monitoring-feed MP4 recording/preview/share, optional microphone audio with explicit opt-in; separate from actual high-resolution movie recording on the camera.

## Подключение (ZV-E10 первого поколения)

### Новый режим «Подключение к смартфону» (0.2.0)

1. На Sony включи Сеть → Подкл. смартфона → Соединение.
2. В FramePilot выбери «Подключение по QR» и отсканируй QR на камере. При разрешённой Hotspot Configuration iOS спросит, можно ли подключиться к сети камеры. Если подпись приложения не даёт entitlement (обычная бесплатная установка IPA использует fallback), выбери сеть DIRECT в настройках Wi‑Fi, вставь пароль, скопированный из QR, и вернись в приложение. Можно сразу подключиться к сети Sony вручную, затем нажать «Я уже подключён к Wi-Fi камеры».
3. FramePilot определит локальный адрес камеры, проверит модель и откроет PTP/IP + HTTP Live View. Исходный поток 640×424 был независимо подтверждён для ZV-E10/2.02 в открытом проекте [RawLab](https://github.com/dancancer/RawLab/blob/development/docs/design/camera-transfer/wireless-tethering.md); FramePilot ещё должен быть проверен на реальной камере в этом режиме.
4. Если автоматическое определение не удалось, открой «Указать IP камеры вручную» в разделе подключения смартфона. На iPhone в настройках Wi-Fi в сведениях о DIRECT-сети обычно указан IPv4 маршрутизатора. Это отдельный вариант, не PC Remote.
5. В смартфонном режиме доступны инструменты мониторинга и поддерживаемые значения камеры; удалённые команды изменения настроек/записи пока отключены, пока их поведение не подтверждено на реальном ZV-E10. USB и ручной IP (PC Remote) сохранены ниже.

Для собственной подписи Xcode с разрешённым профилем можно включить Hotspot Configuration (`FramePilot/HotspotConfiguration.entitlements`). Обычный unsigned IPA не требует этого entitlement: профиль без возможности автоприсоединения поддерживает ручной Wi-Fi fallback.

### USB / Wi-Fi PC Remote (прежний способ)

1. На камере: Network → Smartphone Connect → Smartphone Connection **Off**; Network → PC Remote Function → PC Remote **On**.
2. **USB:** выбери PC Remote Cnct Method → USB; используй USB-C кабель с передачей данных. На iPhone 15 Pro разреши доступ камеры/управление/содержимое по запросу iOS. На Lightning iPhone 13 потребуется совместимый USB Camera Adapter с достаточным питанием; рекомендуемый первый тест — Wi-Fi.
3. **Wi-Fi Direct:** PC Remote Cnct Method → Wi-Fi Direct; открой Wi-Fi Direct Info., подключись в настройках iPhone к указанной сети камеры. В FramePilot введи её локальный IPv4 (проверь адрес роутера в свойствах Wi-Fi). Разреши доступ к локальной сети. Wi-Fi Access Point требует настоящего сопряжения с камерой.
4. Для фотографирования с телефона установи Still Img. Save Dest. → **Camera Only**. Запись оригинального видео всегда идёт на SD-карту камеры.
5. Если соединение не проходит, перейди в «Диагностика», проверь режим камеры и разрешения. Не сбрасывай прошивку или настройки наугад.

## Building

Requirements: a Mac with current Xcode and iPhoneOS SDK; Python 3 to regenerate the checked-in Xcode project. Deployment target iOS 17. The 0.1.0 baseline passed Xcode 26.6 with iPhoneOS SDK 26.5. The 0.2.0 build passed on Xcode 26.6 / iPhoneOS SDK 26.5. An Xcode 27 job could not acquire a runner, so SDK 27 verification remains pending. CI now supports the standard free macOS Intel runner (cross-compiling a device ARM64 binary), optional ARM/Xcode 27 runners, and a separately scheduled Linux portable test job. The app is designed for iPhone 13 and 15 Pro; sustained performance and Wi-Fi interoperability still require physical tests.

    ./Scripts/build-unsigned.sh

This produces dist/FramePilot-unsigned.ipa only after a genuine iPhoneOS build. The unsigned IPA needs a valid user-controlled iOS signing workflow (e.g. the user's existing sideload tool). Never bypass iOS security or use another person's signing certificate. A source ZIP is not an IPA.

The public GitHub Actions workflow runs portable Swift tests, creates a device IPA, then tests the Debug app in the available iPhone Simulator. Debug test pattern is explicitly marked as synthetic; it is not present in the Release app.

[Native CI run #4](https://github.com/Synonym6/FramePilot/actions/runs/52607660428) passed: 575 image-math, 51 protocol and 1,924 layout assertions; 1,866 truncated descriptors and 5,000 malformed packet cases; successful unsigned ARM64 iPhoneOS IPA and one expanded XCTest (zero failures) on an iPhone 17 Pro simulator with iOS 26.5. The test exercised Zebra, False Color, Waveform, the LUT import affordance, settings and live portrait/landscape rotation. A separate focused full-display screenshot and geometry check distinguishes XCTest screenshot orientation artifacts from actual layout problems; the default workflow retains the expanded test. [Run #7](https://github.com/Synonym6/FramePilot/actions/runs/52621309299) passed all three expanded simulator tests on iOS 26.5. A user confirmed USB operation with a real ZV-E10. Smartphone Wi-Fi, actual camera setting readback and sustained monitor performance remain hardware tests.

## 0.3.0–0.3.5 changes
- 0.3.5 addresses W15 FRAME-FORMAT observed on a physical first-generation ZV-E10 in smartphone mode. Wireless live view requires another real-camera test.
- Camera settings open in independently scrolling selection sheets. One tap selects the advertised value; step arrows use the actual camera list and wait for confirmation. No synthetic exposure values in Release.
- 0.3.4 avoids an unnecessary Core Image readback for ordinary CG-backed exposure/scope samples, retaining the shared sRGB RGBA conversion, thermal limits, and LUT/orientation fallback. The overlay must belong to the current settings generation; stale images remain marked. Native raster parity and actual false-color display tests guard the optimization.
- 0.3.3 makes tool and settings toggle rows a single full-size touch target while retaining the platform switch appearance and accessibility representation. This addresses missed native switch touches observed in iOS 26.5 UI tests.
- 0.3.2 adds privacy-safe Wi-Fi diagnostic stages W00–W16 and numeric errors, so a failed physical connection can be distinguished from QR, routing, session or frame issues. A diagnostic can be copied locally without the QR password.
- 0.3.1 follows the original ZV-E10 Smartphone Connection session order (identity before opening session, transaction zero, legacy initialization delay), based on independently documented hardware behavior. The USB transport remains unchanged.
- Wi-Fi candidate selection follows the active local interface and gateway, without arbitrary network scans. A manual smartphone-mode address remains separate from PC Remote.
- LUT imports no longer block the preview queue; failed imports preserve a working LUT, and inactive copies can be removed after confirmation. The most recent saved monitor clip can be reopened after relaunch.
- Device IPA now undergoes platform and bundle verification before artifact upload.

## Testing

    bash Scripts/test-core.sh

    swiftc -O FramePilot/Processing/MonitorMath.swift Tests/MonitorMathTests.swift -o /tmp/framepilot-math
    /tmp/framepilot-math
    swiftc -O FramePilot/Camera/CameraWire.swift Tests/CameraWireTests.swift -o /tmp/framepilot-wire
    /tmp/framepilot-wire
    swiftc -O FramePilot/UI/MonitorGeometry.swift Tests/MonitorGeometryTests.swift -o /tmp/framepilot-geometry
    /tmp/framepilot-geometry

The feature matrix separates locally implemented tools, hardware-dependent commands, and intentionally unsupported model features. See [LICENSE](LICENSE), [provenance](FramePilot/Camera/Reference/PROVENANCE.md).

FramePilot is not affiliated with Sony or Monitor+.
