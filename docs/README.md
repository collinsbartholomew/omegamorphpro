# LiveMorph desktop and API repository

The repository contains native Qt desktop clients and a shared Rust/Actix-web backend. LiveMorph's current morph path uses the Decart C++ SDK with LiveKit, not an embedded browser or a GStreamer `webrtcbin` morph pipeline. GStreamer remains a build/runtime dependency and is used by LiveMorph's recorder; the local MJPEG server is a separate output path.

## Repository layout

| Path | Role |
|------|------|
| `apps/livemorph/` | LiveMorph Qt 6/C++20 QML client, tests, and packaging scripts |
| `apps/omegamorph/` | OmegaMorph desktop client sources and its own documentation/tests |
| `apps/common/` | Shared Qt libraries: legacy GStreamer WebRTC peer code, local MJPEG stream server, and online/JSON i18n |
| `backend/` | Rust API for auth, product data, credits, payments, and Decart realtime control |
| `docker-compose.yml` | Loopback-published MongoDB 7 and API development stack |
| `verify.sh` | Manual backend/frontend verification entry point; requires the configured dependencies and test environment |
| `docs/` | Deployment notes plus historical audit, parity, and status reports |

The backend toolchain is **Rust 1.88**, pinned by `backend/rust-toolchain.toml` and declared in `backend/Cargo.toml`. Historical files in `docs/` are not, by themselves, evidence of current behavior or a current verification run.

## Backend quick start

From the repository root:

```bash
cp backend/.env.example backend/.env
# Edit JWT_SECRET, MONGODB_URI, DECART_API_KEY, and any optional providers.
docker compose up -d
```

The bundled Compose configuration uses `RUST_ENV=development`, publishes MongoDB on `127.0.0.1:27017`, and publishes the API on `127.0.0.1:3874`. It does not read `backend/.env` for Compose variable interpolation; that file is supplied to the container with `env_file`. See `docs/DEPLOYMENT.md` before using a different database or exposure model.

To run without Compose, start MongoDB separately and then run:

```bash
cd backend
./run.sh release
```

The example backend configuration listens on `127.0.0.1:3874`.

## LiveMorph desktop build

Install the Qt, GStreamer, compiler, OpenSSL (Linux), Decart C++ SDK, and compatible LiveKit C++ SDK prerequisites described in `apps/livemorph/packaging/README.md`. Then run from the repository root:

```bash
cd apps/livemorph
cp .env.example .env
# Set LIVEMORPH_API_URL in .env to the backend HTTP(S) origin.
cmake -S . -B build \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH=/path/to/Qt \
  -DDECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk
cmake --build build --parallel
```

`DECART_LIVEKIT_LOCAL_DIR` is the LiveKit SDK prefix. `LIVEMORPH_ENABLE_DECART_SDK` defaults to `ON`, and CMake fetches Decart C++ SDK v0.3.3. The app does not require Qt WebEngine, WebChannel, or Chromium.

For the runtime-staged Linux directory:

```bash
./packaging/deploy-linux.sh build/bin/LiveMorph
./build/bin/dist/LiveMorph.sh --verify-qml
```

macOS and Windows commands, required LiveKit libraries, GStreamer recording elements, and packaging limitations are documented in `apps/livemorph/packaging/README.md`. In particular, macOS packaging does not bundle GStreamer, and none of the packaging scripts proves a live Decart session or a clean-machine installation.

OAuth/payment callbacks use `omegarevelation://`; legacy `livemorph://` handlers remain in the packaging metadata.

## Translation workflow

LiveMorph has one English `lupdate` source catalog at `apps/livemorph/i18n/livemorph_en.ts`. After changing translatable strings:

```bash
cd apps/livemorph
lupdate qml src -ts i18n/livemorph_en.ts -no-obsolete
```

At runtime, `I18nManager` parses the embedded English `.ts` resource, downloads non-English translations as needed, caches them as JSON, and installs a `JsonTranslator`. It does not depend on a set of per-language `.qm` catalogs. See `apps/livemorph/i18n/README.md` for cache and offline behavior.

## Verification and automation

There is no `.github/workflows/` directory and no repository CI workflow that runs the backend or frontend suites. The available checks are manual entry points, including:

```bash
# From the repository root, after configuring the required test environment:
bash verify.sh

# Backend-only compile/test entry points:
cd backend
cargo check
cargo test
```

`verify.sh` can build the frontend, start an isolated local backend, and run integration/QML/hygiene checks; its prerequisites and side effects are in the script. No command or test result is asserted by this documentation.
