# Opal C1 feature audit

Camera Composer uses the stock physical Opal C1 video feed and the camera's standard USB controls. Keep that feed available in meeting apps. A focus operation can use the local preview briefly and leave the confirmed lens position in the camera. Treat retention across USB resets or loss of power separately from retention across a normal app quit.

## Sources and active pipelines

| Project | Reviewed source | Path from the sensor to meeting apps |
| --- | --- | --- |
| Camera Composer | [Hardware controls and local preview](https://github.com/lunaroja/camera-composer/commit/b587ea44bac3701f1689a774759f716d77be2443) | Stock firmware provides the physical UVC feed. AVFoundation provides a local preview and releases it when another app takes the camera. Standard USB requests adjust the device independently of the preview. |
| Open Opal | [17a8616](https://github.com/alii/open-opal/tree/17a8616f211fff1a40b75db04dcfc1667fefe396), [bridge](https://github.com/alii/open-opal/blob/17a8616f211fff1a40b75db04dcfc1667fefe396/Sources/OpalBridge/OpalBridge.cpp), [technical notes](https://github.com/alii/open-opal/blob/17a8616f211fff1a40b75db04dcfc1667fefe396/TECHNICAL.md) | Boots DepthAI into camera RAM. The sensor sends frames and metadata to the host over XLink. The app renders the preview and supplies an optional Core Media I/O virtual camera. Normal shutdown restores stock firmware. |
| C1 Tune | [0ffd800](https://github.com/ryankirkman/c1-tune/tree/0ffd800948ddff28aa0bda7ec0f28e659628333d), [camera settings](https://github.com/ryankirkman/c1-tune/blob/0ffd800948ddff28aa0bda7ec0f28e659628333d/Sources/CameraSettings.swift), [session](https://github.com/ryankirkman/c1-tune/blob/0ffd800948ddff28aa0bda7ec0f28e659628333d/Sources/OpalSession.swift) | Boots DepthAI into camera RAM, then connects the ISP directly to a UVC node. A host watchdog keeps the replacement runtime active. The private compatibility experiment reached the physical UVC endpoint on stock firmware revision 4.10 but intermittently timed out at sensor startup. Normal shutdown restores the stock endpoint. |

The two upstream trees informed the feature comparison. This implementation uses Camera Composer's existing code and public Apple and USB APIs. Open Opal declares MIT in its README. A license declaration was absent in the reviewed C1 Tune tree. [Open Opal README](https://github.com/alii/open-opal/blob/17a8616f211fff1a40b75db04dcfc1667fefe396/README.md) · [C1 Tune tree](https://github.com/ryankirkman/c1-tune/tree/0ffd800948ddff28aa0bda7ec0f28e659628333d)

## Feature comparison

| Feature | Open Opal | C1 Tune | Camera Composer on stock firmware |
| --- | --- | --- | --- |
| Lens focus | Manual position, continuous and one-shot modes, tap region, trigger, lens travel limits and optional subject-following. Uses camera-side autofocus and full sensor coordinates. | Manual lens position and continuous autofocus. | Manual and continuous were already available. Click-to-focus measures contrast in the clicked region of the local preview, drives the stock manual lens control and holds the confirmed position. Native focus point and UVC region-of-interest controls were unavailable on the tested stock C1. Tracking and firmware-enforced travel limits remain unverified. |
| Exposure | Manual shutter and ISO, auto exposure bias and lock, optional face metering and low-light assist. | Manual shutter and ISO, auto exposure bias. | Stock exposure mode, shutter, gain and backlight compensation are already exposed where supported. Stock UVC gain and DepthAI ISO are different scales. Firmware exposure bias and lock are unavailable through the tested stock interface. |
| Color and processing | Manual and preset white balance, automatic lock, brightness, contrast, saturation, sharpness, luma/chroma denoise and host shadow lift. | Manual/auto white balance, levels and luma/chroma denoise. | Existing standard controls and capability-gated **Hue**. Hue visibly changed the independent physical video feed. Manufacturer tuning files, automatic white balance lock and separate luma/chroma denoise require another device interface. |
| Anti-flicker | Off, 50 Hz, 60 Hz, Auto via DepthAI. | Same four choices via DepthAI. | Already offered from the stock camera's advertised UVC range. |
| Live measurements | Per-frame lens position, shutter, ISO and white balance from DepthAI, plus FPS, link speed, latencies and renderer diagnostics. | Hardware status and stored settings. No live automatic values. | Stock USB readback already works. Automatic-mode values can be fixed or missing. Frame metadata from Open Opal has no equivalent path through the tested stock endpoint. |
| Resolution and field of view | 720p/1080p/4K from a 4K sensor mode, with in-device ISP scaling for lower resolutions. | 1080p physical UVC from the 4K sensor mode with stepped 1–2× ISP scaling and panning of the crop. | The tested stock connection enumerated 1280×720 at 30 fps. The stock zoom selector accepted an endpoint change and echoed it back. Comparison of fixed scene edges during live capture showed no corresponding crop change. Keep zoom hidden on this C1. A larger output or preview does not establish a wider field of view. Compare using fixed scene edges and the same mount. |
| Rotation and mirroring | ISP orientation and local preview mirroring. | 180° ISP flip for an upside-down mount. | Stock firmware corrects its sensor orientation. A local transform would only change the preview. The audited ISP controls need the replacement pipeline. |
| Microphone | No microphone controls in the reviewed capture bridge. | RAM-pipeline mic enable, front-pair input, fixed gain and experimental on-device AGC. | The selected stock C1's matching USB audio input offers **Mute microphone** and **Input level** through Core Audio. The audio device is paired by its USB serial field. Camera Composer does not open an audio stream or change the default input. |
| Bokeh, face analysis and effects | Vision segmentation, Metal compositing, optional monocular depth and virtual-camera delivery. | No host-rendered effects. | Meeting-app effects stay with the meeting app. The stock physical output needs no virtual camera, ML model or continuous host processing. |
| Workflow and lifecycle | Menu panel, preview freeze, model and rendering settings, saved controls, reconnect, tuning, demand-based launcher and extension management. | Menu preview, CLI updates, saved settings, login item, USB reconnect and runtime watchdog. | Existing camera picker, menu controls, preview pause, focus check, presets, readback and reconnect restoration. The stock implementation adds no startup service, USB reboot, firmware dependency or extension. |

[USB-IF UVC specification](https://www.usb.org/document-library/video-class-v15-document-set) · [Apple USB audio device identity and preference storage](https://developer.apple.com/documentation/technotes/tn3190-usb-audio-device-design-considerations) · [Opal firmware release notes](https://op.al/composer)

## Stock hardware validation

- **Click-to-focus.** The stock lens reported a narrower effective range than its advertised UVC range. One low request was clamped, which explained the first scan failure. The final search skips unconfirmed positions and starts near the current setting. A click on a foreground subject held the already-sharp position. With the starting position moved away, a click on a fixed background edge selected a different position. A separate USB read after normal quit confirmed the selected position remained in the camera.
- **Hue and microphone.** Hue visibly changed the stock physical feed in Photo Booth. Hue, microphone mute and input level were changed through the signed app and independently read back after it quit. Core Audio rounded the microphone input level to a supported step. The test restored the original settings.

## Hardware scope

The stock C1 under test was an IMX582 unit showing the USB release field for 4.10. The results describe that unit and connection. The vendor-defined descriptor and interface had no documented stock control mapping in the audited sources. The first-generation IMX378, other USB topologies, and persistence after a power cycle remain separate verification targets. A future tracking mode can use the same local sharpness measurement if it can share preview access and avoid repeated lens sweeps on a stationary subject. A focus scan uses the preview while it runs. The final hardware position can persist after the preview and app exit.

## Verify a two-host display handoff

1. Leave the Opal C1 connected to the display. On each Mac, select it in Camera Composer, turn off autofocus, and set a known manual focus value.
2. Switch the display to the other Mac and back. On each Mac, confirm that the live picture returns, Camera Composer selects the C1 again, and the autofocus mode and manual focus value are restored.
3. Repeat after sleep and after relaunching Camera Composer. If recovery fails, record whether the camera shows up under USB and Camera in System Information, and note the status shown by Camera Composer.

When reporting a problem, include the macOS and app versions and the switch sequence. Keep live video, raw system logs, and hardware serial numbers private.
