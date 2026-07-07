"""Unit tests for the real NextflowLauncher (no subprocess is spawned).

The coordinator suite otherwise substitutes FakeLauncher everywhere, so the
argv assembly and the pipeline-root confinement guard — the exact contract with
the external nf-bacalhau plugin — would be uncovered without these.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from site_coordinator.launcher import (
    LaunchSpec,
    NextflowLauncher,
    resolve_pipeline_path,
)

pytestmark = pytest.mark.unit


def _spec(tmp_path: Path, *, pipeline_ref: str = "main.nf") -> LaunchSpec:
    return LaunchSpec(
        run_id="fr-x",
        shard_ref="s1",
        pipeline_ref=pipeline_ref,
        config_ref=None,
        pipeline_root=tmp_path / "pipeline",
        workdir=tmp_path / "wd",
        nextflow_binary="nextflow",
        counts_filename="counts.tsv",
    )


def test_describe_command_includes_shard_and_out_dir(tmp_path: Path) -> None:
    desc = NextflowLauncher().describe_command(_spec(tmp_path))
    assert "nextflow run" in desc
    assert "--shard_ref s1" in desc
    assert "--out_dir" in desc


def test_resolve_pipeline_path_accepts_relative(tmp_path: Path) -> None:
    root = tmp_path / "pipeline"
    resolved = resolve_pipeline_path(root, "sub/main.nf")
    assert resolved == (root / "sub" / "main.nf").resolve()
    assert resolved.is_relative_to(root.resolve())


@pytest.mark.parametrize("bad", ["/etc/evil.nf", "../../evil.nf", "..", "a/../../b.nf"])
def test_resolve_pipeline_path_rejects_escape(tmp_path: Path, bad: str) -> None:
    with pytest.raises(ValueError):
        resolve_pipeline_path(tmp_path / "pipeline", bad)
