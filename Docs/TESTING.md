# Verification strategy

## Local tests
- Portable Swift MonitorMathTests: identity/LUT parser, finite-domain validation, 65-point LUT resampling, input range/BOM, chroma key, Rec.709 luma, histogram conservation, zebra, peaking, 180 deterministic random frames, four scopes.
- CameraQRTests: synthetic Sony W01 short/full SSID, standard Wi-Fi QR, malformed/oversize input. No real camera Wi-Fi secrets in fixtures.
- CameraWireTests: typed PTP commands, exact-model gating, original real ZV-E10 firmware 2.00 public capture replay, v200/300 property decoder, JPEG slicing, multi-packet transaction, wrong IDs, truncated/error data, 5000 deterministic malformed inputs.
- MonitorGeometryTests: aspect fit, crop, desqueeze, inverse tap math, iPhone 13/15 Pro logical portrait/landscape (including safe-area style sizes) and malformed dimensions.
- Native Swift syntax parse Release and DEBUG; Xcode project and scheme structural validation.
- Independent QA reviewed stale frames, cancellation/epoch races, accidental camera writes, capture destination, overlay/record synchronization, import races and repeated IPA archive integrity. Fixes are included.

## macOS/Simulator
- GitHub Actions with current available Xcode SDK: build Release generic iOS, verify actual app executable and IPA ZIP, build Debug UI with separate synthetic test chart only in DEBUG.
- Simulator tests rotate the live app portrait/landscape, open and toggle Zebra and False Color, select Waveform, exercise LUT controls and settings, capture screenshots, verify DEMO state and disabled remote camera operations. Select iPhone 15 Pro / iPhone 13 if installed, otherwise report actual selected simulator.
- Simulator does not validate real USB accessory, Wi-Fi camera pairing, or physical GPU/thermal performance.

## Verified native baseline
- GitHub Actions run #4 (commit `fbc0179`) succeeded using Xcode 26.6 / iPhoneOS SDK 26.5. 575 + 51 + 1,924 = 2,550 assertions, plus 1,866 truncated descriptors and 5,000 malformed packet cases.
- iPhone 17 Pro simulator iOS 26.5: 1 expanded XCTest, 0 failures; raw run #4 application landscape screenshot had an orientation/crop artifact despite geometry checks passing. A focused full-screen capture and geometry evidence distinguish the two paths. The optional FRAMEPILOT_LANDSCAPE_ONLY=1 selector runs only that diagnostic; default CI retains the full expanded smoke test.
- Release IPA is an actual unsigned arm64 iPhoneOS application (minimum iOS 17), not a simulator binary. The actual iOS 27 SDK was unavailable.
- Results and artifacts: https://github.com/Synonym6/FramePilot/actions/runs/52607660428

## Smartphone Connection (0.2.0)
- Verify QR scan and already-connected fallback on physical iPhone, with/without Hotspot Configuration entitlement; do not log or publish payload.
- Discover direct Wi-Fi camera address, validate first-generation Sony identity, check D278 URL/framing and actual incoming JPEG size and FPS. No speculative camera controls in smartphone profile.
- A successful QR parse and PTP connection do not establish that the camera delivered its live feed.

## Physical test report: 0.2.0
- User confirmed USB connected and started successfully on his iPhone with original ZV-E10.
- Manual connection to the Sony DIRECT Wi-Fi network succeeded at the OS network level, but FramePilot's address discovery returned no Sony network. Correct discovery and verify actual live frames, not only Wi-Fi association.
- Long ISO selector could not be scrolled, and a selection could require repeated taps. Reproduce in a separate DEBUG-only fixture, check full list scrolling, first-tap selection and consecutive step changes at both bounds.
- 0.3.0 must not regress USB while resolving the two reported issues.

## Physical validation after signing on iPhone 15 Pro and iPhone 13
1. Install the signed IPA with the existing sideload method and confirm launch. Check privacy prompts and permissions; deny them once and verify graceful handling.
2. Camera PC Remote over USB-C (iPhone 15 Pro) or Wi-Fi. Test connection/reconnect/sleep, stale frame, permission denied, wrong endpoint, disconnect during control.
3. Check actual native dimensions/FPS and 10+ min latency/memory/heat while shooting; no artificial upscaling. Compare USB and Wi-Fi. iPhone 13: use Wi-Fi first; Lightning requires suitable adapter.
4. Confirm controls read current Sony values, button/record start/stop read back actual state. Test on SD without changing save destination automatically.
5. Test LUT with grayscale/colour chart, identity and Sony log-to-Rec709 .cube; compare bypass. Check zebra threshold on known luma, peaking on edge, custom guides, waveforms, vectorscope, desqueeze and inspector.
6. Test monitor MP4 with/without optional mic, sharing and playback, switch camera mode, disconnect during clip, return from background.
7. Test actual physical tiny/landscape safe-area use, accessibility, Dynamic Type and rotation. File sharing and import should work offline with downloaded LUTs.
8. Any failed camera capability stays off; collect camera protocol diagnostics and correct from real evidence.

## What cannot be inferred
Passed portable tests alone do not establish native SDK compilation. Native compilation and passing simulator tests do not establish actual camera interoperability, frame rate on a particular physical iPhone, signing success, or full feature parity with unsupported watch/accessory/content/OSD interfaces.
