# Unfilm

**Filmed by hand. Looks screen recorded.**

[![Build](https://github.com/byambrus/unfilm/actions/workflows/build.yml/badge.svg)](https://github.com/byambrus/unfilm/actions/workflows/build.yml)
[![License: GPL v3](https://img.shields.io/badge/license-GPL%20v3-blue.svg)](LICENSE)
![macOS 13 or later](https://img.shields.io/badge/macOS-13%2B-lightgrey.svg)

Unfilm is a free macOS app that turns a handheld video of a screen into a clean, straight video of just that screen. It finds the screen, follows it through the shake, corrects the perspective and crops everything else away.

![Left: a shaky phone video of a laptop on which Unfilm is downloaded and opened for the first time. Right: the same video after Unfilm, showing only the straightened screen.](https://github.com/byambrus/unfilm/releases/download/demo/demo.webp)

<sub>Left: a real video, filmed by hand with an iPhone. Right: what Unfilm made of it, without any correction by hand. The video shows how to download Unfilm and open it for the first time, at 3× speed. Private details are covered.</sub>

## When it helps

- You filmed a phone, laptop, TV or kiosk because screen recording was not possible.
- You have a demo, a bug or a talk on video, but at an angle and with shaky hands.
- You want to show what is on the screen, not the room around it.

## Features

- **Finds the screen by itself** and follows it in every frame, with sub-pixel edge measurement.
- **Check before you save.** The preview marks the crop edge in red and shows 5% of what is cut off.
- **Correct corners by hand** with a zoom lens beside the pointer, 1 pixel steps, undo and redo. One correction applies to the whole video.
- **Keeps the sound** and never changes the original file.
- **Private.** Everything runs on your Mac. The app does not connect to the internet.
- **Small.** Plain Swift and Apple's own frameworks, no other dependencies.

## Install

**[Download Unfilm.dmg](https://github.com/byambrus/unfilm/releases/latest/download/Unfilm.dmg)**

You need macOS 13 or later. The app runs on Apple silicon and Intel Macs.

### First start

Sorry, the first start takes a few more clicks than with other apps. To spare you these steps, I would have to pay Apple 99 USD every year for a developer account. Unfilm is free, and I have decided against paying for one. macOS therefore blocks Unfilm until you allow it. You only have to do this once. The [video at the top](#unfilm) shows all the steps:

1. **Open Unfilm.dmg** in your Downloads folder. A window opens.
2. **Drag Unfilm onto Applications** in that window.
3. **Open your Applications folder and double-click Unfilm.** macOS shows this message:

   <img src="assets/blocked.png" width="242" alt="Message from macOS: “Unfilm” Not Opened. Apple could not verify “Unfilm” is free of malware that may harm your Mac or compromise your privacy. Button: Done.">

4. **Click Done.** If you also see **Move to Trash**, do not click it, because it deletes the app.
5. **Open System Settings** from the Apple menu in the top left corner and click **Privacy & Security** in the sidebar.
6. **Scroll down to Security and click Open Anyway** next to the text about Unfilm. The button stays for about an hour. If it is gone, start again from step 3.
7. **Confirm.** If macOS asks again, click **Open Anyway** or **Open**, and enter your Mac password.

Unfilm opens. From now on, start it like any other app. The texts can differ slightly between macOS versions. Apple describes the same steps [here](https://support.apple.com/guide/mac-help/mh40617/mac).

#### Faster, with Terminal

After step 2, paste this line into the Terminal app and press Return. Then open Unfilm as usual and skip the other steps.

```sh
xattr -dr com.apple.quarantine /Applications/Unfilm.app
```

It removes the “downloaded from the internet” mark that makes macOS block Unfilm. Other apps are not affected.

#### Is it safe?

You can check it yourself: the whole source code is in this repository, GitHub builds every download from it, and each [release](https://github.com/byambrus/unfilm/releases) links to its build log. If you prefer, build the app yourself:

### Build it yourself

You need Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/byambrus/unfilm.git
cd unfilm
bash build.sh
```

The script creates `Unfilm.app` in the same folder and opens it. An app you built yourself starts without the steps above. To update, run `git pull` and `bash build.sh` again.

## Use

1. **Drop a video** onto the window, or choose one with ⌘O.
2. **Check the result.** The picture inside the red line is what will be saved. Switch to "Final picture" to see it without the border.
3. **Adjust the corners** if an edge is off. Drag the four points on the first frame, then click Apply.
4. **Save.** The new video is stored next to the original as `<name> flat.mp4`. "Save as…" lets you choose another place.

| Shortcut | Action |
|---|---|
| Space | Play or pause |
| ← → | One frame back or forward |
| Arrow keys in the corner editor | Move the last point by 1 pixel, with Shift by 10 |
| ⌘Z, ⇧⌘Z | Undo, redo |
| ⌘S, ⇧⌘S | Save, save as |
| Esc | Cancel or go back |

### Tips for filming

- Keep all four corners of the screen in the picture.
- Avoid reflections, and turn the screen brightness up.
- Move slowly. Shake is fine, motion blur is not.

## Limits

- Sides of the screen that are outside the picture can only be estimated.
- While the screen is completely black, the corners are interpolated.
- A dark line that runs right along the border can shift an edge by a few pixels for single frames.
- Sharpness cannot be restored. The result has the detail the camera captured.
- The output is SDR, H.264, at most 60 frames per second and 3840 pixels wide or high.

In tests on computer generated 1080p clips with known corners, the average corner error was between 0.4 and 0.9 pixels, as long as the whole screen was in view and never went black.

## How it works

1. **Detect.** Bright regions and rectangles in a reduced frame become candidates. The winner has a lit picture inside and one even, darker frame on all sides.
2. **Follow.** Optical flow predicts the motion and the edges correct it. Independent detections in between catch a track that went wrong.
3. **Measure.** A second pass locates each edge at full resolution, in linear light, so blur does not shift it. Mirror images in glossy frames are recognised and ignored.
4. **Solve.** All frames are solved together: a rigid rectangle, a smoothly moving camera, and slightly bent edges from the lens.
5. **Straighten.** Each frame is resampled once, from the original pixels to the final picture.

## Code

| File | Content |
|---|---|
| `Sources/Core.swift` | Geometry, detection, tracking, resampling |
| `Sources/Edges.swift` | Edge measurement and the joint solution |
| `Sources/Video.swift` | Reading and writing video |
| `Sources/Job.swift` | State of the app and what each button does |
| `Sources/App.swift`, `Review.swift`, `Corners.swift` | Windows and views |

`Core.swift` and `Edges.swift` are pure Swift without Apple frameworks. Their tests film a simulated screen with known corners and run on macOS and Linux. On macOS, a second test saves that clip as a real video with sound and sends it through the same code as the app:

```sh
bash tests/run.sh
```

`bash package.sh` makes the disk image. To publish a new version, change `VERSION` in `build.sh` and start the Release workflow on the Actions page.

## Contributing

Bug reports and pull requests are welcome. If the crop is wrong, please [open an issue](https://github.com/byambrus/unfilm/issues) with the frame number from the preview and, if you can share it, a short clip. Please run the tests before you send a pull request.

Only process videos you have the right to use.

## License

Copyright (C) 2026 Mark Ambrus

Unfilm is free software under the [GNU General Public License, version 3](LICENSE). You may use, study, share and change it. If you pass on Unfilm or an app based on it, you must do so under the same license and provide the source code. It comes without any warranty.
