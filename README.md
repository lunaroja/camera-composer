# Camera Composer

Adjust your USB webcam on macOS and keep using the physical camera in Zoom, Meet, FaceTime, and other apps. Camera Composer gives you a live preview for checking focus and lighting, plus presets you can switch from the menu bar.

## Install

Download **Camera Composer** from the [latest release](https://github.com/lunaroja/camera-composer/releases/latest). It requires **macOS 26 or later on Apple silicon**. The release is signed with Developer ID and notarized by Apple.

1. Unzip the download, drag **Camera Composer.app** into Applications, and open it.
2. Select your camera. For a live preview, click **Start Preview** and allow camera access when macOS prompts.
3. In your meeting app, select the same physical webcam.

## Use Camera Composer

- **Set focus and exposure.** Adjust the camera's focus, exposure, gain, white balance, and image settings. Available controls depend on the webcam.
- **Check the picture.** Click **Start Preview** to use **2× Focus Check**, the histogram, or exposure zebras. **Stop Preview** releases the local video stream. Camera controls work with the preview off, including while you use the camera in a call.
- **Save a setup.** Start with a lighting preset or save your own hardware settings per camera. Switch from the menu bar or share presets as JSON. **Restore Previous** recovers settings changed by your last preset or full reset.

### Opal C1

Select **Opal C1**, turn off **Auto Focus**, and adjust **Focus**. On supported units you can also click an area in the preview to focus there, or adjust the physical microphone's level and mute.

If you are switching from Open Opal, quit it to return the C1 to its standard USB webcam mode. If the physical camera is still missing, click **Refresh**. **Waiting for camera** means macOS has yet to list it. **Detected over USB · Waiting for macOS video** means the USB device has arrived and macOS is still bringing up the video feed.

Hardware adjustments apply directly to the camera. Camera Composer saves supported controls per Mac and reapplies them after reconnecting. Close the main window to leave Camera Composer running in the menu bar for automatic restoration. Enable **Launch at Login** in Settings to start Camera Composer when you sign in. The local preview runs without recording or transmitting video. See the [Opal C1 compatibility and testing notes](docs/opal-c1-audit.md) for tested controls and firmware details.

## Build and test

Open `CameraComposer.xcodeproj` and choose the **CameraComposer** scheme. Use Xcode 26 or later. Select the full Xcode installation with `xcode-select` or `DEVELOPER_DIR`.

```sh
xcodebuild -project CameraComposer.xcodeproj -scheme CameraComposer \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual test
```

For a local build signed with an Apple Development identity, run `./scripts/build-internal.sh`. Set `CAMERA_COMPOSER_SIGNING_IDENTITY` to select an identity or `CAMERA_COMPOSER_BUILD_DIR` to change the output directory.

## License

Camera Composer builds on [CaskLabs’ original project](https://github.com/CaskLabs/MacWebcamController) and retains its [MIT license](LICENSE).
