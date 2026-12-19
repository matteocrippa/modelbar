# **MMLX — Product Requirements & Implementation Plan**

# **M/X**

# **MMLX**

Product direction selected

Native macOS MLX-LM controller

The decisions are now clear:

| Decision        | Selected              |
| --------------- | --------------------- |
| Name            | **MMLX**              |
| Runtime         | `mlx-lm`              |
| Model discovery | Automatic + manual    |
| Icon            | Abstract M/X monogram |
| Language        | Swift 6               |
| UI              | SwiftUI               |
| Concurrency     | async/await           |
| Distribution    | Native macOS app      |

## **1. Product definition**

**MMLX is a lightweight macOS menu-bar application for managing local MLX-LM inference servers.**

Its purpose is to remove the need to use Terminal to manage local inference.

It is not:

- An LLM chat client.
- A model download manager.
- A replacement for MLX-LM.
- An inference engine.
- A general-purpose AI orchestration platform.

It is a small control plane for an existing MLX installation.

### **Product principles**

1. Native first: use macOS APIs and SwiftUI.
2. Minimal: the menu bar is the primary interface.
3. Local: no cloud accounts, telemetry or external services.
4. Predictable: MMLX only manages processes it owns.
5. Extensible: the runtime layer should allow future integrations without complicating the MVP.

## **2. Functional requirements**

### **FR1 — Runtime discovery**

MMLX must detect an existing MLX-LM installation.

Supported configuration:

- Python executable path.
- Python virtual environment.
- MLX-LM installation availability.
- MLX-LM version.
- Runtime validation.

The application should not assume that Python is installed in a particular location.

It should support common locations such as:

- `~/.venv`
- `~/miniconda3`
- `~/anaconda3`
- Custom virtual environments.

Manual configuration must always be possible.

### **FR2 — Model discovery**

Two discovery mechanisms:

**Automatic discovery**

- Discover models from Hugging Face cache.
- Identify locally available model directories.
- Detect MLX-compatible model configurations.
- Extract a human-readable model name.
- Display quantization and model metadata when available.

**Manual registration**

- Add a Hugging Face model identifier.
- Add a local model directory.
- Assign a display name.
- Remove models from the registry without deleting files.

Important distinction: registering a Hugging Face identifier does not mean that the model is downloaded. Downloading is outside MVP scope.

### **FR3 — Server lifecycle**

The application must support:

| Action    | Description                         |
| --------- | ----------------------------------- |
| Start     | Start selected model                |
| Stop      | Gracefully terminate server         |
| Restart   | Restart using current configuration |
| Status    | Display actual process state        |
| Readiness | Verify HTTP endpoint                |
| Recovery  | Detect unexpected termination       |

Only one managed server is required for MVP.

### **FR4 — Server configuration**

Initial parameters:

| Parameter            | Default        |
| -------------------- | -------------- |
| Host                 | `127.0.0.1`    |
| Port                 | `8080`         |
| Model                | Last selected  |
| Max tokens           | MLX-LM default |
| Additional arguments | Empty          |

Host should default to loopback for security. Exposing the server on the LAN should require an explicit configuration change.

The application should automate as much as possible — auto-detecting Python environments, discovering models, and prefilling server arguments from the user's existing command-line usage. Users should rarely need to manually configure anything.

### **FR5 — Server configuration presets**

The app should support saving and loading server argument presets, so users can reproduce their existing command-line configurations.

Example preset:

```
mlx_lm.server \
  --model unsloth/Qwen3.6-35B-A3B-UD-MLX-3bit \
  --port 8080 \
  --kv-bits 4 \
  --max-kv-size 32768
```

Presets should be stored as part of the configuration and allow users to:
- Save a named preset with arbitrary MLX-LM arguments.
- Load a preset to populate the server configuration.
- Edit or delete presets.
- Use presets as templates for starting the server.

### **FR6 — Observability**

Display:

- Server status.
- Selected model.
- Endpoint.
- PID.
- Runtime version.
- Startup errors.
- Last server log messages.

A dedicated diagnostics view should provide access to complete logs.

## **3. Technical architecture**

I'd make the implementation deliberately smaller than the initial architecture. There is no need for a generic plugin system or complicated service layer yet.

