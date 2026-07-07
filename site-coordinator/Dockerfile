FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

COPY pyproject.toml README.md ./
COPY src ./src

RUN pip install --no-cache-dir .

ENV COORDINATOR_WORKDIR_ROOT=/var/lib/site-coordinator \
    COORDINATOR_HOST=0.0.0.0 \
    COORDINATOR_PORT=8080

# Run as an unprivileged user — the coordinator spawns subprocesses, so it should
# not be root. (Consider also pinning the base image by digest, e.g.
# python:3.12-slim@sha256:..., for reproducible builds.)
RUN useradd --system --uid 10001 --user-group --home-dir /var/lib/site-coordinator appuser \
    && mkdir -p /var/lib/site-coordinator \
    && chown -R appuser:appuser /var/lib/site-coordinator
USER appuser

EXPOSE 8080
HEALTHCHECK --interval=15s --timeout=3s --retries=3 \
  CMD python -c "import urllib.request, sys; \
    r = urllib.request.urlopen('http://127.0.0.1:8080/v1/healthz', timeout=2); \
    sys.exit(0 if r.status == 200 else 1)"

CMD ["site-coordinator"]
