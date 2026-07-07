# Testing with Docker

> **Note:** The `nf-bacalhau` Nextflow plugin — including its Gradle/JDK 21 build
> and test suite — now lives in its own repository,
> [`shukwong/nf-bacalhau`](https://github.com/shukwong/nf-bacalhau). This research
> repo contains **no** plugin source or Gradle build, so the old `gradle test`
> Docker recipe no longer applies here. Build/test the plugin in its own repo.

This repo's components are tested with their native toolchains (see
[CONTRIBUTING.md](CONTRIBUTING.md) and the CI workflow in
`.github/workflows/ci.yml`). Docker is used to **run** the site coordinator, not
to build it.

## Site coordinator

The coordinator ships a `Dockerfile` and `docker-compose.yaml`. To build and run
it in a container:

```bash
cd site-coordinator
docker compose up --build
# health check:
curl -s http://localhost:8080/v1/healthz
```

To run its test suite (ruff + mypy + pytest) in a clean Python image:

```bash
docker run --rm -v "$PWD/site-coordinator":/app -w /app python:3.12-slim \
    bash -c "pip install -e '.[dev]' && ruff check . && mypy && pytest"
```

## Dashboard

```bash
docker run --rm -v "$PWD/dashboard":/app -w /app node:22-slim \
    bash -c "npm ci && npm run lint && npm run typecheck && npm test && npm run build"
```

## Examples

The end-to-end examples need Docker, the `bacalhau` CLI, Nextflow 24.10.x, and the
`nf-bacalhau` plugin; they are not run inside a single container. See
[`examples/plink-gwas/README.md`](examples/plink-gwas/README.md) and
[`examples/federated-af/README.md`](examples/federated-af/README.md).