\#chatgpt-mermaid-\_r_ajs\_{font-family:-apple-system,"system-ui","Segoe UI",sans-serif;font-size:14px;fill:rgb(255, 255, 255);}@keyframes edge-animation-frame{from{stroke-dashoffset:0;}}@keyframes dash{to{stroke-dashoffset:0;}}#chatgpt-mermaid-\_r_ajs\_ .edge-animation-slow{stroke-dasharray:9,5!important;stroke-dashoffset:900;animation:dash 50s linear infinite;stroke-linecap:round;}#chatgpt-mermaid-\_r_ajs\_ .edge-animation-fast{stroke-dasharray:9,5!important;stroke-dashoffset:900;animation:dash 20s linear infinite;stroke-linecap:round;}#chatgpt-mermaid-\_r_ajs\_ .error-icon{fill:rgba(255, 255, 255, 0.03137254901960784);}#chatgpt-mermaid-\_r_ajs\_ .error-text{fill:rgb(255, 255, 255);stroke:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_ajs\_ .edge-thickness-normal{stroke-width:1px;}#chatgpt-mermaid-\_r_ajs\_ .edge-thickness-thick{stroke-width:3.5px;}#chatgpt-mermaid-\_r_ajs\_ .edge-pattern-solid{stroke-dasharray:0;}#chatgpt-mermaid-\_r_ajs\_ .edge-thickness-invisible{stroke-width:0;fill:none;}#chatgpt-mermaid-\_r_ajs\_ .edge-pattern-dashed{stroke-dasharray:3;}#chatgpt-mermaid-\_r_ajs\_ .edge-pattern-dotted{stroke-dasharray:2;}#chatgpt-mermaid-\_r_ajs\_ .marker{fill:rgba(255, 255, 255, 0.4980392156862745);stroke:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_ajs\_ .marker.cross{stroke:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_ajs\_ svg{font-family:-apple-system,"system-ui","Segoe UI",sans-serif;font-size:14px;}#chatgpt-mermaid-\_r_ajs\_ p{margin:0;}#chatgpt-mermaid-\_r_ajs\_ .label{font-family:-apple-system,"system-ui","Segoe UI",sans-serif;color:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_ajs\_ .cluster-label text{fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_ajs\_ .cluster-label span{color:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_ajs\_ .cluster-label span p{background-color:transparent;}#chatgpt-mermaid-\_r_ajs\_ .label text,#chatgpt-mermaid-\_r_ajs\_ span{fill:rgb(255, 255, 255);color:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_ajs\_ .node rect,#chatgpt-mermaid-\_r_ajs\_ .node circle,#chatgpt-mermaid-\_r_ajs\_ .node ellipse,#chatgpt-mermaid-\_r_ajs\_ .node polygon,#chatgpt-mermaid-\_r_ajs\_ .node path{fill:rgb(26, 40, 61);stroke:rgb(31, 78, 148);stroke-width:1px;}#chatgpt-mermaid-\_r_ajs\_ .rough-node .label text,#chatgpt-mermaid-\_r_ajs\_ .node .label text,#chatgpt-mermaid-\_r_ajs\_ .image-shape .label,#chatgpt-mermaid-\_r_ajs\_ .icon-shape .label{text-anchor:middle;}#chatgpt-mermaid-\_r_ajs\_ .node .katex path{fill:#000;stroke:#000;stroke-width:1px;}#chatgpt-mermaid-\_r_ajs\_ .rough-node .label,#chatgpt-mermaid-\_r_ajs\_ .node .label,#chatgpt-mermaid-\_r_ajs\_ .image-shape .label,#chatgpt-mermaid-\_r_ajs\_ .icon-shape .label{text-align:center;}#chatgpt-mermaid-\_r_ajs\_ .node.clickable{cursor:pointer;}#chatgpt-mermaid-\_r_ajs\_ .root .anchor path{fill:rgba(255, 255, 255, 0.4980392156862745)!important;stroke-width:0;stroke:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_ajs\_ .arrowheadPath{fill:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_ajs\_ .edgePath .path{stroke:rgba(255, 255, 255, 0.4980392156862745);stroke-width:1px;}#chatgpt-mermaid-\_r_ajs\_ .flowchart-link{stroke:rgba(255, 255, 255, 0.4980392156862745);fill:none;}#chatgpt-mermaid-\_r_ajs\_ .edgeLabel{background-color:rgba(24, 24, 24, 1);text-align:center;}#chatgpt-mermaid-\_r_ajs\_ .edgeLabel p{background-color:rgba(24, 24, 24, 1);}#chatgpt-mermaid-\_r_ajs\_ .edgeLabel rect{opacity:0.5;background-color:rgba(24, 24, 24, 1);fill:rgba(24, 24, 24, 1);}#chatgpt-mermaid-\_r_ajs\_ .labelBkg{background-color:rgba(24, 24, 24, 0.5);}#chatgpt-mermaid-\_r_ajs\_ .cluster rect{fill:rgba(255, 255, 255, 0.03137254901960784);stroke:rgba(255, 255, 255, 0.082);stroke-width:1px;}#chatgpt-mermaid-\_r_ajs\_ .cluster text{fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_ajs\_ .cluster span{color:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_ajs\_ div.mermaidTooltip{position:absolute;text-align:center;max-width:200px;padding:2px;font-family:-apple-system,"system-ui","Segoe UI",sans-serif;font-size:12px;background:rgba(255, 255, 255, 0.03137254901960784);border:1px solid rgba(255, 255, 255, 0.082);border-radius:2px;pointer-events:none;z-index:100;}#chatgpt-mermaid-\_r_ajs\_ .flowchartTitleText{text-anchor:middle;font-size:18px;fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_ajs\_ rect.text{fill:none;stroke-width:0;}#chatgpt-mermaid-\_r_ajs\_ .icon-shape,#chatgpt-mermaid-\_r_ajs\_ .image-shape{background-color:rgba(24, 24, 24, 1);text-align:center;}#chatgpt-mermaid-\_r_ajs\_ .icon-shape p,#chatgpt-mermaid-\_r_ajs\_ .image-shape p{background-color:rgba(24, 24, 24, 1);padding:2px;}#chatgpt-mermaid-\_r_ajs\_ .icon-shape .label rect,#chatgpt-mermaid-\_r_ajs\_ .image-shape .label rect{opacity:0.5;background-color:rgba(24, 24, 24, 1);fill:rgba(24, 24, 24, 1);}#chatgpt-mermaid-\_r_ajs\_ .label-icon{display:inline-block;height:1em;overflow:visible;vertical-align:-0.125em;}#chatgpt-mermaid-\_r_ajs\_ .node .label-icon path{fill:currentColor;stroke:revert;stroke-width:revert;}#chatgpt-mermaid-\_r_ajs\_ .node .neo-node{stroke:rgb(31, 78, 148);}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].node rect,#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].cluster rect,#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].node polygon{stroke:url(#chatgpt-mermaid-\_r_ajs\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].swimlane.cluster rect{filter:none;}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].node path{stroke:url(#chatgpt-mermaid-\_r_ajs\_-gradient);stroke-width:1px;}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].node .outer-path{filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].node .neo-line path{stroke:rgb(31, 78, 148);filter:none;}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].node circle{stroke:url(#chatgpt-mermaid-\_r_ajs\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].node circle .state-start{fill:#000000;}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].icon-shape .icon{fill:url(#chatgpt-mermaid-\_r_ajs\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_ajs\_ [data-look="neo"].icon-shape .icon-neo path{stroke:url(#chatgpt-mermaid-\_r_ajs\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_ajs\_ .node text{font-size:14px;font-weight:600;letter-spacing:normal;fill:rgb(153, 206, 255);}#chatgpt-mermaid-\_r_ajs\_ .edgeLabels text{font-size:13px;font-weight:600;letter-spacing:-0.08px;fill:rgb(153, 206, 255);}#chatgpt-mermaid-\_r_ajs\_ .node tspan[font-weight="normal"],#chatgpt-mermaid-\_r_ajs\_ .edgeLabels tspan[font-weight="normal"]{font-weight:600;}#chatgpt-mermaid-\_r_ajs\_ .edgeLabel .label rect{opacity:1;rx:13px;ry:13px;fill:rgb(0, 14, 26);stroke:rgb(26, 62, 95);stroke-width:1px;}#chatgpt-mermaid-\_r_ajs\_ .node rect,#chatgpt-mermaid-\_r_ajs\_ .node circle,#chatgpt-mermaid-\_r_ajs\_ .node ellipse,#chatgpt-mermaid-\_r_ajs\_ .node polygon,#chatgpt-mermaid-\_r_ajs\_ .node path{fill:rgb(0, 40, 77);stroke:rgba(255, 255, 255, 0.1);stroke-width:1px;}#chatgpt-mermaid-\_r_ajs\_ .node rect{rx:16px;ry:16px;}#chatgpt-mermaid-\_r_ajs\_ .mermaid-decision .label-container{fill:rgb(0, 14, 26);stroke:rgb(26, 62, 95);stroke-dasharray:2,2;}#chatgpt-mermaid-\_r_ajs\_ .edgePaths .flowchart-link{stroke:rgba(255, 255, 255, 0.498);stroke-width:1px;stroke-linecap:round;stroke-linejoin:round;}#chatgpt-mermaid-\_r_ajs\_ .marker{fill:rgba(255, 255, 255, 0.498);stroke:rgba(255, 255, 255, 0.498);}#chatgpt-mermaid-\_r_ajs\_ :root{--mermaid-font-family:-apple-system,"system-ui","Segoe UI",sans-serif;}MenuBarExtraAppState\@MainActorServerCoordinatorProcessSupervisorModelDiscoveryPythonEnvironmentHealthCheckerSettingsStoremlx_lm.server

