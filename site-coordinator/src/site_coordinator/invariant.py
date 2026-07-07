"""Privacy-invariant checker.

The coordinator refuses to publish a per-site counts.tsv unless every check
below passes. The checks mirror what the federated-AF demo's run.sh does
at the edge, re-implemented here so the aggregator can't pull leaky data.
Like run.sh, the row scan inspects cell *content* (not just column count) so a
sample identifier smuggled inside a field cannot slip past a well-formed row.

Schema contract (per-site counts, design §2):
    CHROM  POS  REF  ALT  AC  AN     (6 columns, tab-delimited)
"""

from __future__ import annotations

import hashlib
import re
from pathlib import Path

from .models import InvariantCheck, InvariantResult

EXPECTED_COLUMNS = ("CHROM", "POS", "REF", "ALT", "AC", "AN")
EXPECTED_COL_COUNT = len(EXPECTED_COLUMNS)

# Signatures for per-sample *column names* we must never see in the header.
_SAMPLE_ID_PATTERNS: tuple[re.Pattern[str], ...] = (
    re.compile(r"^FORMAT$", re.IGNORECASE),
    re.compile(r"^GT$", re.IGNORECASE),
    re.compile(r"^GENOTYPE", re.IGNORECASE),
    re.compile(r"^SAMPLE", re.IGNORECASE),
    re.compile(r"^IND(IVIDUAL)?", re.IGNORECASE),
    re.compile(r"^HG\d+", re.IGNORECASE),
    re.compile(r"^NA\d+", re.IGNORECASE),
)

# Signatures for per-sample identifiers / genotypes appearing anywhere inside a
# data cell. Aligned with the edge checks: examples/federated-af/run.sh greps
# for ``site[A-Z]_P[0-9]`` and examples/plink-gwas/check.sh for
# ``cohort[A-Z]_(S|FAM)[0-9]``.
_SAMPLE_ID_VALUE_PATTERNS: tuple[re.Pattern[str], ...] = (
    re.compile(r"HG\d{3,}", re.IGNORECASE),
    re.compile(r"NA\d{4,}", re.IGNORECASE),
    re.compile(r"site[A-Z]_P\d", re.IGNORECASE),
    re.compile(r"cohort[A-Z]_(?:S|FAM)\d", re.IGNORECASE),
)

# A well-formed data cell contains only these characters — no whitespace and no
# genotype/assignment separators (``/`` ``|`` ``:`` ``;`` ``=`` ``,`` space),
# which are exactly what a smuggled per-sample record would need.
_FIELD_CHARSET = re.compile(r"^[A-Za-z0-9_.*+-]+$")
_INTEGER = re.compile(r"^\d+$")
# Column indices whose values must be bare non-negative integers.
_INTEGER_COLUMNS = (1, 4, 5)  # POS, AC, AN

# Hard ceiling on per-site counts file size. A legitimate site counts file
# with ~10^7 variants is bounded by ~500 MB; 1 GiB is a generous upper bound.
MAX_FILE_BYTES = 1024 * 1024 * 1024


def _header_is_leaky(header_cells: list[str]) -> list[str]:
    leaked: list[str] = []
    for cell in header_cells:
        if any(pat.match(cell) for pat in _SAMPLE_ID_PATTERNS):
            leaked.append(cell)
    return leaked


def _field_shape_ok(cells: list[str]) -> bool:
    """True if every cell has an allowed character set and the numeric columns
    (POS, AC, AN) are bare non-negative integers."""

    if not all(_FIELD_CHARSET.match(cell) for cell in cells):
        return False
    return all(_INTEGER.match(cells[i]) for i in _INTEGER_COLUMNS)


def _row_sample_leak(cells: list[str]) -> str | None:
    """Return the first cell that carries a per-sample identifier signature."""

    for cell in cells:
        if any(pat.search(cell) for pat in _SAMPLE_ID_VALUE_PATTERNS):
            return cell
    return None


def check_counts_file(path: Path) -> InvariantResult:
    """Run every invariant check on ``path`` and return a structured result."""

    checks: list[InvariantCheck] = []

    if not path.exists():
        checks.append(
            InvariantCheck(
                name="file_exists",
                expected="present",
                observed="missing",
                passed=False,
            )
        )
        return InvariantResult(ok=False, checks=tuple(checks))

    size = path.stat().st_size
    checks.append(
        InvariantCheck(
            name="size_bound",
            expected=f"<= {MAX_FILE_BYTES} bytes",
            observed=str(size),
            passed=size <= MAX_FILE_BYTES,
        )
    )

    with path.open("r", encoding="utf-8", errors="replace") as fh:
        header_line = fh.readline().rstrip("\n").lstrip("#").strip()
        header_cells = [c.strip() for c in header_line.split("\t") if c != ""]

        checks.append(
            InvariantCheck(
                name="counts_columns",
                expected=str(EXPECTED_COL_COUNT),
                observed=str(len(header_cells)),
                passed=len(header_cells) == EXPECTED_COL_COUNT,
            )
        )
        checks.append(
            InvariantCheck(
                name="counts_header_names",
                expected=",".join(EXPECTED_COLUMNS),
                observed=",".join(header_cells[:EXPECTED_COL_COUNT]),
                passed=tuple(c.upper() for c in header_cells[:EXPECTED_COL_COUNT])
                == EXPECTED_COLUMNS,
            )
        )

        leaks = _header_is_leaky(header_cells)
        checks.append(
            InvariantCheck(
                name="no_sample_ids",
                expected="no per-sample column names",
                observed=", ".join(leaks) if leaks else "none",
                passed=not leaks,
            )
        )

        # Scan every data row for structure *and content*. MAX_FILE_BYTES bounds
        # the cost; capping the row count would let a leaky row past the checker
        # on a long file. A column-count mismatch is structural and stops the
        # scan (the file already fails); content violations are recorded so the
        # observed value points at the first offending row.
        bad_row: int | None = None
        bad_shape_row: int | None = None
        bad_id: tuple[int, str] | None = None
        for idx, line in enumerate(fh, start=2):
            if not line.strip():
                continue
            cells = line.rstrip("\n").split("\t")
            if len(cells) != EXPECTED_COL_COUNT:
                bad_row = idx
                break
            if bad_shape_row is None and not _field_shape_ok(cells):
                bad_shape_row = idx
            if bad_id is None:
                leaked = _row_sample_leak(cells)
                if leaked is not None:
                    bad_id = (idx, leaked)
            if bad_shape_row is not None and bad_id is not None:
                break

        checks.append(
            InvariantCheck(
                name="rows_column_count",
                expected=f"{EXPECTED_COL_COUNT} per row",
                observed="ok" if bad_row is None else f"row {bad_row}",
                passed=bad_row is None,
            )
        )
        checks.append(
            InvariantCheck(
                name="rows_field_shape",
                expected="POS/AC/AN integers; no separators or whitespace in any field",
                observed="ok" if bad_shape_row is None else f"row {bad_shape_row}",
                passed=bad_shape_row is None,
            )
        )
        checks.append(
            InvariantCheck(
                name="rows_no_sample_ids",
                expected="no per-sample identifier in any data cell",
                observed="none" if bad_id is None else f"row {bad_id[0]}: {bad_id[1]}",
                passed=bad_id is None,
            )
        )

    ok = all(c.passed for c in checks)
    return InvariantResult(ok=ok, checks=tuple(checks))


def digest_file(path: Path, *, chunk_size: int = 1 << 20) -> str:
    """Return the SHA-256 hex digest of ``path``."""

    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(chunk_size)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()
