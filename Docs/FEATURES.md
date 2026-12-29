# FramePilot: capability matrix

Based on the [Monitor+ official capability list](https://monitorplus.cc/) and [camera matrix](https://monitorplus.cc/docs/general/camera-compatibility-and-capability/), Sony's [PC Remote instructions](https://helpguide.sony.net/ilc/2070/v1/en/contents/TP0002392805.html), [Camera Remote Command](https://support.d-imaging.sony.co.jp/app/cameraremotecommand/en/index.html), and hardware observations in [provenance](../FramePilot/Camera/Reference/PROVENANCE.md).

As of 2026-12-29, Monitor+'s own compatibility table lists the original ZV-E10 for wired and wireless, Live View and changing settings/AF; it explicitly lists no camera content access. The project still aims at independent, open-source use and a transparent feature set.

| Capability | FramePilot implementation | Validation / limit |
|---|---|---|
| Live View USB | ImageCaptureCore PTP, exact model recognition, actual JPEG | Protocol replay, Apple SDK/native iPhone still needed |
| Wireless | Local TCP PTP/IP, command/events, manual IP, camera pairing | Packet fixtures, real paired ZV-E10 still needed |
| Max image quality | Native incoming JPEG dimensions; no preview downsample unless measuring scopes | No 4K/60 guarantee; camera owns resolution; no unverified D26A write |
| Exposure / WB / AF | Native advertised PTP3 properties, typed writes/readback | Depends on camera firmware/mode; older v200 mode conservatively reads options only |
| Capture and REC | Camera-only SD save safeguard, advertised shutter/movie controls | Physical lens/card/camera must confirm |
| Touch AF | Gated by D2E4 + D284; normalized tap mapping | Coordinates derived from protocol references; real ZV-E10 must validate |
| Focus puller | Conditional relative manual focus steps | No verified absolute A/B position feedback on this model; not a calibrated cinema puller |
| Camera OSD | Native app status/metadata from camera | Not proprietary camera OSD raster, not verified and not sent |
| Content access | No card browsing/removal/download | Original ZV-E10 does not support concurrent content access in Monitor+ matrix |
| Zebra | Adjustable normalized JPEG luminance range | Portable Swift masks tested; not sensor/RAW IRE |
| False Color | Nine exposure bands with visual legend | Synthetic ramp tested |
| Peaking | Luma-gradient edge detection and adjustable threshold | Flat/edge tests pass; monitor image only |
| Histogram | RGB + luma, 256 bins | Conservation tests |
| Waveform & RGB parade | Pixel-density luma/RGB scopes | Portable scope tests |
| Vectorscope | Rec.709-style Cb/Cr scatter | Portable test; not calibrated SDI legal-range vectorscope |
| LUT | Local 16-LUT library, import 3D .cube 2–65 point, domain remapping, intensity/bypass, cache | Parser/resampling tested; actual Core Image GPU color verification still needed; 1D shapers unsupported |
| Guides / desqueeze / magnifier | Aspect guides, thirds, 1–2x desqueeze, 1–4x zoom | 1924 layout/tap assertions on Linux Swift. Native screenshot pending |
| Inspector | Color and displayed luminance sample on fresh processed frame | UI integration requires simulator |
| Chroma key / overlay | Green key with feather, imported reference and opacity | Chroma cube tested; native rendering pending |
| Lock | Disable controls / keep focus on monitoring | Native UI smoke test planned |
| Record/playback live feed | AVAssetWriter MP4, optional opt-in microphone + local mux, preview/share | Native AVFoundation validation pending; not camera original footage |
| Watch extension | Not included in first deliverable | Requires separate watchOS build, compatible Apple Watch and physical testing |
| Tilta Nucleus accessory | Not included | Accessory unavailable; independent protocol support required |
| iPad UVC/HDMI capture card | Not the selected iPhone/PC Remote pathway | No false UVC support on iPhone; actual device/SDK dependency |

The app never pretends that local tools run on the camera. It modifies the display only, except for explicit remote commands confirmed against camera-advertised capability and state.