### **Proposed modules**

| Module            | Responsibility                      |
| ----------------- | ----------------------------------- |
| AppState          | UI state and user actions           |
| ServerCoordinator | Start/stop/restart orchestration    |
| ProcessSupervisor | Own and monitor subprocess          |
| PythonEnvironment | Locate and validate MLX-LM          |
| ModelDiscovery    | Scan Hugging Face cache             |
| ModelRegistry     | Manage discovered and manual models |
| HealthChecker     | HTTP readiness checks               |
| SettingsStore     | Persist configuration               |

### **Important implementation decision: use the actual MLX-LM executable**

The official MLX-LM server command is:

```
mlx_lm.server \
  --model mlx-community/Qwen3-8B-4bit \
  --host 127.0.0.1 \
  --port 8080
```

It exposes an OpenAI-compatible HTTP API, including `/v1/models` and `/v1/chat/completions`.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://github.com\&sz=32)

GitHub+1



I'd invoke the executable from the selected virtual environment:

```
let executable = environment.binDirectory
    .appending(path: "mlx_lm.server")

let process = Process()
process.executableURL = executable
process.arguments = [
    "--model", model.identifier,
    "--host", configuration.host,
    "--port", String(configuration.port)
]
```

This is preferable to relying on shell activation or constructing shell commands.

