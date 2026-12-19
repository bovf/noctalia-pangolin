#!/usr/bin/env python3
"""Unit and local end-to-end tests for scripts/publish-community-pr.py."""

from __future__ import annotations

import importlib.util
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any


REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / "scripts" / "publish-community-pr.py"

spec = importlib.util.spec_from_file_location("publish_community_pr", SCRIPT_PATH)
assert spec is not None and spec.loader is not None
pub = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = pub
spec.loader.exec_module(pub)


# Exact upstream template checks mirrored from
# noctalia-dev/community-plugins/.github/workflows/scripts/enforce-pr-template.py
UPSTREAM_MARKER = "<!-- noctalia-pr-template:v1 -->"
UPSTREAM_HEADINGS = (
    "## Plugin",
    "## What it does",
    "## External dependencies",
    "## Testing",
    "## Screenshots / Videos",
    "## Checklist",
    "## Code review attestation",
)
UPSTREAM_FIELDS = (
    "- **Id:**",
    "- **Noctalia version tested against:**",
    "- **Plugin API level:**",
)
UPSTREAM_MANDATORY_ITEMS = (
    "The directory name matches the part of `id` after the `/` in `plugin.toml` exactly.",
    "It ships `plugin.toml`, `README.md`, `thumbnail.webp`, and `translations/en.json`.",
    "`README.md` follows the [README template](https://github.com/noctalia-dev/community-plugins/blob/main/README_TEMPLATE.md), documents every entry id and dependency, and includes exact panel IPC commands and launcher prefixes where applicable.",
    "`thumbnail.webp` is present and relevant; for a new plugin I created it with the [thumbnail generator](https://assets.noctalia.dev/plugins/thumbnail-generator.html), and for an update I regenerated it with the generator if the visual identity or user-facing appearance changed.",
    "`version` follows semver and is bumped in this PR; `plugin_api` is the oldest API level this plugin requires.",
    "Every non-English translation in this PR uses a locale supported by Noctalia core, and I can read, write, and understand that language well enough to review and maintain it (no unreviewed machine/LLM translations).",
    "I did not edit `catalog.toml`; CI generates it.",
    "This PR touches exactly one plugin directory.",
    "The code is readable and not obfuscated, minified, or generated.",
    "Code identifiers and code comments are in English.",
    "It does not download and execute remote code.",
    "Every network call, filesystem write, and spawned process is something the description above accounts for.",
    "I have the right to publish this code under the `license` declared in `plugin.toml`.",
)
UPSTREAM_COMPOSITOR_ITEMS = (
    "Tested on Niri",
    "Tested on Hyprland",
    "Tested on Sway",
    "Tested on another compositor:",
)


def _git(args: list[str], cwd: Path) -> str:
    proc = subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        capture_output=True,
        text=True,
        check=True,
    )
    return proc.stdout


def _make_writable_tree(root: Path) -> None:
    import os
    for dirpath, _, filenames in os.walk(root):
        os.chmod(dirpath, os.stat(dirpath).st_mode | 0o700)
        for fn in filenames:
            fp = Path(dirpath) / fn
            os.chmod(fp, os.stat(fp).st_mode | 0o600)


def _init_upstream_and_fork(tmp: Path, *, include_pangolin: bool = False, extra_locale: bool = False) -> tuple[Path, Path]:
    """Create local bare upstream.git and fork.git repos simulating GitHub."""
    upstream_bare = tmp / "upstream.git"
    fork_bare = tmp / "fork.git"
    seed = tmp / "seed"
    upstream_bare.mkdir()
    seed.mkdir()

    _git(["init", "--bare", "-b", "main"], cwd=upstream_bare)
    _git(["init", "-b", "main"], cwd=seed)
    _git(["config", "user.name", "Maintainer"], cwd=seed)
    _git(["config", "user.email", "maintainer@example.com"], cwd=seed)

    (seed / "catalog.toml").write_text("# auto-generated catalog\n", encoding="utf-8")
    (seed / "other-plugin").mkdir()
    (seed / "other-plugin" / "plugin.toml").write_text('id = "alice/other-plugin"\n', encoding="utf-8")

    if include_pangolin:
        shutil.copytree(REPO_ROOT / "pangolin", seed / "pangolin")
        _make_writable_tree(seed / "pangolin")
        if extra_locale:
            (seed / "pangolin" / "translations" / "fr.json").write_text(
                '{"panel": {"title": "Pangolin FR"}}\n',
                encoding="utf-8",
            )

    _git(["add", "."], cwd=seed)
    _git(["commit", "-m", "initial upstream"], cwd=seed)
    _git(["remote", "add", "origin", str(upstream_bare)], cwd=seed)
    _git(["push", "origin", "main"], cwd=seed)

    _git(["clone", "--bare", str(upstream_bare), str(fork_bare)], cwd=tmp)
    return upstream_bare, fork_bare


