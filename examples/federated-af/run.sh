#!/usr/bin/env bash
#
# Federated allele-frequency demo runner.
#
# Generates 3 synthetic VCF shards, stands up a local Bacalhau compute node
# (if needed), runs the Nextflow pipeline, and prints the pooled AF table
# plus a privacy-invariant check that proves no genotypes or sample IDs
# left the shards.
#
# Usage:
#   ./examples/federated-af/run.sh [--skip-build] [--skip-bacalhau]
#
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEMO_DIR="${PROJECT_ROOT}/examples/federated-af"
PLUGIN_VERSION="0.1.0"
PLUGIN_ID="nf-bacalhau"
PLUGIN_DIR="$HOME/.nextflow/plugins/${PLUGIN_ID}-${PLUGIN_VERSION}"
# The nf-bacalhau plugin lives in its own repo now. Point NF_BACALHAU_REPO at a
# local checkout to build+stage it, or pre-install the published plugin
# (plugins { id 'nf-bacalhau@0.1.0' }) and pass --skip-build. PLUGIN_JAR is
# resolved from NF_BACALHAU_REPO in the build step below.
NF_BACALHAU_REPO="${NF_BACALHAU_REPO:-}"
PLUGIN_JAR=""

RUN_DIR="${RUN_DIR:-/tmp/nf-bacalhau-federated-af}"
SHARDS_DIR="${RUN_DIR}/shards"
OUT_DIR="${RUN_DIR}/out"
BACALHAU_API_PORT="${BACALHAU_API_PORT:-1234}"
BACALHAU_LOG="${RUN_DIR}/bacalhau-server.log"
BACALHAU_PID_FILE="${RUN_DIR}/bacalhau-server.pid"

NEXTFLOW_BIN="${NEXTFLOW_BIN:-nextflow}"
NEXTFLOW_MIN_MAJOR=24
NEXTFLOW_MIN_MINOR=10

SKIP_BUILD=false
SKIP_BACALHAU=false
for arg in "$@"; do
  case "$arg" in
    --skip-build)    SKIP_BUILD=true ;;
    --skip-bacalhau) SKIP_BACALHAU=true ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