**Why this matters:** launching a Python process through an interactive shell can introduce PATH, environment activation and quoting problems. Direct executable invocation is much easier to reason about.

### **Model discovery implementation**

For automatic discovery, use the Hugging Face Hub cache:

```
~/.cache/huggingface/hub/
    models--mlx-community--Qwen3-8B-4bit/
        refs/
        blobs/
        snapshots/
            <revision>/
                config.json
                tokenizer.json
                model.safetensors
```

The scanner should:

1. Locate the Hugging Face cache directory.
2. Enumerate model repositories.
3. Resolve snapshot directories.
4. Inspect `config.json`.
5. Identify MLX-compatible candidates.
6. Extract useful metadata.
7. Deduplicate repositories and snapshots.

Do not assume every repository in the cache is an MLX model.

For manually registered models, store an identifier and optional local path.

Suggested model representation:

```
struct ModelDescriptor: Identifiable, Codable, Sendable {
    let id: UUID
    var name: String
    var identifier: String
    var localPath: URL?
    var source: ModelSource
}

enum ModelSource: String, Codable, Sendable {
    case discovered
    case manual
}
```

One subtlety: `/v1/models` describes models exposed by the currently running server. It should not be used as the source of truth for discovering all installed models.

### **Process lifecycle**

This is probably the most important engineering component.

I would implement a state machine rather than simply calling `Process.run()` and `terminate()`.

