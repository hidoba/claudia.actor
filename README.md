# Claudia

**[Open the live portrait](https://claudia.actor)** · [Full body](https://claudia.actor/?zoom=0.18) · [My room](https://claudia.actor/?sequence=room) · [Cold Light](https://claudia.actor/?sequence=cold) · [URL settings](#url-settings) · [Build locally](#run-it-locally) · [Studio notes](studio/README.md)

Claudia is an interactive 3D portrait rendered in your browser. Drag to move around her while she smiles, glances away, or leans toward the lens. Choose a recording, pause on an expression, and orbit the frozen pose to see how the face, hair, and lighting work together.

This is a **fork of [super-real](https://github.com/ddalcu/super-real) by [David Dalcu](https://x.com/ddalcu)**. The [`claudia` branch](https://github.com/hidoba/claudia.actor/tree/claudia) adds a new character, tracked face and upper-body motion, strand hair, and a studio camera to David’s Zig, WebAssembly, and WebGPU renderer. It’s the default branch and runs the live site. The [`main` branch](https://github.com/hidoba/claudia.actor/tree/main) retains the original renderer and its [demo instructions](SUPER-REAL.md).

[![Claudia in the WebGPU studio, with a black bob, copper fringe and orange star clip](docs/claudia.jpg)](https://claudia.actor)

## Try it

Use a WebGPU browser with hardware acceleration enabled. The loading bar shows the percentage and megabytes loaded out of the total for the portrait, about 55 MB on iPhone and iPad and 57 MB on desktop. Cached files count toward the total. The progress bar stays full while the GPU prepares the first frame. Everything renders on your device. The portrait uses neither your webcam nor your microphone.

| Action | What to look for |
| --- | --- |
| Drag to orbit, scroll or pinch to zoom | The studio lights stay in place as your viewpoint changes. Zoom out in Welcome to see the standing figure on the studio floor. |
| Hold the right mouse button and drag up or down | Move the portrait vertically while keeping the same angle and zoom. |
| Select **Controls → Pause idle** | Pause Claudia’s idle animation. You can still orbit, zoom and pan. |
| **Welcome to my page** | Claudia idles until you press **Play** for “Let me bypass all your permissions”. |
| Select **[My room](https://claudia.actor/?sequence=room)** | “I was trying to warn” starts immediately. If your browser blocks autoplay, press **Play**. Drag to orbit during playback or pause to inspect a pose. |
| Select **[Cold Light](https://claudia.actor/?sequence=cold)** | Watch the wind move Claudia’s hair under the skylight. Choose **Full body** to see the standing pose and **Recorded shot** to restore the camera. |
| Select the return arrow | Welcome blends back to idle. My room and Cold Light stop on their first frame. |
| Select **Controls → Simulate webcam** | Soften skin detail, smooth motion blur and add local VP8 compression. This starts off. |
| Open **Controls** | Set the aperture and strand count, toggle depth of field or motion blur, and compare automatic and native hair resolution. |

## URL settings

Change a control, then copy the address bar to share your setup. Pause or scrub to share a specific moment. Try [My room with webcam simulation](https://claudia.actor/?sequence=room&webcam=on) or [a paused orbit at 2.3 seconds](https://claudia.actor/?sequence=room&time=2.3&yaw=20&pitch=-11&strands=30&aperture=2.8). Switches accept `on` and `off`, `true` and `false`, or `1` and `0`.

| Parameter | Effect |
| --- | --- |
| `sequence` | `welcome` starts in idle. `room` starts the six-second dialogue. `cold` plays Cold Light for 12.3 seconds. |
| `time`, `autoplay` | `time=2.3` pauses a recording at 2.3 seconds. Add `autoplay=on` to play from there. Browsers may require a click for audio. |
| `idle` | `off` pauses the Welcome idle animation. |
| `webcam` | `on` enables skin softening, smoother motion blur and local VP8 compression. The default is `off`. |
| `motionBlur`, `dof` | Motion blur and depth of field are independent. Both default to `on`. |
| `aperture` | Use a stop from the slider, such as `1.2`, `2.8`, `4` (default), `5.6`, `8`, `11` or `16`. |
| `strands` | Lock hair density at `30`, `50`, `75` or `100` percent. Omit for automatic reduction. |
| `hairResolution`, `hairAA` | Resolution accepts `auto` (default) or `native`. Hair anti-aliasing accepts `off`, `low` (default) or `high`. |
| `yaw`, `pitch` | Orbit in degrees relative to the scene camera. Positive angles turn right and down. Pitch is limited to about ±34.4°. |
| `zoom`, `panY` | Welcome supports zoom from `0.16` to `4` and vertical framing from `-0.45` to `0.45` of the frame height. My room keeps the recorded framing. Cold Light supports zoom from `0.16` to `1.7`. |
| `controls`, `fps` | `controls=on` opens the panel. `fps=off` hides the frame counter. |

## Run it locally

Build from `claudia` with [Zig 0.17.1](https://ziglang.org/download/), [Node.js 24](https://nodejs.org/), Python 3 for the local server, and a POSIX shell. The packed character and performances are in Git. A regular clone includes everything required to run the portrait.

```sh
git clone --branch claudia https://github.com/hidoba/claudia.actor.git
cd claudia.actor
zig build -Dhair -Dperformance install test
python3 -m http.server 8000 --bind 127.0.0.1 --directory zig-out/claudia-hair
```

Open **[localhost:8000](http://localhost:8000/)**. WebGPU needs a secure context. Use HTTPS when serving the portrait to another device.

| Build | Output | Scene |
| --- | --- | --- |
| `zig build -Dhair -Dperformance` | `zig-out/claudia-hair` | The live site’s portrait, standing body, full hair, tracked idle and all three recordings |
| `zig build -Dhair` | `zig-out/claudia-hair` | Studio portrait with hair and the listening idle |
| `zig build -Dclaudia` | `zig-out/claudia` | Lightweight portrait without scalp hair |
| `zig build` | `zig-out/web` | The original super-real demo |

The live player starts at **100%** hair density. If playback stays below 15 FPS, it reduces density one step at a time to 75%, 50% and finally 30%. Select **Controls → Hair strands** or use a query such as `?strands=75` to change it. **Hair resolution** controls the hair layer separately. At 30% strands, **Auto** can lower that layer to 40% and then 30% resolution if performance still falls below 15 FPS. The face stays at display resolution.

## How the portrait moves

- **Performance.** The offline tools combine GNM expression controls, MediaPipe landmarks, and manual corrections. The resulting 2,152 samples form an 89.67-second loop. The browser interpolates between poses at display time.
- **Rig.** The torso, clavicles, neck, and head carry the lean and shoulder motion. The torso bends at the waist and the feet stay planted. The elbows and wrists swing independently under gravity, driven by the recorded shoulder motion. Welcome uses a fixed studio camera. My room and Cold Light follow recorded camera paths. You can orbit in all three sequences. Each recording uses its own audio clock.
- **Hair.** A two-link solver drives groups of strands. The bob responds to gravity while the roots and star clip follow the skull.
- **Light and focus.** Side lights come up in sequence before the front studio light settles. The opening lasts 1.48 seconds and respects your device’s reduced motion setting. Focus follows the nearer eye with a short delay. The hair and skin layers are filtered separately so fine strands can fall out of focus.

Start with [the renderer architecture](ENGINE.md) or [the studio guide](studio/README.md). The latter covers the rig, materials, offline packers, expression checks, and still export. Raw production exports and reference videos stay outside this repository.

## Deployment

Cloudflare Pages automatically builds the [`claudia` branch](https://github.com/hidoba/claudia.actor/tree/claudia) and publishes it to [claudia.actor](https://claudia.actor). A GitHub push webhook calls the Pages deploy hook for that branch. To retry a build without a new commit, run [Deploy Claudia](https://github.com/hidoba/claudia.actor/actions/workflows/pages.yml) on `claudia`.

To reproduce the production build locally, run `bash deploy/pages.sh` from the root of `claudia`. The [build script](https://github.com/hidoba/claudia.actor/blob/claudia/deploy/pages.sh) runs the tests and writes the site to `zig-out/pages`. The [packaging step](https://github.com/hidoba/claudia.actor/blob/claudia/deploy/prepare.mjs) verifies each device’s download total. Both local and production builds serve one hair file per browser. The compressed desktop file is 9.89 MB and the iOS file is 7.45 MB. Both contain the same strands and motion guides.

## Credits and license

- Demo and 3D by [@grankovsky](https://x.com/grankovsky)
- Based on [super-real](https://github.com/ddalcu/super-real) by [David Dalcu](https://x.com/ddalcu)
- Character by [@anabology](https://x.com/anabology)

The renderer uses [GNM Head and Body](https://github.com/google/GNM) by Google. The optional listening idle was adapted from the [gaussian.skin](https://gaussian.skin) demo.

This fork retains the upstream [AGPL-3.0 license](LICENSE) and [credit and origin terms](NOTICE). Keep the visible upstream credit and link when redistributing a modified interface. See the [GNM](core/gnm.bin.license) and [voice](core/voice.bin.license) notices for third-party components.
