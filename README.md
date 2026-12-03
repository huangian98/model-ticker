# Model Ticker

Model Ticker tracks AI model prices on OpenRouter and Nous. Use it on Windows, Linux, or macOS to compare the cheapest models, filter by model type, pin favourites, and follow price changes over time.

Model Ticker 是一款跨平台 AI 模型价格追踪工具，支持 Windows、Linux 和 macOS。你可以比较 OpenRouter 和 Nous 上价格最低的模型，按类型筛选、收藏常用模型，并查看历史价格走势。

## Install

Download a portable build from [GitHub Releases](https://github.com/huangian98/model-ticker/releases/latest).

| Platform | Download | Launch |
| --- | --- | --- |
| Windows x64 | `Model-Ticker-Windows-x64.zip` | Extract the whole ZIP, then open `Model Ticker.exe` inside the extracted folder. |
| Linux x64 | `Model-Ticker-Linux-x64.tar.gz` | Extract the archive, then run `./model-ticker` from the extracted folder. |
| macOS, Apple silicon | `Model-Ticker-macOS-arm64.zip` | Extract the archive and open `Model Ticker Desktop.app`. |

The downloads are portable builds. On Windows and Linux, keep the executable beside the packaged resources. The macOS bundle is signed ad hoc for local use and is not notarized for public distribution.

## Use

- **Cheapest** shows five distinct models ranked by estimated cost. Select **Show top 10** to expand it. Defaults for text are 1,000,000 input tokens and 500,000 output tokens. Embeddings use the input count.
- Filter by gateway or by the model's advertised output, including image, audio, speech, transcription and video. Each category starts with five priced models and can expand to ten. Text and embeddings are sorted by estimated cost. Other categories are sorted by model ID and link to gateway pricing. Search returns all priced matches. A **Discounted** label marks models with a published promotion on a matching gateway.
- Star a model to keep it in **Favourites**. Click the copy button to copy its exact `company/model` ID. Open a model to see gateway prices and its observed history over 24 hours, 7 days or 30 days.
- Click the floating edge tab to open the sidebar. Drag the tab up or down, or onto another screen edge. Click away or press Escape to collapse it. Use **Reset tab** if the tab needs to be brought back.
- Linux with native Wayland uses the main window instead of the floating tab. If XWayland is available, run `./model-ticker --ozone-platform=x11` to use the edge tab. Keep the app running for price collection.

Model Ticker refreshes the public catalogs approximately every five minutes and keeps 31 days of observed token-price history on the device. It uses published base rates and ignores caching, tools and tiered overrides. No account or API key is required. On macOS, the desktop edition imports the existing native app's saved settings, favourites and history on first launch. The two editions then store their data separately.

## Build from source

The cross-platform app is in `desktop/`. With Node.js 22.12 or later and npm installed, run:

```sh
cd desktop
npm install
npm start
```

Run `node --test desktop/test/desktop.test.mjs` from the repository root for local tests. Set `MODEL_TICKER_LIVE_TEST=1` to test both live catalogs.

The portable packaging script needs Python 3.11+, curl, and unzip. It downloads and verifies Electron's official archives. The macOS target also needs macOS's signing and icon tools.

```sh
python3 desktop/package-desktop.py win32-x64 linux-x64
python3 desktop/package-desktop.py darwin-arm64
```

Packages go to `dist/desktop/`.

The original native macOS 14+ edition is available with `./build-app.sh`. It writes `dist/Model Ticker.app` and uses its existing data in `~/Library/Application Support/Gateway Quoter/tracker.json`.