\#chatgpt-mermaid-\_r_akq\_{font-family:-apple-system,"system-ui","Segoe UI",sans-serif;font-size:14px;fill:rgb(255, 255, 255);}@keyframes edge-animation-frame{from{stroke-dashoffset:0;}}@keyframes dash{to{stroke-dashoffset:0;}}#chatgpt-mermaid-\_r_akq\_ .edge-animation-slow{stroke-dasharray:9,5!important;stroke-dashoffset:900;animation:dash 50s linear infinite;stroke-linecap:round;}#chatgpt-mermaid-\_r_akq\_ .edge-animation-fast{stroke-dasharray:9,5!important;stroke-dashoffset:900;animation:dash 20s linear infinite;stroke-linecap:round;}#chatgpt-mermaid-\_r_akq\_ .error-icon{fill:rgba(255, 255, 255, 0.03137254901960784);}#chatgpt-mermaid-\_r_akq\_ .error-text{fill:rgb(255, 255, 255);stroke:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_akq\_ .edge-thickness-normal{stroke-width:1px;}#chatgpt-mermaid-\_r_akq\_ .edge-thickness-thick{stroke-width:3.5px;}#chatgpt-mermaid-\_r_akq\_ .edge-pattern-solid{stroke-dasharray:0;}#chatgpt-mermaid-\_r_akq\_ .edge-thickness-invisible{stroke-width:0;fill:none;}#chatgpt-mermaid-\_r_akq\_ .edge-pattern-dashed{stroke-dasharray:3;}#chatgpt-mermaid-\_r_akq\_ .edge-pattern-dotted{stroke-dasharray:2;}#chatgpt-mermaid-\_r_akq\_ .marker{fill:rgba(255, 255, 255, 0.4980392156862745);stroke:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_akq\_ .marker.cross{stroke:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_akq\_ svg{font-family:-apple-system,"system-ui","Segoe UI",sans-serif;font-size:14px;}#chatgpt-mermaid-\_r_akq\_ p{margin:0;}#chatgpt-mermaid-\_r_akq\_ defs [id$="-barbEnd"]{fill:rgba(255, 255, 255, 0.4980392156862745);stroke:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_akq\_ g.stateGroup text{fill:rgb(31, 78, 148);stroke:none;font-size:10px;}#chatgpt-mermaid-\_r_akq\_ g.stateGroup text{fill:rgb(255, 255, 255);stroke:none;font-size:10px;}#chatgpt-mermaid-\_r_akq\_ g.stateGroup .state-title{font-weight:bolder;fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_akq\_ g.stateGroup rect{fill:rgb(26, 40, 61);stroke:rgb(31, 78, 148);}#chatgpt-mermaid-\_r_akq\_ g.stateGroup line{stroke:rgba(255, 255, 255, 0.4980392156862745);stroke-width:1;}#chatgpt-mermaid-\_r_akq\_ .transition{stroke:rgba(255, 255, 255, 0.4980392156862745);stroke-width:1;fill:none;}#chatgpt-mermaid-\_r_akq\_ .stateGroup .composit{fill:transparent;border-bottom:1px;}#chatgpt-mermaid-\_r_akq\_ .stateGroup .alt-composit{fill:#e0e0e0;border-bottom:1px;}#chatgpt-mermaid-\_r_akq\_ .state-note{stroke:rgb(58, 132, 63);fill:rgba(255, 255, 255, 0.03137254901960784);}#chatgpt-mermaid-\_r_akq\_ .state-note text{fill:rgb(255, 255, 255);stroke:none;font-size:10px;}#chatgpt-mermaid-\_r_akq\_ .stateLabel .box{stroke:none;stroke-width:0;fill:rgb(26, 40, 61);opacity:0.5;}#chatgpt-mermaid-\_r_akq\_ .edgeLabel .label rect{fill:rgb(26, 40, 61);opacity:0.5;}#chatgpt-mermaid-\_r_akq\_ .edgeLabel{background-color:rgba(24, 24, 24, 1);text-align:center;}#chatgpt-mermaid-\_r_akq\_ .edgeLabel p{background-color:rgba(24, 24, 24, 1);}#chatgpt-mermaid-\_r_akq\_ .edgeLabel rect{opacity:0.5;background-color:rgba(24, 24, 24, 1);fill:rgba(24, 24, 24, 1);}#chatgpt-mermaid-\_r_akq\_ .edgeLabel .label text{fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_akq\_ .label div .edgeLabel{color:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_akq\_ .stateLabel text{fill:rgb(255, 255, 255);font-size:10px;font-weight:bold;}#chatgpt-mermaid-\_r_akq\_ .node circle.state-start{fill:rgba(255, 255, 255, 0.4980392156862745);stroke:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_akq\_ .node .fork-join{fill:rgba(255, 255, 255, 0.4980392156862745);stroke:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_akq\_ .node circle.state-end{fill:rgb(31, 78, 148);stroke:transparent;stroke-width:1.5;}#chatgpt-mermaid-\_r_akq\_ .end-state-inner{fill:transparent;stroke-width:1.5;}#chatgpt-mermaid-\_r_akq\_ .node rect{fill:rgb(26, 40, 61);stroke:rgb(31, 78, 148);stroke-width:1px;}#chatgpt-mermaid-\_r_akq\_ .node polygon{fill:rgb(26, 40, 61);stroke:rgb(31, 78, 148);stroke-width:1px;}#chatgpt-mermaid-\_r_akq\_ [id$="-barbEnd"]{fill:rgba(255, 255, 255, 0.4980392156862745);}#chatgpt-mermaid-\_r_akq\_ .statediagram-cluster rect{fill:rgb(26, 40, 61);stroke:rgb(31, 78, 148);stroke-width:1px;}#chatgpt-mermaid-\_r_akq\_ .cluster-label,#chatgpt-mermaid-\_r_akq\_ .nodeLabel{color:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_akq\_ .statediagram-cluster rect.outer{rx:5px;ry:5px;}#chatgpt-mermaid-\_r_akq\_ .statediagram-state .divider{stroke:rgb(31, 78, 148);}#chatgpt-mermaid-\_r_akq\_ .statediagram-state .title-state{rx:5px;ry:5px;}#chatgpt-mermaid-\_r_akq\_ .statediagram-cluster.statediagram-cluster .inner{fill:transparent;}#chatgpt-mermaid-\_r_akq\_ .statediagram-cluster.statediagram-cluster-alt .inner{fill:rgba(255, 255, 255, 0.03137254901960784);}#chatgpt-mermaid-\_r_akq\_ .statediagram-cluster .inner{rx:0;ry:0;}#chatgpt-mermaid-\_r_akq\_ .statediagram-state rect.basic{rx:5px;ry:5px;}#chatgpt-mermaid-\_r_akq\_ .statediagram-state rect.divider{stroke-dasharray:10,10;fill:rgba(255, 255, 255, 0.03137254901960784);}#chatgpt-mermaid-\_r_akq\_ .note-edge{stroke-dasharray:5;}#chatgpt-mermaid-\_r_akq\_ .statediagram-note rect{fill:rgba(255, 255, 255, 0.03137254901960784);stroke:rgb(58, 132, 63);stroke-width:1px;rx:0;ry:0;}#chatgpt-mermaid-\_r_akq\_ .statediagram-note rect{fill:rgba(255, 255, 255, 0.03137254901960784);stroke:rgb(58, 132, 63);stroke-width:1px;rx:0;ry:0;}#chatgpt-mermaid-\_r_akq\_ .statediagram-note text{fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_akq\_ .statediagram-note .nodeLabel{color:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_akq\_ .statediagram .edgeLabel{color:red;}#chatgpt-mermaid-\_r_akq\_ [id$="-dependencyStart"],#chatgpt-mermaid-\_r_akq\_ [id$="-dependencyEnd"]{fill:rgba(255, 255, 255, 0.4980392156862745);stroke:rgba(255, 255, 255, 0.4980392156862745);stroke-width:1;}#chatgpt-mermaid-\_r_akq\_ .statediagramTitleText{text-anchor:middle;font-size:18px;fill:rgb(255, 255, 255);}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].statediagram-cluster rect{fill:rgb(26, 40, 61);stroke:url(#chatgpt-mermaid-\_r_akq\_-gradient);stroke-width:1;}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].statediagram-cluster rect.outer{rx:5px;ry:5px;filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_akq\_ .node .neo-node{stroke:rgb(31, 78, 148);}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].node rect,#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].cluster rect,#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].node polygon{stroke:url(#chatgpt-mermaid-\_r_akq\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].swimlane.cluster rect{filter:none;}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].node path{stroke:url(#chatgpt-mermaid-\_r_akq\_-gradient);stroke-width:1px;}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].node .outer-path{filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].node .neo-line path{stroke:rgb(31, 78, 148);filter:none;}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].node circle{stroke:url(#chatgpt-mermaid-\_r_akq\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].node circle .state-start{fill:#000000;}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].icon-shape .icon{fill:url(#chatgpt-mermaid-\_r_akq\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_akq\_ [data-look="neo"].icon-shape .icon-neo path{stroke:url(#chatgpt-mermaid-\_r_akq\_-gradient);filter:drop-shadow( 1px 2px 2px rgba(185,185,185,1));}#chatgpt-mermaid-\_r_akq\_ :root{--mermaid-font-family:-apple-system,"system-ui","Segoe UI",sans-serif;}stoppedstartingrunningfailedstoppingstart()health check OKtimeout / exitstop()unexpected exitterminatedtimeoutretryreset

