# super-real

A realistic 3D head that runs live in your browser. Turn him around, change his expression, and talk with him.
**[Try it](https://ddalcu.github.io/super-real/)**

![super-real, rendered live](docs/super-real.jpg)

He blinks, looks around and moves his lips to speech. The engine is made from scratch: a Zig core compiled to WebAssembly, WGSL shaders and
a small WebGPU host, without a 3D engine. The man does not exist. His face comes from AI-generated pictures.

By the maker of [MLX-Serve](https://mlxserve.com) and [Mote](https://github.com/ddalcu/mote), which both had a part in this, see [below](#built-with).

## Talk with him

Type or speak, and he answers aloud with moving lips. The language model, LFM3-Audio-2B, runs in your browser and not on a server. It is
downloaded from Hugging Face only when you click (1.23 GB), and your browser keeps it for the next visit.

## Run it

You need Zig 0.17.1 and a browser with WebGPU.

```sh
zig build                                      # the web page, in zig-out/web
python3 -m http.server -d zig-out/web          # then open http://localhost:8000

zig build test
```

Every push to `main` publishes the page with GitHub Pages.

## How it works

| Folder | What it holds |
|---|---|
| `core/` | The Zig core: shape, facial movement, hair, speech to lip movement, camera |
| `shaders/` | The WGSL shaders |
| `web/` | The page: it draws what the core describes and passes on input. `web/textures/` holds the finished textures, `web/mote/` the language model engine |

The core changes the shape on the CPU once per frame. The shaders then add shadows, light that spreads through the skin, and film-like
color. The textures were made by comparing the render with the pictures and correcting the skin and clothes until both came close.

Another program can move his face as well: the core takes channel weights and turns of the head and the upper body from outside, and `web/lipsync.js` makes them
from ARKit blend shapes. The button "Finer lips and nods" uses that for [callable-lipsync](https://github.com/callabledev/callable-lipsync), a small speech model for the face.

`ENGINE.md` describes the interfaces between the parts and the texture layout.

## Sources

- **Lip movement:** the weights in `core/voice.bin` were trained on the CMU ARCTIC speech recordings. Their license is in `core/voice.bin.license`.
- **Shapes:** made from the pictures with the help of Pixal3D scans, generated on MLX-Serve.
- **Finer lips and nods:** callable-lipsync is not part of this project. The page downloads it from jsDelivr on request, under the Apache License 2.0.
- **Language model:** not part of this project. The page downloads it from Hugging Face on request, under the LFM Open License.

## Built with

**[MLX-Serve](https://mlxserve.com): run open models on your Mac.** Chat, coding agents, images, video, music, speech and 3D in one native app,
with one local server that speaks the OpenAI, Anthropic and Ollama APIs. It works offline, without Python or an account, and is MIT licensed.
The 3D scans behind his head were generated on it. [Download for Mac](https://github.com/ddalcu/mlx-serve/releases/latest/download/MLX-Serve.dmg)
or see the [source](https://github.com/ddalcu/mlx-serve).

**[Mote](https://github.com/ddalcu/mote): a tiny inference engine in Zig and Metal.** A standalone binary of about 1 MB that runs Qwen4-35B-A3B on
Apple Silicon, with a coding agent for the terminal and an OpenAI-compatible API. Its browser version is what lets him listen and talk.
[Try its voice chat](https://ddalcu.github.io/mote/).

## License

[AGPL-3.0](LICENSE) with a credit clause, see [NOTICE](NOTICE). You may use, change and share super-real, also commercially, as long as you

- show credit where users can easily see it, and
- publish the source code of your version under the same license, also when it only runs on a website.

`NOTICE` lists the parts made by others.
