# Mobile audit

Taken from the repository at `72327c0`, before the Android app was added.

## What exists

- `frontend/`: a static JavaScript editor, no framework or build step.
- `backend/`: FastAPI plus FFmpeg. A recording is uploaded, edited as a job on disk and rendered on the server.
- Speech and picture models run on the server: DeepFilterNet3 (noise), Kokoro (narration) and person segmentation (backgrounds).
- `integrations/` holds the ChatGPT plugin. `render.yaml` and `Dockerfile` deploy freeedit.srbmaury.com.

## What that means for a phone app

| Finding | Decision |
|---|---|
| The API has no user accounts, and a job is reachable by its ID | The app does not call it. Adding phone uploads would first need authentication, quotas and a retention policy. |
| The hosted service limits upload size and length, and runs on a small plan | Editing and export run on the phone. |
| Rendering depends on FFmpeg | The app uses Android Media3 and shares no rendering code. Results can differ slightly from the web editor. |
| Web projects (`.freeedit.json` v2) refer to server jobs | Phone projects use their own versioned format. No import between them yet. |
| Silence rules are well defined | Reimplemented with the same defaults: −35 dB, 0.5 s, and 0.1 s kept on each side. |

Nothing in `backend/`, `frontend/`, `integrations/` or the deployment was changed.
