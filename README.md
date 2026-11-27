# Camera Composer

Camera Composer is an open-source macOS camera app. Its goal is to bring Opal Composer-style controls and video features to cameras that macOS supports. Hardware adjustments depend on the controls each camera exposes. The main window puts a widescreen local preview beside a right-hand inspector, with presets above manual focus, exposure, white balance, and image controls. The top bar keeps camera selection, pause, and the 2× focus check visible. The menu bar gives you access to controls during a call. The project started as a fork of [CaskLabs/MacWebcamController](https://github.com/CaskLabs/MacWebcamController) and retains the upstream MIT license, attribution, and commit history.

## Adjust for your lighting

Select a preset to see the values it will apply to the selected camera. **Daylight** and **Warm Indoor** set a starting white-balance temperature. **Backlit** raises brightness above the camera default. Available presets depend on the camera's controls and ranges. Use **Update from Current** to tune a starter preset or **+** to save your current hardware settings under a new name.

Use the reset button beside a slider to return that setting to the camera default. **Reset Controls** restores the available defaults while keeping the current auto modes. **Restore Previous** recovers the settings changed by your last preset or full reset, even after reopening the app. Presets and recovery are saved per camera.

When the camera exposes auto white balance, use **Auto White Balance** if manual temperature is unavailable or the camera cannot confirm a manual setting. **Anti-Flicker** lists the power-line settings within the camera's reported range, including Auto where available.

## Use it with an Opal C1

1. Connect the camera and choose **Opal C1** in Camera Composer. Approve macOS camera access when you want to use the local preview.
2. Turn off **Auto Focus**, then adjust **Focus**. The app shows the camera's reported UVC value, which may not correspond directly to a distance in meters.
3. Use **2× Focus Check** to inspect the center of the preview. This only changes the local preview. Use **Pause Preview**, close the window, or hide the app to release it. The preview yields when another app uses the camera.
4. In a meeting app, choose the physical camera **Opal C1**. Hardware settings apply to the physical camera. Close Opal Composer while adjusting hardware controls if it holds the USB device open.

Camera Composer saves your selection and supported hardware settings on each Mac, including verified focus, exposure, and white-balance modes. It applies them to the physical camera. While Camera Composer is quit, the camera keeps whatever its firmware retains. If a power or USB reset clears settings, reopen Camera Composer to reapply them. It retries discovery after a connection or wake, checks saved manual focus by reading the camera back, and gives the connection time to settle before restarting the preview. Across ports it can follow an unambiguous USB serial identity when available. The bottom status shows what macOS has detected. Use **Refresh** to retry discovery and the local preview.

During a hub handoff, **Waiting for camera** means macOS has yet to list the selected camera. **Detected over USB · Waiting for macOS video** means the USB interface has arrived but AVFoundation has yet to list the camera. **Hardware controls unavailable** means macOS lists the camera but Camera Composer could not open or probe its controls. A successful control restore is independent of whether another app is currently using the video feed.

Camera Composer uses standard USB Video Class controls. Opal Composer still provides its proprietary effects, virtual camera and firmware maintenance. Camera Composer runs locally, without recording, transmitting or saving preview frames. Camera preferences and USB matching are local to each Mac.

During the main preview, **Camera readback** samples focus, exposure, gain and white balance from the camera over USB. A dash means the camera did not provide a usable value. Some cameras, including the stock Opal C1, can return fixed values in auto mode. The readout does not change saved settings. Where the camera supports a focus point, turn on Auto Focus if shown and click the preview to set the lens target. The camera owns the autofocus operation. The native focus point is session-dependent. On a supported stock Opal C1, Camera Composer can also use the preview to find focus in the clicked area. It holds the verified lens position so you can quit after the adjustment. In **Opal Microphone**, adjust the physical input level or mute. In **Image**, use **Hue** when the camera exposes it. See the [Opal C1 audit](docs/opal-c1-audit.md) for supported features and hardware limits.

Use the **Presets** menu in the menu bar to switch while you work. The preset options in the main window support duplication, JSON export, and an optional local PNG or JPEG thumbnail. Import adds a separate preset and shows camera settings that are unavailable for the selected device. Thumbnails and device identifiers stay out of exports. Press **Command-R** to restore adjustable camera defaults.

Use **Scopes** in the main window to show a luma histogram or zebra stripes on the local preview. The histogram runs from dark to bright. Highlights mark 95% and above, and Shadows mark 5% and below. The selected physical camera feed remains the source for meeting apps.

**Settings → Selected Camera** shows the stock Opal C1 firmware revision reported over USB. For other USB cameras, the device revision is listed separately when available. Use the vendor support link for update instructions. Studio Display firmware is managed by macOS Software Update.

## Build and test

Use macOS 26 or later on Apple silicon, with Xcode 26 or later. Select the full Xcode installation with `xcode-select` or `DEVELOPER_DIR`. Open `MacWebcamController.xcodeproj` and choose the **MacWebcamController** scheme.

Run the local suite with an ad-hoc signed test host:

```sh
xcodebuild -project MacWebcamController.xcodeproj -scheme MacWebcamController \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual test
```

## Sign an internal copy

With an Apple Development identity and private key already in the local Keychain:

```sh
./scripts/build-internal.sh
```

The script builds, signs with hardened runtime and verifies the bundle. It prints the path to the result. Set `CAMERA_BENCH_SIGNING_IDENTITY` if the machine has more than one Apple Development identity. `CAMERA_BENCH_BUILD_DIR` overrides the build directory. Use this build on development Macs. Developer ID distribution and notarization are separate release steps.

## Verify a two-host hub handoff

Keep the Opal C1 connected to the display. On each host, select it, turn off autofocus and set a known manual focus value. Switch the display to the other host and back. Verify a live picture in the meeting app or Camera Composer and restoration of the selected camera, autofocus mode and manual focus value on each Mac. Repeat after sleep and after relaunching Camera Composer. Capture the stage shown in its status bar if recovery fails.

For a public issue, report OS and app versions, the switch sequence, whether the camera appears in System Information under USB and Camera, and the status text. Keep screenshots of live video, private system logs and hardware serial numbers off public issues.