Specific requirements:

- Never start a second managed process while one is starting or running.
- Track the exact PID and process identity.
- Capture stdout and stderr continuously.
- Detect process termination independently of HTTP readiness.
- Send SIGTERM when stopping.
- Escalate to SIGKILL only after a configurable timeout.
- Cancel readiness polling when stopping.
- Handle application termination without leaving an orphan process.

I'd also explicitly handle the case where the model is still downloading or loading. A process that has started is not necessarily a server that is ready.

### **Swift concurrency considerations**

One refinement to the initial architecture: I would not make every component an actor.

A sensible split:

- `AppState`: `@MainActor @Observable`.
- `ServerCoordinator`: actor.
- `ModelDiscovery`: actor or asynchronous service.
- `SettingsStore`: simple isolated persistence service.
- `ProcessSupervisor`: carefully isolated process ownership.

`Foundation.Process` has synchronous launch and termination primitives. The asynchronous abstraction should be built around process lifecycle events, termination notifications and asynchronous output consumption.

For output, use `AsyncStream<ProcessEvent>`.

Avoid passing a live `Process` object across arbitrary actor boundaries. Keep its ownership isolated and expose only `Sendable` events and state.

## **4. UX specification**

The menu bar is the primary interface. I'd use `MenuBarExtra` with a compact custom window rather than a traditional dropdown menu, because it gives us more control over visual presentation.

