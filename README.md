# ModelBar

<p align="center">
  <img src="Design/exports/app_icon_1024.png" alt="ModelBar icon" width="160">
</p>

<p align="center">
  <img src="Design/README_screenshot.png" alt="ModelBar screenshot" width="900">
</p>

A simple macOS menu bar app for running local MLX models.

## Build locally

### Requirements

- macOS 14+
- [Xcode](https://developer.apple.com/xcode/)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

### Steps

1. Install XcodeGen:

   ```bash
   brew install xcodegen
   ```

2. Generate the Xcode project:

   ```bash
   xcodegen generate
   ```

3. Open the project and build:

   ```bash
   open ModelBar.xcodeproj
   ```

   In Xcode, select the `ModelBar` scheme and press `Cmd+R`.

### Build from command line

```bash
brew install xcodegen
xcodegen generate
xcodebuild -scheme ModelBar -configuration Release -destination 'platform=macOS' -derivedDataPath build build
```

The built app will be at:

```text
build/Build/Products/Release/ModelBar.app
```

## Download a build

The latest release carries a ready-to-use, unsigned `ModelBar.app`:

- Releases: <https://github.com/matteocrippa/modelbar/releases/latest>
- Direct download: <https://github.com/matteocrippa/modelbar/releases/latest/download/ModelBar-macos.zip>

Every push to `main` also builds a Release app on GitHub Actions, available as a `ModelBar-macos` artifact of the newest successful run:

- Workflow runs: <https://github.com/matteocrippa/modelbar/actions/workflows/build.yml>

Artifacts of regular runs expire after a while; release assets do not.

## Install a downloaded app

If you download a CI-built app, macOS may quarantine it because it is not notarized/signed with a Developer ID certificate. After moving `ModelBar.app` to `/Applications`, remove quarantine manually:

```bash
xattr -dr com.apple.quarantine /Applications/ModelBar.app
```

Then open the app normally.

## CI build

The GitHub Actions workflow in `.github/workflows/build.yml` builds an unsigned Release `.app` on `macos-latest`, zips it, and uploads it as a workflow artifact. On tagged releases, the zip is also attached to the GitHub Release.

## Tests

Unit tests and the mock-engine end-to-end test:

```bash
xcodegen generate
xcodebuild -scheme ModelBar -destination 'platform=macOS' test
```

`StrataServerE2ETests` starts a real `strata serve` process with the scripted mock engine (no GPU, no model) and checks the HTTP surface: `/v1/models`, `/v1/chat/completions` (plain and streamed), `/v1/messages` and the error shape. It skips when `strata` is not installed.

The real-model end-to-end test loads the downloaded model through the app's own `ServerCoordinator`, so it takes a while (model load) and needs the model to fit in GPU memory - on a 32 GB Mac the test launches with a 32k context for that reason. It is opt-in: run it with `MODELBAR_E2E=1`; `MODELBAR_E2E_MODEL` points it at another model folder.

The same checks are available as a curl-driven script:

```bash
python3 scripts/strata_e2e.py                 # mock engine, fast
python3 scripts/strata_e2e.py --real          # real model, waits for warm-up
python3 scripts/strata_e2e.py --url http://127.0.0.1:8097   # an already running server
```

## Configuration

ModelBar stores its configuration at `~/.modelbar/config.json`. The file is created automatically on first launch.

## Project structure

- `ModelBar/` — app source
- `Tests/` — unit tests
- `project.yml` — XcodeGen project definition

## License

MIT — see [LICENSE](LICENSE).