log()  { printf '\033[1;34m[run]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ok]\033[0m  %s\n' "$*"; }
fail() { printf '\033[1;31m[fail]\033[0m %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Prerequisites
# ---------------------------------------------------------------------------
log "Checking prerequisites"
command -v docker   >/dev/null || fail "docker CLI not found"
command -v bacalhau >/dev/null || fail "bacalhau CLI not found"
command -v python3  >/dev/null || fail "python3 not found"
command -v "$NEXTFLOW_BIN" >/dev/null || \
  fail "Nextflow binary '$NEXTFLOW_BIN' not found. Set NEXTFLOW_BIN (requires Nextflow >=24.10.0)."

# The plugin manifest requires Nextflow >=24.10.0. Parse `nextflow -v` and
# fail fast so users don't pass command -v and then hit a plugin-load error.
nf_version_raw="$("$NEXTFLOW_BIN" -v 2>&1 | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)"
[[ -n "$nf_version_raw" ]] || fail "Could not parse Nextflow version from '$NEXTFLOW_BIN -v'."
nf_major="${nf_version_raw%%.*}"
nf_minor="$(printf '%s' "$nf_version_raw" | cut -d. -f2)"
# Use 10# to force base-10 so a leading zero (e.g. 24.09.x) isn't read as octal.
if (( 10#$nf_major < NEXTFLOW_MIN_MAJOR )) || { (( 10#$nf_major == NEXTFLOW_MIN_MAJOR )) && (( 10#$nf_minor < NEXTFLOW_MIN_MINOR )); }; then
  fail "Nextflow >=${NEXTFLOW_MIN_MAJOR}.${NEXTFLOW_MIN_MINOR}.0 required (plugin manifest), found $nf_version_raw at '$NEXTFLOW_BIN'."
fi
# The plugin is pinned to the 24.10.x LTS line and rejects newer lines (e.g. 25.x)
# at load time. Enforce the upper bound too, so a default 25.x launcher fails with
# this clear message instead of an opaque plugin-load error.
if (( 10#$nf_major > NEXTFLOW_MIN_MAJOR )) || { (( 10#$nf_major == NEXTFLOW_MIN_MAJOR )) && (( 10#$nf_minor > NEXTFLOW_MIN_MINOR )); }; then
  fail "Nextflow ${NEXTFLOW_MIN_MAJOR}.${NEXTFLOW_MIN_MINOR}.x (LTS) required; found $nf_version_raw at '$NEXTFLOW_BIN'. The nf-bacalhau plugin rejects newer lines — use the official launcher with NXF_VER=24.10.0 (Homebrew's nextflow ignores NXF_VER)."
fi

docker info >/dev/null 2>&1 || fail "Docker daemon is not running"

# Autodetect Java 17 for Nextflow.
if [[ -z "${JAVA_HOME:-}" ]] || [[ ! -x "${JAVA_HOME}/bin/java" ]]; then
  for candidate in \
      /opt/homebrew/opt/openjdk@17 \
      /usr/local/opt/openjdk@17 \
      "$(/usr/libexec/java_home -v 17 2>/dev/null || true)"; do
    if [[ -n "$candidate" && -x "$candidate/bin/java" ]]; then
      export JAVA_HOME="$candidate"
      export PATH="$JAVA_HOME/bin:$PATH"
      break
    fi
  done
fi
command -v java >/dev/null || fail "Java 17 not found — install openjdk@17 or export JAVA_HOME."

mkdir -p "$RUN_DIR"

# ---------------------------------------------------------------------------
# Build + stage the nf-bacalhau plugin (from its own repo)
# ---------------------------------------------------------------------------
if ! $SKIP_BUILD; then
  [[ -n "$NF_BACALHAU_REPO" ]] || fail "Set NF_BACALHAU_REPO to a local nf-bacalhau checkout, or pass --skip-build to use a registry-installed plugin."
  [[ -x "$NF_BACALHAU_REPO/gradlew" ]] || fail "No gradlew under NF_BACALHAU_REPO=$NF_BACALHAU_REPO"
  log "Building nf-bacalhau plugin from $NF_BACALHAU_REPO"
  (cd "$NF_BACALHAU_REPO" && ./gradlew --quiet assemble)
  PLUGIN_JAR="${NF_BACALHAU_REPO}/build/libs/${PLUGIN_ID}-${PLUGIN_VERSION}.jar"
  [[ -f "$PLUGIN_JAR" ]] || fail "Plugin JAR not found at $PLUGIN_JAR"

  log "Staging plugin to $PLUGIN_DIR"
  rm -rf "$PLUGIN_DIR"
  mkdir -p "$PLUGIN_DIR/classes" "$PLUGIN_DIR/lib"
  cp "$PLUGIN_JAR" "$PLUGIN_DIR/lib/"
  (cd "$PLUGIN_DIR/classes" && unzip -oq "$PLUGIN_JAR")
else
  log "Skipping plugin build; using already-installed nf-bacalhau (registry or pre-staged)"
fi

# ---------------------------------------------------------------------------
# Local Bacalhau compute node
# ---------------------------------------------------------------------------
is_bacalhau_up() {
  curl -fsS "http://localhost:${BACALHAU_API_PORT}/api/v1/agent/alive" >/dev/null 2>&1
}

if ! $SKIP_BACALHAU; then
  if is_bacalhau_up; then
    log "Bacalhau node already running on :${BACALHAU_API_PORT}"
  else
    log "Starting local Bacalhau node (log: $BACALHAU_LOG)"
    nohup bacalhau serve \
      --orchestrator \
      --compute \
      --name=local-node \
      -c "API.Port=${BACALHAU_API_PORT}" \
      -c "Compute.AllowListedLocalPaths=/tmp/**:rw,/private/tmp/**:rw" \
      >"$BACALHAU_LOG" 2>&1 &
    echo $! > "$BACALHAU_PID_FILE"
    for _ in $(seq 1 30); do
      is_bacalhau_up && break
      sleep 1
    done
    is_bacalhau_up || { tail -40 "$BACALHAU_LOG"; fail "Bacalhau failed to come up"; }
    ok "Bacalhau node ready (pid $(cat "$BACALHAU_PID_FILE"))"
  fi
fi

# ---------------------------------------------------------------------------
# Generate synthetic shards
# ---------------------------------------------------------------------------
log "Generating 3 synthetic shards under $SHARDS_DIR"
rm -rf "$SHARDS_DIR"
python3 "${DEMO_DIR}/generate-shards.py" --out-dir "$SHARDS_DIR"

# ---------------------------------------------------------------------------
# Run the pipeline
# ---------------------------------------------------------------------------
log "Running pipeline (work dir: $RUN_DIR/work)"
cd "$RUN_DIR"
rm -rf work .nextflow* out
"$NEXTFLOW_BIN" run "${DEMO_DIR}/main.nf" \
  -c "${DEMO_DIR}/nextflow.config" \
  --shards_dir "$SHARDS_DIR" \
  --out_dir    "$OUT_DIR"

# ---------------------------------------------------------------------------
# Result + privacy-invariant check
# ---------------------------------------------------------------------------
pooled="${OUT_DIR}/pooled_af.tsv"
[[ -f "$pooled" ]] || fail "Pipeline did not produce $pooled"

log "Pooled allele-frequency table (first 10 rows):"
column -t -s $'\t' "$pooled" | head -11

log "Privacy-invariant check:"
# Input shard: should have 9 fixed cols + 20 sample cols = 29.
shard_ncol=$(awk '/^#CHROM/ {print NF; exit}' "$SHARDS_DIR/siteA.vcf")
printf '  shard VCF columns:       %s  (9 fixed + 20 samples)\n' "$shard_ncol"

# Per-shard count file: MUST be 6 columns, no genotypes.
counts_ncol=$(awk 'NR==1 {print NF; exit}' "$RUN_DIR/work"/*/*/*.counts.tsv 2>/dev/null | head -1)
printf '  per-shard counts cols:   %s  (expect 6)\n' "$counts_ncol"

# Pooled TSV: MUST be 7 columns, no sample IDs.
pooled_ncol=$(awk 'NR==1 {print NF; exit}' "$pooled")
printf '  pooled TSV columns:      %s  (expect 7)\n' "$pooled_ncol"

if [[ "$counts_ncol" != "6" ]]; then
  fail "per-shard counts has the wrong number of columns — genotypes may have leaked"
fi
if [[ "$pooled_ncol" != "7" ]]; then
  fail "pooled TSV has the wrong number of columns — genotypes may have leaked"
fi
if grep -Eq 'site[A-Z]_P[0-9]' "$pooled" "$RUN_DIR/work"/*/*/*.counts.tsv 2>/dev/null; then
  fail "sample IDs leaked into an output file"
fi
ok "No genotype columns or sample IDs left any shard. Federation invariant holds."

log "Done. See $pooled for the full table."