### **Main menu**

**M/X**

**MMLX**

Running

**CURRENT MODEL**

**Qwen3 8B**

4-bit · Local Hugging Face model

SERVER

Healthy

# **127.0.0.1:8080**

PID 12345

OpenAI-compatible API

&#x20; Stop server

**Model**

Qwen3 8B&#x20;

**Settings**

**View logs**

Illustrative running-state mockup.

### **Menu-bar icon**

The selected direction is the abstract M/X monogram.

I'd establish three visual variants from the same base shape:

| State   | Visual treatment             |
| ------- | ---------------------------- |
| Stopped | Monochrome M/X               |
| Running | M/X with small green dot     |
| Error   | M/X with small red indicator |

The icon itself should remain recognizable at 16 × 16 points. Avoid text, gradients and intricate internal details.

For the implementation:

- Use a vector PDF or custom drawing.
- Use template rendering for automatic light/dark adaptation.
- Animate only the starting state, if necessary.
- Keep the status dot visually separate from the logo.

## **5. Settings**

I'd divide settings into three sections.

**Runtime**

- Python environment.
- MLX-LM executable.
- Installation/version status.
- Revalidate installation.

**Server**

- Host.
- Port.
- Optional additional MLX-LM arguments.
- Stop server on quit.
- Launch MMLX at login.

**Models**

- Model cache location.
- Refresh model discovery.
- Add model.
- Remove model registration.

For persistence, use a JSON configuration file stored at `~/.mmlx/config.json`. This makes the configuration human-readable, editable, and portable. No database is necessary. The file should be created automatically on first use.

## **6. Security and reliability**

A few things deserve explicit requirements.

1. Bind to `127.0.0.1` by default.
2. Never execute user-provided arguments through `/bin/sh`.
3. Clearly warn before starting an uncached Hugging Face model, because it can trigger a network download.
4. Never delete models from the Hugging Face cache.
5. Never kill unrelated Python processes.
6. Handle stale PID information safely.
7. Keep logs local.
8. Do not store Hugging Face credentials in ordinary configuration files.

One important caveat: the MLX-LM server documentation explicitly says its security checks are basic and that it is not intended for production deployment. MMLX should therefore present itself as a local development utility, not a secure network-facing inference gateway.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://github.com\&sz=32)

GitHub+1



## **7. Implementation roadmap**

I'd implement this in small vertical slices, making sure every phase leaves us with something usable.

1. **Phase 1 — Minimal app shell**
   - SwiftUI application.
   - MenuBarExtra.
   - Custom M/X icon.
   - Basic settings.
   - App state.

   First visible result
2. **Phase 2 — MLX runtime**
   - Detect Python environment.
   - Validate `mlx_lm.server`.
   - Launch process.
   - Capture stdout/stderr.
   - Stop process.
   - Display lifecycle state.

   First working server
3. **Phase 3 — Model management**
   - Hugging Face cache scanner.
   - Local model discovery.
   - Manual model registration.
   - Model selection.
   - Persist preferences.
4. **Phase 4 — Reliability**
   - HTTP health checks.
   - Startup timeout.
   - Unexpected termination detection.
   - Restart.
   - Process cleanup.
   - Diagnostics.
5. **Phase 5 — Polish and distribution**
   - Final icon.
   - Settings UI.
   - Launch at login.
   - Code signing.
   - Notarization.
   - DMG distribution.

### **Suggested project structure**