def _copy_source_repo(tmp: Path) -> Path:
    src = tmp / "source-repo"
    src.mkdir()
    shutil.copytree(REPO_ROOT / "pangolin", src / "pangolin")
    _make_writable_tree(src / "pangolin")
    return src


class PublishCommunityTests(unittest.TestCase):
    def test_validate_real_pangolin_plugin(self) -> None:
        meta = pub.validate_local_plugin(REPO_ROOT / "pangolin")
        self.assertEqual(meta.plugin_id, "bovf/pangolin")
        self.assertEqual(meta.slug, "pangolin")
        self.assertEqual(meta.author, "bovf")
        self.assertGreaterEqual(meta.plugin_api, 43)

    def test_validate_rejects_extra_non_english_locale(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            src = _copy_source_repo(Path(td))
            (src / "pangolin" / "translations" / "de.json").write_text("{}\n", encoding="utf-8")
            with self.assertRaises(pub.PublishError) as ctx:
                pub.validate_local_plugin(src / "pangolin")
            self.assertIn("translations/en.json only", str(ctx.exception))

    def test_validate_rejects_raw_html_in_readme(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            src = _copy_source_repo(Path(td))
            readme = src / "pangolin" / "README.md"
            readme.write_text(readme.read_text(encoding="utf-8") + "\n<div>bad</div>\n", encoding="utf-8")
            with self.assertRaises(pub.PublishError) as ctx:
                pub.validate_local_plugin(src / "pangolin")
            self.assertIn("raw HTML", str(ctx.exception))

    def test_refuses_direct_write_to_upstream(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            with self.assertRaises(pub.PublishError) as ctx:
                pub.run_publish(
                    repo_root=REPO_ROOT,
                    plugin_subdir="pangolin",
                    upstream_repo="noctalia-dev/community-plugins",
                    upstream_branch="main",
                    fork_repo="noctalia-dev/community-plugins",
                    sync_branch="sync/pangolin",
                    dry_run=True,
                    token=None,
                    source_repo_url="https://github.com/bovf/noctalia-pangolin",
                    git_author_name="bovf",
                    git_author_email="bovf@users.noreply.github.com",
                )
            self.assertIn("direct upstream writes are forbidden", str(ctx.exception))

    def test_new_plugin_dry_run_and_pr_template_compliance(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            upstream_bare, _ = _init_upstream_and_fork(tmp, include_pangolin=False)
            preview = tmp / "preview.md"

            res = pub.run_publish(
                repo_root=REPO_ROOT,
                plugin_subdir="pangolin",
                upstream_repo="noctalia-dev/community-plugins",
                upstream_branch="main",
                fork_repo="bovf/community-plugins",
                sync_branch="sync/pangolin",
                dry_run=True,
                token=None,
                source_repo_url="https://github.com/bovf/noctalia-pangolin",
                git_author_name="bovf",
                git_author_email="bovf@users.noreply.github.com",
                preview_out=preview,
                upstream_git_url=str(upstream_bare),
            )

            self.assertEqual(res["status"], "dry_run")
            self.assertEqual(res["mode"], "new")
            self.assertTrue(all(p.startswith("pangolin/") for p in res["changed_files"]))
            self.assertNotIn("catalog.toml", res["changed_files"])
            self.assertTrue(preview.is_file())

            body = res["pr_body"]
            norm = " ".join(body.split())
            lines = {line.strip() for line in body.splitlines()}

            self.assertIn(UPSTREAM_MARKER, norm)
            for heading in UPSTREAM_HEADINGS:
                self.assertIn(heading, lines)
            for field in UPSTREAM_FIELDS:
                self.assertIn(field, norm)
            self.assertIn("- [x] New plugin", norm)
            self.assertIn("- [ ] Update to an existing plugin (version bumped in `plugin.toml`)", norm)
            for item in UPSTREAM_COMPOSITOR_ITEMS + UPSTREAM_MANDATORY_ITEMS:
                # Must stay unchecked in automated Draft PR until human verifies!
                self.assertIn(f"- [ ] {item}", norm)
            for helper in ("`stat`", "`readlink`", "`env`"):
                self.assertIn(helper, body)

    def test_new_plugin_live_pushes_to_fork_only_and_creates_draft_pr(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            upstream_bare, fork_bare = _init_upstream_and_fork(tmp, include_pangolin=False)
            upstream_head_before = _git(["rev-parse", "main"], cwd=upstream_bare).strip()

            api_calls: list[tuple[str, str, dict[str, Any] | None]] = []

            def fake_api(api_base: str, path: str, token: str, *, method: str = "GET", payload=None):
                api_calls.append((method, path, payload))
                if method == "GET":
                    return []
                if method == "POST":
                    return {"number": 42, "html_url": "https://github.com/noctalia-dev/community-plugins/pull/42", "draft": True}
                raise AssertionError(f"unexpected API call: {method} {path}")

            res = pub.run_publish(
                repo_root=REPO_ROOT,
                plugin_subdir="pangolin",
                upstream_repo="noctalia-dev/community-plugins",
                upstream_branch="main",
                fork_repo="bovf/community-plugins",
                sync_branch="sync/pangolin",
                dry_run=False,
                token="fake-token",
                source_repo_url="https://github.com/bovf/noctalia-pangolin",
                git_author_name="bovf",
                git_author_email="bovf@users.noreply.github.com",
                upstream_git_url=str(upstream_bare),
                fork_git_url=str(fork_bare),
                api_request_fn=fake_api,
            )

            self.assertEqual(res["status"], "created_draft_pr")
            self.assertTrue(res["draft"])
            self.assertEqual(res["pr_number"], 42)

            # Upstream bare repo must remain completely untouched.
            upstream_head_after = _git(["rev-parse", "main"], cwd=upstream_bare).strip()
            self.assertEqual(upstream_head_before, upstream_head_after)
            upstream_refs = _git(["for-each-ref", "--format=%(refname)"], cwd=upstream_bare).splitlines()
            self.assertEqual(upstream_refs, ["refs/heads/main"])

            # Fork bare repo must have sync/pangolin touching ONLY pangolin/.
            diff_files = _git(
                ["diff-tree", "--no-commit-id", "--name-only", "-r", "sync/pangolin"],
                cwd=fork_bare,
            ).splitlines()
            self.assertTrue(diff_files)
            self.assertTrue(all(f.startswith("pangolin/") for f in diff_files))

            # Verify Draft PR payload.
            post_calls = [c for c in api_calls if c[0] == "POST"]
            self.assertEqual(len(post_calls), 1)
            payload = post_calls[0][2]
            assert payload is not None
            self.assertTrue(payload["draft"])
            self.assertEqual(payload["head"], "bovf:sync/pangolin")
            self.assertEqual(payload["base"], "main")

    def test_update_noop_and_version_bump_enforcement_and_locale_preservation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            upstream_bare, fork_bare = _init_upstream_and_fork(
                tmp, include_pangolin=True, extra_locale=True
            )
            src = _copy_source_repo(tmp)

            # 1. Identical source -> clean no-op (even with upstream fr.json preserved!).
            noop = pub.run_publish(
                repo_root=src,
                plugin_subdir="pangolin",
                upstream_repo="noctalia-dev/community-plugins",
                upstream_branch="main",
                fork_repo="bovf/community-plugins",
                sync_branch="sync/pangolin",
                dry_run=True,
                token=None,
                source_repo_url="https://github.com/bovf/noctalia-pangolin",
                git_author_name="bovf",
                git_author_email="bovf@users.noreply.github.com",
                upstream_git_url=str(upstream_bare),
            )
            self.assertEqual(noop["status"], "noop")
            self.assertEqual(noop["preserved_locales"], ["fr.json"])

            # 2. Change code WITHOUT bumping version -> rejected.
            widget = src / "pangolin" / "widget.luau"
            widget.write_text(widget.read_text(encoding="utf-8") + "\n-- test update\n", encoding="utf-8")
            with self.assertRaises(pub.PublishError) as ctx:
                pub.run_publish(
                    repo_root=src,
                    plugin_subdir="pangolin",
                    upstream_repo="noctalia-dev/community-plugins",
                    upstream_branch="main",
                    fork_repo="bovf/community-plugins",
                    sync_branch="sync/pangolin",
                    dry_run=True,
                    token=None,
                    source_repo_url="https://github.com/bovf/noctalia-pangolin",
                    git_author_name="bovf",
                    git_author_email="bovf@users.noreply.github.com",
                    upstream_git_url=str(upstream_bare),
                )
            self.assertIn("not greater than upstream version", str(ctx.exception))

            # 3. Bump patch version and verify existing open PR is updated (not duplicated)
            #    and upstream fr.json is preserved in the fork commit!
            manifest = src / "pangolin" / "plugin.toml"
            manifest_text = manifest.read_text(encoding="utf-8")
            cur_ver = pub.validate_local_plugin(src / "pangolin").version
            maj, min_v, pat = pub.parse_semver(cur_ver)
            bumped_ver = f"{maj}.{min_v}.{pat + 1}"
            manifest.write_text(
                manifest_text.replace(f'version = "{cur_ver}"', f'version = "{bumped_ver}"', 1),
                encoding="utf-8",
            )

            api_calls: list[tuple[str, str, dict[str, Any] | None]] = []

            def fake_api_existing(api_base: str, path: str, token: str, *, method: str = "GET", payload=None):
                api_calls.append((method, path, payload))
                if method == "GET":
                    return [
                        {
                            "number": 77,
                            "title": f"chore(pangolin): update bovf/pangolin to v{cur_ver}",
                            "body": "user edited body with screenshots",
                            "html_url": "https://github.com/noctalia-dev/community-plugins/pull/77",
                            "draft": True,
                            "head": {"label": "bovf:sync/pangolin", "user": {"login": "bovf"}},
                        }
                    ]
                if method == "PATCH":
                    return {"number": 77, "html_url": "https://github.com/noctalia-dev/community-plugins/pull/77", "draft": True}
                raise AssertionError(f"unexpected API call: {method} {path}")

            updated = pub.run_publish(
                repo_root=src,
                plugin_subdir="pangolin",
                upstream_repo="noctalia-dev/community-plugins",
                upstream_branch="main",
                fork_repo="bovf/community-plugins",
                sync_branch="sync/pangolin",
                dry_run=False,
                token="fake-token",
                source_repo_url="https://github.com/bovf/noctalia-pangolin",
                git_author_name="bovf",
                git_author_email="bovf@users.noreply.github.com",
                upstream_git_url=str(upstream_bare),
                fork_git_url=str(fork_bare),
                api_request_fn=fake_api_existing,
            )

            self.assertEqual(updated["status"], "updated_pr")
            self.assertEqual(updated["pr_number"], 77)
            self.assertEqual(updated["preserved_locales"], ["fr.json"])

            # Verify PATCH did not overwrite human-edited PR body by default.
            patch_calls = [c for c in api_calls if c[0] == "PATCH"]
            self.assertEqual(len(patch_calls), 1)
            self.assertEqual(patch_calls[0][2], {"title": f"chore(pangolin): update bovf/pangolin to v{bumped_ver}"})

            # Verify fr.json still exists in sync/pangolin tree on fork.
            tree_files = _git(["ls-tree", "-r", "--name-only", "sync/pangolin"], cwd=fork_bare).splitlines()
            self.assertIn("pangolin/translations/fr.json", tree_files)

    def test_refuses_duplicate_pr_from_other_branch(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            upstream_bare, fork_bare = _init_upstream_and_fork(tmp, include_pangolin=False)

            def fake_api_conflict(api_base: str, path: str, token: str, *, method: str = "GET", payload=None):
                if method == "GET":
                    return [
                        {
                            "number": 99,
                            "title": "feat: add bovf/pangolin",
                            "body": "- **Id:** `bovf/pangolin`",
                            "html_url": "https://github.com/noctalia-dev/community-plugins/pull/99",
                            "draft": False,
                            "head": {"label": "bovf:manual-pangolin-pr", "user": {"login": "bovf"}},
                        }
                    ]
                raise AssertionError("should not push or mutate when conflicting PR exists")

            with self.assertRaises(pub.PublishError) as ctx:
                pub.run_publish(
                    repo_root=REPO_ROOT,
                    plugin_subdir="pangolin",
                    upstream_repo="noctalia-dev/community-plugins",
                    upstream_branch="main",
                    fork_repo="bovf/community-plugins",
                    sync_branch="sync/pangolin",
                    dry_run=False,
                    token="fake-token",
                    source_repo_url="https://github.com/bovf/noctalia-pangolin",
                    git_author_name="bovf",
                    git_author_email="bovf@users.noreply.github.com",
                    upstream_git_url=str(upstream_bare),
                    fork_git_url=str(fork_bare),
                    api_request_fn=fake_api_conflict,
                )
            self.assertIn("refusing to open duplicate PR", str(ctx.exception))
            # Fork must not have received a push when aborted early.
            fork_refs = _git(["for-each-ref", "--format=%(refname)"], cwd=fork_bare).splitlines()
            self.assertEqual(fork_refs, ["refs/heads/main"])

    def test_paginates_open_prs_past_page_one(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            upstream_bare, fork_bare = _init_upstream_and_fork(tmp, include_pangolin=False)
            seen_pages: list[str] = []

            def fake_api_paged(api_base: str, path: str, token: str, *, method: str = "GET", payload=None):
                if method == "GET":
                    seen_pages.append(path)
                    if "&page=1" in path:
                        return [
                            {"number": i, "title": f"other {i}", "body": "", "head": {"label": f"u{i}:b", "user": {"login": f"u{i}"}}}
                            for i in range(1, 101)
                        ]
                    if "&page=2" in path:
                        return [
                            {
                                "number": 1835,
                                "title": "feat(pangolin): add bovf/pangolin v1.0.0",
                                "body": "existing",
                                "html_url": "https://github.com/noctalia-dev/community-plugins/pull/1835",
                                "draft": True,
                                "head": {"label": "bovf:sync/pangolin", "user": {"login": "bovf"}},
                            }
                        ]
                    return []
                if method == "PATCH":
                    return {"number": 1835, "html_url": "https://github.com/noctalia-dev/community-plugins/pull/1835", "draft": True}
                raise AssertionError(f"unexpected API call: {method} {path}")

            res = pub.run_publish(
                repo_root=REPO_ROOT,
                plugin_subdir="pangolin",
                upstream_repo="noctalia-dev/community-plugins",
                upstream_branch="main",
                fork_repo="bovf/community-plugins",
                sync_branch="sync/pangolin",
                dry_run=False,
                token="fake-token",
                source_repo_url="https://github.com/bovf/noctalia-pangolin",
                git_author_name="bovf",
                git_author_email="bovf@users.noreply.github.com",
                upstream_git_url=str(upstream_bare),
                fork_git_url=str(fork_bare),
                api_request_fn=fake_api_paged,
            )
            self.assertEqual(res["status"], "updated_pr")
            self.assertEqual(res["pr_number"], 1835)
            self.assertEqual(len(seen_pages), 2)


if __name__ == "__main__":
    unittest.main()