```
MMLX/
├── App/
│   ├── MMLXApp.swift
│   └── AppState.swift
├── Features/
│   ├── MenuBar/
│   │   ├── MenuBarView.swift
│   │   └── StatusIndicator.swift
│   ├── Models/
│   │   ├── ModelPickerView.swift
│   │   └── ModelListView.swift
│   ├── Settings/
│   │   └── SettingsView.swift
│   └── Logs/
│       └── LogsView.swift
├── Domain/
│   ├── ModelDescriptor.swift
│   ├── ServerConfiguration.swift
│   └── ServerState.swift
├── Services/
│   ├── ServerCoordinator.swift
│   ├── ProcessSupervisor.swift
│   ├── PythonEnvironment.swift
│   ├── ModelDiscovery.swift
│   ├── ModelRegistry.swift
│   ├── HealthChecker.swift
│   └── SettingsStore.swift
├── Resources/
│   └── Assets.xcassets/
└── Tests/
    ├── ModelDiscoveryTests.swift
    ├── ServerCoordinatorTests.swift
    └── ProcessSupervisorTests.swift
```

## **8. Testing strategy**

I'd make process management testable without requiring MLX installed.

| Test                   | Approach                           |
| ---------------------- | ---------------------------------- |
| Runtime discovery      | Temporary fake Python environments |
| Model discovery        | Fixture Hugging Face cache         |
| Start/stop             | Fake executable                    |
| Unexpected termination | Child process exits unexpectedly   |
| Startup timeout        | Fake server never responds         |
| HTTP readiness         | Mock URLProtocol                   |
| Configuration          | Codable round-trip tests           |
| Integration            | Actual MLX-LM installation         |

This is especially important for `ProcessSupervisor`: we don't want every test to launch an actual LLM and consume 10–20 GB of memory.

## **9. Definition of done**

MMLX MVP is complete when:

- Runs as a native macOS menu-bar application.
- No Dock icon.
- Discovers an existing MLX-LM installation.
- Discovers locally cached MLX models.
- Supports manually registered models.
- Starts the selected model.
- Shows actual server readiness.
- Stops the managed server reliably.
- Detects crashes and unexpected exits.
- Supports model switching through restart.
- Persists preferences.
- Provides useful diagnostics.
- Is signed and notarized.

## **10. Recommended technical baseline**

| Item          | Decision                    |
| ------------- | --------------------------- |
| Minimum macOS | macOS 14                    |
| Architecture  | arm64                       |
| Swift         | Swift 6                     |
| UI            | SwiftUI                     |
| Menu bar      | MenuBarExtra                |
| State         | Observation                 |
| Persistence   | Codable + UserDefaults      |
| Process       | Foundation.Process          |
| HTTP          | URLSession                  |
| Logging       | OSLog                       |
| Testing       | XCTest                      |
| Distribution  | Developer ID + notarization |

I'd initially distribute outside the Mac App Store, keeping the application lightweight and avoiding unnecessary sandbox restrictions around custom Python environments and process management.

## **11. One final product decision: model switching**

There are two ways to implement model selection:

- **A. Switch model and restart:** selecting another model stops the existing server and starts a new one.
- **B. Keep model selection separate:** select the next model, then explicitly press Restart.

I'd implement B. It's safer and avoids accidentally terminating a server currently being used by another application.

Also, starting an uncached Hugging Face model can trigger a download. MMLX should explain this before launching it rather than making it look like an instantaneous operation.

## **My suggested MVP development order**

I'd resist building the complete UI first.

The first milestone should be extremely simple:

**A SwiftUI menu-bar app that can start and stop&#x20;**`mlx_lm.server`**&#x20;reliably.**

Then add discovery, model selection and visual polish.

That validates the hardest part before investing time in the rest.

Useful technical references:

- [MLX-LM official server documentation](https://github.com/ml-explore/mlx-lm/blob/main/mlx_lm/SERVER.md?utm_source=chatgpt.com)
- [MLX-LM GitHub repository](https://github.com/ml-explore/mlx-lm?pubDate=20260614\&utm_source=chatgpt.com)
- [MLX local inference documentation](https://docs.mlx.app/local/overview?utm_source=chatgpt.com)
- [MLX-LM quickstart](https://docs.mlx.app/local/quickstart?utm_source=chatgpt.com)

**My recommendation:** keep MMLX deliberately boring internally and beautiful externally. One process, one model, one menu-bar icon. That's a much more compelling utility than trying to become another LM Studio.
