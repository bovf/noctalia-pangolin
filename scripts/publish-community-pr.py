#!/usr/bin/env python3
"""Validate and prepare or publish a community-plugins PR for bovf/pangolin.

This script enforces upstream noctalia-dev/community-plugins rules before
opening or updating a reviewable Draft PR from a fork:

- Scopes all file synchronization strictly to the single plugin directory
  (`pangolin/`). Never edits `catalog.toml` or any file outside `pangolin/`.
- Preserves upstream non-English `translations/*.json` files managed by
  Noctalia Translate (i18n.noctalia.dev).
- Refuses direct writes to the upstream repository; pushes only to a separate
  fork branch (`sync/pangolin` by default).
- Requires a strict semver bump in `pangolin/plugin.toml` when updating an
  existing upstream plugin, and exits cleanly with no-op when unchanged.
- Prevents duplicate open PRs for the plugin.
- Opens new PRs as Draft using the exact `<!-- noctalia-pr-template:v1 -->`
  structure, leaving human testing, checklist, and attestation boxes unchecked
  so the author reviews and verifies before marking Ready for Review.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import tomllib
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable


SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
ID_SEGMENT_RE = re.compile(r"^[a-z0-9][a-z0-9._-]*$")
TRANSLATION_SEGMENT_RE = re.compile(r"^[a-z0-9-][a-z0-9_-]*$")
DESCRIPTION_MAX_CHARS = 120
THUMBNAIL_SIZE = (960, 540)
THUMBNAIL_MAX_BYTES = 512 * 1024
MAX_PLUGIN_FILES = 200
REQUIRED_PLUGIN_FILES = ("plugin.toml", "README.md", "thumbnail.webp", "translations/en.json")

ALLOWED_TAGS = {
    "ai", "animation", "arch", "audio", "bar", "clock", "countdown", "demo",
    "debian", "desktop", "development", "emoticon", "fedora", "fun", "gaming",
    "gentoo", "hardware", "hyprland", "indicator", "labwc", "language",
    "launcher", "mangowc", "media", "music", "network", "niri", "nixos",
    "opensuse", "panel", "privacy", "productivity", "recording", "service",
    "shortcut", "sway", "system", "theming", "time", "umbriel", "utility",
    "video", "void", "wallpaper",
}

ENTRY_TYPES = (
    "widget",
    "panel",
    "shortcut",
    "desktop_widget",
    "launcher_provider",
    "service",
    "layer",
)

HTML_RE = re.compile(
    r"<!--|<\?|<!\[CDATA\[|<![A-Z]|"
    r"</[A-Za-z][A-Za-z0-9-]*\s*>|"
    r"<[A-Za-z][A-Za-z0-9-]*"
    r"(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*"
    r"(?:\s*=\s*(?:[^\s\"'=<>`]+|'[^']*'|\"[^\"]*\"))?)*\s*/?>",
    re.DOTALL,
)
FENCE_OPEN_RE = re.compile(r"^ {0,3}(`{3,}|~{3,})")
INLINE_CODE_RE = re.compile(r"(?<!`)(`+)(?!`)(.*?)(?<!`)\1(?!`)", re.DOTALL)


class PublishError(RuntimeError):
    """Raised when validation, sync policy, git, or GitHub API fails."""


@dataclass(frozen=True)
class PluginMeta:
    plugin_id: str
    author: str
    slug: str
    name: str
    version: str
    plugin_api: int
    description: str
    license_name: str
    dependencies: tuple[str, ...]
    tags: tuple[str, ...]
    manifest: dict[str, Any]


def parse_semver(version: str) -> tuple[int, int, int]:
    match = SEMVER_RE.fullmatch(version)
    if not match:
        raise PublishError(f"invalid semver version {version!r}; expected MAJOR.MINOR.PATCH")
    return int(match.group(1)), int(match.group(2)), int(match.group(3))


def parse_webp_dimensions(data: bytes) -> tuple[int, int]:
    """Read pixel dimensions from a WebP header (VP8X, VP8L, or VP8)."""
    if len(data) < 30 or data[0:4] != b"RIFF" or data[8:12] != b"WEBP":
        raise PublishError("thumbnail.webp does not have a valid RIFF/WEBP header")

    chunk_type = data[12:16]
    if chunk_type == b"VP8X":
        width = 1 + int.from_bytes(data[24:27], "little")
        height = 1 + int.from_bytes(data[27:30], "little")
        return width, height
    if chunk_type == b"VP8L":
        if data[20] != 0x2F:
            raise PublishError("thumbnail.webp VP8L signature byte is invalid")
        bits = struct.unpack_from("<I", data, 21)[0]
        width = (bits & 0x3FFF) + 1
        height = ((bits >> 14) & 0x3FFF) + 1
        return width, height
    if chunk_type == b"VP8 ":
        if data[23:26] != b"\x9d\x01\x2a":
            raise PublishError("thumbnail.webp VP8 start code is invalid")
        raw_w, raw_h = struct.unpack_from("<HH", data, 26)
        return raw_w & 0x3FFF, raw_h & 0x3FFF

    raise PublishError(f"unsupported WebP chunk type {chunk_type!r} in thumbnail.webp")


def _strip_markdown_code(markdown: str) -> str:
    visible: list[str] = []
    fence_char = ""
    fence_length = 0
    for line in markdown.splitlines(keepends=True):
        if fence_char:
            closing = rf"^ {{0,3}}{re.escape(fence_char)}{{{fence_length},}}\s*$"
            if re.match(closing, line.rstrip("\r\n")):
                fence_char = ""
                fence_length = 0
            continue
        opening = FENCE_OPEN_RE.match(line)
        if opening:
            fence = opening.group(1)
            fence_char, fence_length = fence[0], len(fence)
            continue
        visible.append(INLINE_CODE_RE.sub("", line))
    return "".join(visible)


def _validate_translation_tree(obj: Any, path: str = "") -> list[str]:
    errors: list[str] = []
    if not isinstance(obj, dict):
        return [f"translations/en.json{path}: expected JSON object"]
    for key, value in obj.items():
        if not isinstance(key, str) or "." in key or not TRANSLATION_SEGMENT_RE.fullmatch(key):
            errors.append(
                f"translations/en.json invalid key {key!r} at {path or 'root'}: "
                "keys must be lowercase segments without dots"
            )
        child_path = f"{path}.{key}" if path else f".{key}"
        if isinstance(value, dict):
            errors.extend(_validate_translation_tree(value, child_path))
        elif not isinstance(value, str):
            errors.append(f"translations/en.json{child_path}: leaf value must be a string")
    return errors


def _lookup_translation(tree: dict[str, Any], dotted_key: str) -> bool:
    cur: Any = tree
    for part in dotted_key.split("."):
        if not isinstance(cur, dict) or part not in cur:
            return False
        cur = cur[part]
    return isinstance(cur, str) and cur.strip() != ""


def validate_local_plugin(plugin_dir: Path) -> PluginMeta:
    """Validate local plugin directory against community-plugins requirements."""
    if not plugin_dir.exists() or not plugin_dir.is_dir() or plugin_dir.is_symlink():
        raise PublishError(f"plugin directory missing or invalid: {plugin_dir}")

    errors: list[str] = []
    files: list[Path] = []

    for root, dirs, filenames in os.walk(plugin_dir, followlinks=False):
        root_path = Path(root)
        for d in dirs:
            p = root_path / d
            if p.is_symlink():
                errors.append(f"symlink directory not allowed: {p.relative_to(plugin_dir)}")
            if d == ".git":
                errors.append("nested .git directory is not allowed inside plugin directory")
        for fn in filenames:
            p = root_path / fn
            if p.is_symlink():
                errors.append(f"symlink file not allowed: {p.relative_to(plugin_dir)}")
            if fn in (".gitmodules", "catalog.toml"):
                errors.append(f"forbidden file inside plugin directory: {p.relative_to(plugin_dir)}")
            files.append(p)

    if len(files) > MAX_PLUGIN_FILES:
        errors.append(f"plugin contains {len(files)} files (limit {MAX_PLUGIN_FILES})")

    for req in REQUIRED_PLUGIN_FILES:
        if not (plugin_dir / req).is_file():
            errors.append(f"missing required file: {req}")

    if errors:
        raise PublishError("local plugin validation failed:\n- " + "\n- ".join(errors))

    with (plugin_dir / "plugin.toml").open("rb") as fh:
        manifest = tomllib.load(fh)

    plugin_id = manifest.get("id")
    if not isinstance(plugin_id, str) or plugin_id.count("/") != 1:
        raise PublishError(f"invalid id in plugin.toml: {plugin_id!r}")
    author_part, slug = plugin_id.split("/", 1)
    if not ID_SEGMENT_RE.fullmatch(author_part) or not ID_SEGMENT_RE.fullmatch(slug):
        errors.append(f"id segments must match [a-z0-9][a-z0-9._-]*: {plugin_id!r}")
    if slug != plugin_dir.name:
        errors.append(f"directory name {plugin_dir.name!r} does not match id suffix {slug!r}")

    author = manifest.get("author")
    if not isinstance(author, str) or not author.strip():
        errors.append("author must be a non-empty string")
    name = manifest.get("name")
    if not isinstance(name, str) or not name.strip():
        errors.append("name must be a non-empty string")
    license_name = manifest.get("license")
    if not isinstance(license_name, str) or not license_name.strip():
        errors.append("license must be a non-empty string")

    version = manifest.get("version")
    if not isinstance(version, str) or not SEMVER_RE.fullmatch(version):
        errors.append(f"version must match MAJOR.MINOR.PATCH: {version!r}")

    plugin_api = manifest.get("plugin_api")
    if not isinstance(plugin_api, int) or isinstance(plugin_api, bool) or plugin_api <= 0:
        errors.append(f"plugin_api must be a positive integer: {plugin_api!r}")

    description = manifest.get("description")
    if not isinstance(description, str) or not description.strip():
        errors.append("description must be a non-empty string")
    elif len(description) > DESCRIPTION_MAX_CHARS:
        errors.append(
            f"description is {len(description)} chars (limit {DESCRIPTION_MAX_CHARS})"
        )

    tags = manifest.get("tags")
    if not isinstance(tags, list) or not tags or not all(isinstance(t, str) for t in tags):
        errors.append("tags must be a non-empty list of strings")
    else:
        bad_tags = [t for t in tags if t not in ALLOWED_TAGS]
        if bad_tags:
            errors.append(f"disallowed tags in plugin.toml: {', '.join(bad_tags)}")

    deps = manifest.get("dependencies", [])
    if not isinstance(deps, list) or not all(isinstance(d, str) and d.strip() for d in deps):
        errors.append("dependencies must be a list of non-empty strings")

    # Validate translations/en.json and ensure no non-English locales are shipped from source repo.
    trans_dir = plugin_dir / "translations"
    extra_locales = sorted(
        p.name for p in trans_dir.glob("*.json") if p.name != "en.json"
    )
    if extra_locales:
        errors.append(
            "source repo should ship translations/en.json only (Noctalia Translate owns "
            f"other locales): found {', '.join(extra_locales)}"
        )

    try:
        en_tree = json.loads((trans_dir / "en.json").read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        errors.append(f"invalid translations/en.json: {exc}")
        en_tree = {}
    else:
        errors.extend(_validate_translation_tree(en_tree))

    def check_settings(settings: Any, context: str) -> None:
        if not isinstance(settings, list):
            return
        for setting in settings:
            if not isinstance(setting, dict):
                continue
            for key_field in ("label_key", "description_key"):
                val = setting.get(key_field)
                if isinstance(val, str) and not _lookup_translation(en_tree, val):
                    errors.append(f"missing translation key {val!r} ({context})")
            for opt in setting.get("options", []):
                if isinstance(opt, dict):
                    lk = opt.get("label_key")
                    if isinstance(lk, str) and not _lookup_translation(en_tree, lk):
                        errors.append(f"missing translation key {lk!r} ({context}.options)")

    check_settings(manifest.get("setting", []), "setting")

    entry_ids: list[str] = []
    panel_ids: list[str] = []
    launcher_prefixes: list[str] = []
    for entry_type in ENTRY_TYPES:
        entries = manifest.get(entry_type, [])
        if not isinstance(entries, list):
            continue
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            eid = entry.get("id")
            efile = entry.get("entry")
            if isinstance(eid, str):
                entry_ids.append(eid)
            if isinstance(efile, str) and not (plugin_dir / efile).is_file():
                errors.append(f"missing entry script {efile!r} for {entry_type}:{eid}")
            if entry_type == "panel" and isinstance(eid, str):
                panel_ids.append(eid)
            if entry_type == "launcher_provider" and isinstance(entry.get("prefix"), str):
                launcher_prefixes.append(entry["prefix"])
            check_settings(entry.get("setting", []), f"{entry_type}:{eid}")

    # Validate thumbnail.webp dimensions and size.
    thumb_path = plugin_dir / "thumbnail.webp"
    thumb_bytes = thumb_path.read_bytes()
    if len(thumb_bytes) > THUMBNAIL_MAX_BYTES:
        errors.append(
            f"thumbnail.webp is {len(thumb_bytes)} bytes (limit {THUMBNAIL_MAX_BYTES})"
        )
    try:
        tw, th = parse_webp_dimensions(thumb_bytes)
        if (tw, th) != THUMBNAIL_SIZE:
            errors.append(
                f"thumbnail.webp dimensions are {tw}x{th}; expected {THUMBNAIL_SIZE[0]}x{THUMBNAIL_SIZE[1]}"
            )
    except PublishError as exc:
        errors.append(str(exc))

    # Validate README.md basic community rules.
    readme_text = (plugin_dir / "README.md").read_text(encoding="utf-8")
    if HTML_RE.search(_strip_markdown_code(readme_text)):
        errors.append("README.md contains raw HTML or HTML comments")
    if plugin_id not in readme_text:
        errors.append(f"README.md does not mention plugin id {plugin_id!r}")
    for eid in entry_ids:
        if eid not in readme_text:
            errors.append(f"README.md does not mention entry id {eid!r}")
    for pid in panel_ids:
        ipc_cmd = f"noctalia msg panel-toggle {plugin_id}:{pid}"
        if ipc_cmd not in readme_text:
            errors.append(f"README.md does not include panel IPC command {ipc_cmd!r}")
    for prefix in launcher_prefixes:
        if f"/{prefix}" not in readme_text:
            errors.append(f"README.md does not document launcher prefix '/{prefix}'")
    for dep in deps:
        if dep not in readme_text:
            errors.append(f"README.md does not mention dependency {dep!r}")

    if errors:
        raise PublishError("local plugin validation failed:\n- " + "\n- ".join(errors))

    return PluginMeta(
        plugin_id=plugin_id,
        author=author,
        slug=slug,
        name=name,
        version=version,
        plugin_api=plugin_api,
        description=description,
        license_name=license_name,
        dependencies=tuple(deps),
        tags=tuple(tags),
        manifest=manifest,
    )


def sync_plugin_directory(src_plugin_dir: Path, dst_plugin_dir: Path) -> list[str]:
    """Mirror src_plugin_dir into dst_plugin_dir, preserving upstream non-English locales.

    Returns a sorted list of preserved upstream non-English locale filenames.
    """
    preserved_locales: dict[str, bytes] = {}
    dst_trans = dst_plugin_dir / "translations"
    if dst_trans.is_dir():
        for locale_file in sorted(dst_trans.glob("*.json")):
            if locale_file.name != "en.json" and not locale_file.is_symlink():
                preserved_locales[locale_file.name] = locale_file.read_bytes()

    if dst_plugin_dir.exists():
        shutil.rmtree(dst_plugin_dir)

    shutil.copytree(src_plugin_dir, dst_plugin_dir, symlinks=False)

    # Ensure copied files/dirs are user-writable even when source comes from a read-only store.
    for root, dirs, files in os.walk(dst_plugin_dir):
        os.chmod(root, os.stat(root).st_mode | 0o700)
        for fn in files:
            fp = Path(root) / fn
            os.chmod(fp, os.stat(fp).st_mode | 0o600)

    if preserved_locales:
        (dst_plugin_dir / "translations").mkdir(parents=True, exist_ok=True)
        for name, raw in preserved_locales.items():
            target = dst_plugin_dir / "translations" / name
            if not target.exists():
                target.write_bytes(raw)

    return sorted(preserved_locales.keys())


def render_pr_title(meta: PluginMeta, *, mode: str) -> str:
    if mode == "new":
        return f"feat({meta.slug}): add {meta.plugin_id} v{meta.version}"
    return f"chore({meta.slug}): update {meta.plugin_id} to v{meta.version}"


def render_pr_body(
    meta: PluginMeta,
    *,
    mode: str,
    upstream_version: str | None,
    source_repo_url: str,
    source_sha: str,
    preserved_locales: list[str],
) -> str:
    """Render an upstream-compliant Draft PR description.

    Matches `noctalia-dev/community-plugins/.github/PULL_REQUEST_TEMPLATE.md`
    (`<!-- noctalia-pr-template:v1 -->`) exactly. Intentionally leaves human
    testing, screenshot, checklist, and code review attestation checkboxes
    unchecked so the author verifies and checks them before marking ready.
    """
    new_box = "x" if mode == "new" else " "
    upd_box = "x" if mode == "update" else " "

    if mode == "new":
        summary_line = (
            f"Initial submission of `{meta.plugin_id}` (`v{meta.version}`): {meta.description}"
        )
    else:
        summary_line = (
            f"Update `{meta.plugin_id}` from `v{upstream_version}` to `v{meta.version}`: "
            f"{meta.description}"
        )

    source_ref = f"`{source_sha[:12]}`" if source_sha else "`working-tree`"
    if source_repo_url:
        source_line = f"Synchronized from {source_repo_url} at commit {source_ref}."
    else:
        source_line = f"Synchronized from source commit {source_ref}."

    locale_note = ""
    if preserved_locales:
        locale_note = (
            "\n\nPreserved upstream Noctalia Translate locale file(s): "
            + ", ".join(f"`translations/{name}`" for name in preserved_locales)
            + "."
        )

    dep_lines = [
        "- `pangolin`: invoked via `noctalia.runAsync` with argv arrays (no shell interpolation) to read status, config, and logged-in account hosts (`status --json`, `auth status`, `list aliases -L`, `config effective --json`, `__complete select account`) and run tunnel/config/account actions (`up --silent`, `down`, `reset-dns`, `config set`, `config reset`, `select account --host`), plus interactive terminal helpers (`login`, `ssh`, `select account`, `select org`, `select exit-node`).",
        "- `xdg-open`: opens HTTPS alias URLs and the configured Pangolin dashboard URL.",
        "- Optional privilege helper (`pkexec` default or `sudo`, configurable via `elevation` setting) plus system `stat`, `readlink`, and `env`: used only for privileged tunnel control actions (`up`, `down`, `reset-dns`) to verify the full root-owned directory/symlink chain of the system `pangolin` binary and run `pkexec` with a fixed system `PATH`.",
        "- Optional desktop client (`pangolin-client`): launched only when the user explicitly clicks **Open Client** in the panel connection card or launcher.",
    ]
    declared_str = ", ".join(f"`{d}`" for d in meta.dependencies) or "None"

    return f"""<!-- noctalia-pr-template:v1 -->
## Plugin

- **Id:** `{meta.plugin_id}`
- [{new_box}] New plugin
- [{upd_box}] Update to an existing plugin (version bumped in `plugin.toml`)

## What it does

{summary_line}

{source_line}{locale_note}

> **Draft PR opened by automation:** Review the diff, complete local testing on your compositor, attach or confirm screenshots below, check every required box honestly, and then mark this pull request ready for review.

## External dependencies

Declared in `plugin.toml`: {declared_str}.

{chr(10).join(dep_lines)}

## Testing

- [ ] Tested on Niri
- [ ] Tested on Hyprland
- [ ] Tested on Sway
- [ ] Tested on another compositor:
- **Noctalia version tested against:** <!-- e.g. v5.7.0 -->
- **Plugin API level:** {meta.plugin_api}

## Screenshots / Videos

<!-- Attach privacy-safe screenshots or a short recording of the bar widget, panel, and launcher before marking ready for review. -->

## Checklist
**Ready-for-review requirement:** Every box in this section must be checked. If any statement is not true, keep the
pull request as Draft. An explanation does not replace a required check.

Manifest descriptions and all README prose must be English; no translated sections or localized README copies.

- [ ] The directory name matches the part of `id` after the `/` in `plugin.toml` exactly.
- [ ] It ships `plugin.toml`, `README.md`, `thumbnail.webp`, and `translations/en.json`.
- [ ] `README.md` follows the
      [README template](https://github.com/noctalia-dev/community-plugins/blob/main/README_TEMPLATE.md), documents
      every entry id and dependency, and includes exact panel IPC commands and launcher prefixes where applicable.
- [ ] `thumbnail.webp` is present and relevant; for a new plugin I created it with the [thumbnail generator](https://assets.noctalia.dev/plugins/thumbnail-generator.html), and for an update I regenerated it with the generator if the visual identity or user-facing appearance changed.
- [ ] `version` follows semver and is bumped in this PR; `plugin_api` is the oldest API level this plugin requires.
- [ ] Every non-English translation in this PR uses a locale supported by Noctalia core, and I can read, write, and
      understand that language well enough to review and maintain it (no unreviewed machine/LLM translations).
- [ ] I did not edit `catalog.toml`; CI generates it.
- [ ] This PR touches exactly one plugin directory.

## Code review attestation

Plugins run as trusted, unsandboxed Luau in the user's session. Confirm:
**Ready-for-review requirement:** Every attestation below must be checked.

- [ ] The code is readable and not obfuscated, minified, or generated.
- [ ] Code identifiers and code comments are in English.
- [ ] It does not download and execute remote code.
- [ ] Every network call, filesystem write, and spawned process is something the description above accounts for.
- [ ] I have the right to publish this code under the `license` declared in `plugin.toml`.
"""


def _run_git(
    args: list[str],
    *,
    cwd: Path | None = None,
    env: dict[str, str] | None = None,
) -> str:
    merged_env = os.environ.copy()
    merged_env["GIT_TERMINAL_PROMPT"] = "0"
    if env:
        merged_env.update(env)
    proc = subprocess.run(
        ["git", *args],
        cwd=str(cwd) if cwd else None,
        env=merged_env,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        # Never echo secrets if any env var was provided; show git stderr cleanly.
        raise PublishError(f"git {' '.join(args)} failed (exit {proc.returncode}): {proc.stderr.strip()}")
    return proc.stdout


def _github_api_request(
    api_base: str,
    path: str,
    token: str,
    *,
    method: str = "GET",
    payload: dict[str, Any] | None = None,
) -> Any:
    url = f"{api_base.rstrip('/')}/{path.lstrip('/')}"
    data = None if payload is None else json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={
            "Accept": "application/vnd.github+json",
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
            "User-Agent": "bovf-noctalia-pangolin-publisher",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
        return json.loads(raw) if raw else None
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise PublishError(
            f"GitHub API {method} {path} failed with HTTP {exc.code}: {body[:400]}"
        ) from exc
    except urllib.error.URLError as exc:
        raise PublishError(f"GitHub API {method} {path} network error: {exc.reason}") from exc


def find_existing_open_pr(
    open_prs: list[dict[str, Any]],
    *,
    fork_owner: str,
    sync_branch: str,
    plugin_id: str,
    slug: str,
) -> tuple[dict[str, Any] | None, dict[str, Any] | None]:
    """Return (matching_sync_pr, conflicting_other_pr) from open upstream PRs."""
    expected_label = f"{fork_owner}:{sync_branch}".lower()
    matching: dict[str, Any] | None = None
    conflicting: dict[str, Any] | None = None

    for pr in open_prs:
        head = pr.get("head") if isinstance(pr.get("head"), dict) else {}
        label = str(head.get("label", "")).lower()
        head_user = head.get("user") if isinstance(head.get("user"), dict) else {}
        head_owner = str(head_user.get("login", "")).lower()

        if label == expected_label:
            matching = pr
            continue

        title = str(pr.get("title", ""))
        body = str(pr.get("body", ""))
        mentions_plugin = (
            plugin_id.lower() in title.lower()
            or plugin_id.lower() in body.lower()
            or f"({slug})" in title.lower()
        )
        if head_owner == fork_owner.lower() and mentions_plugin:
            conflicting = pr

    return matching, conflicting


def _parse_github_slug(repo_spec: str) -> tuple[str, str]:
    """Parse 'owner/repo' or 'https://github.com/owner/repo(.git)' into (owner, repo)."""
    spec = repo_spec.strip()
    if spec.startswith(("http://", "https://")):
        parsed = urllib.parse.urlparse(spec)
        path = parsed.path.strip("/")
    else:
        path = spec.strip("/")
    if path.endswith(".git"):
        path = path[:-4]
    parts = path.split("/")
    if len(parts) != 2 or not parts[0] or not parts[1]:
        raise PublishError(f"expected GitHub repository slug 'owner/repo', got {repo_spec!r}")
    return parts[0], parts[1]


def _normalize_repo_url(repo_spec: str) -> str:
    owner, repo = _parse_github_slug(repo_spec)
    return f"https://github.com/{owner}/{repo}.git"


def _repo_identity(repo_spec: str) -> str:
    owner, repo = _parse_github_slug(repo_spec)
    return f"{owner.lower()}/{repo.lower()}"


def _detect_source_sha(repo_root: Path) -> str:
    env_sha = os.environ.get("CI_COMMIT_SHA", "").strip()
    if env_sha:
        return env_sha
    try:
        return _run_git(["rev-parse", "HEAD"], cwd=repo_root).strip()
    except PublishError:
        return ""


def run_publish(
    *,
    repo_root: Path,
    plugin_subdir: str,
    upstream_repo: str,
    upstream_branch: str,
    fork_repo: str | None,
    sync_branch: str,
    dry_run: bool,
    token: str | None,
    source_repo_url: str,
    git_author_name: str,
    git_author_email: str,
    api_base: str = "https://api.github.com",
    preview_out: Path | None = None,
    overwrite_pr_body: bool = False,
    upstream_git_url: str | None = None,
    fork_git_url: str | None = None,
    api_request_fn: Callable[..., Any] = _github_api_request,
) -> dict[str, Any]:
    """Execute validation, scoped sync, and (unless dry_run) fork push + Draft PR."""
    plugin_dir = (repo_root / plugin_subdir).resolve()
    meta = validate_local_plugin(plugin_dir)
    local_ver_tuple = parse_semver(meta.version)
    source_sha = _detect_source_sha(repo_root)

    upstream_owner, upstream_name = _parse_github_slug(upstream_repo)
    if fork_repo and _repo_identity(fork_repo) == _repo_identity(upstream_repo):
        raise PublishError(
            "fork repository must not equal upstream repository; direct upstream writes are forbidden"
        )

    clone_url = upstream_git_url or _normalize_repo_url(upstream_repo)

    with tempfile.TemporaryDirectory(prefix="noctalia-publish-") as tmp:
        work_dir = Path(tmp) / "community-plugins"
        _run_git(
            [
                "clone",
                "--branch",
                upstream_branch,
                "--single-branch",
                clone_url,
                str(work_dir),
            ]
        )
        # Hard-block any push to upstream origin.
        _run_git(["remote", "set-url", "--push", "origin", "DISABLED"], cwd=work_dir)

        dst_plugin_dir = work_dir / meta.slug
        upstream_manifest_path = dst_plugin_dir / "plugin.toml"
        upstream_version: str | None = None

        if upstream_manifest_path.is_file():
            mode = "update"
            with upstream_manifest_path.open("rb") as fh:
                upstream_manifest = tomllib.load(fh)
            raw_up_ver = upstream_manifest.get("version")
            if not isinstance(raw_up_ver, str):
                raise PublishError("upstream plugin.toml is missing a string version field")
            upstream_version = raw_up_ver
            upstream_ver_tuple = parse_semver(upstream_version)
        else:
            mode = "new"
            upstream_ver_tuple = None

        preserved_locales = sync_plugin_directory(plugin_dir, dst_plugin_dir)

        # Verify scope strictly inside `<slug>/` using git status.
        status_out = _run_git(["status", "--porcelain=v1", "-uall"], cwd=work_dir)
        changed_lines = [line for line in status_out.splitlines() if line.strip()]
        if not changed_lines:
            result = {
                "status": "noop",
                "mode": mode,
                "plugin_id": meta.plugin_id,
                "version": meta.version,
                "upstream_version": upstream_version,
                "changed_files": [],
                "preserved_locales": preserved_locales,
                "dry_run": dry_run,
            }
            return result

        changed_files: list[str] = []
        allowed_prefix = f"{meta.slug}/"
        for line in changed_lines:
            # Porcelain v1 format: XY <path> (or XY <old> -> <new>)
            raw_path = line[3:].strip().strip('"')
            paths_to_check = raw_path.split(" -> ") if " -> " in raw_path else [raw_path]
            for p in paths_to_check:
                p_clean = p.strip().strip('"')
                if not p_clean.startswith(allowed_prefix):
                    raise PublishError(
                        f"refusing out-of-scope change outside {allowed_prefix}: {p_clean}"
                    )
                changed_files.append(p_clean)

        if mode == "update" and upstream_ver_tuple is not None and local_ver_tuple <= upstream_ver_tuple:
            raise PublishError(
                f"{meta.plugin_id} differs from upstream, but version {meta.version} is not "
                f"greater than upstream version {upstream_version}. Bump version in "
                f"{meta.slug}/plugin.toml before publishing."
            )

        _run_git(["checkout", "-B", sync_branch], cwd=work_dir)
        _run_git(["config", "user.name", git_author_name], cwd=work_dir)
        _run_git(["config", "user.email", git_author_email], cwd=work_dir)
        _run_git(["add", "--all", "--", meta.slug], cwd=work_dir)

        diff_stat = _run_git(["diff", "--cached", "--stat"], cwd=work_dir).strip()
        commit_title = render_pr_title(meta, mode=mode)
        commit_msg = (
            f"{commit_title}\n\n"
            f"Synced {meta.slug}/ from source commit {source_sha or 'working-tree'}.\n"
        )
        _run_git(["commit", "-m", commit_msg], cwd=work_dir)

        pr_title = commit_title
        pr_body = render_pr_body(
            meta,
            mode=mode,
            upstream_version=upstream_version,
            source_repo_url=source_repo_url,
            source_sha=source_sha,
            preserved_locales=preserved_locales,
        )

        if preview_out is not None:
            preview_out.parent.mkdir(parents=True, exist_ok=True)
            preview_content = (
                f"# Dry-Run Preview\n\n"
                f"- Mode: `{mode}`\n"
                f"- Plugin: `{meta.plugin_id}`\n"
                f"- Local version: `{meta.version}`\n"
                f"- Upstream version: `{upstream_version or 'none (new plugin)'}`\n"
                f"- Sync branch: `{sync_branch}`\n"
                f"- PR Title: `{pr_title}`\n"
                f"- Preserved locales: `{', '.join(preserved_locales) or 'none'}`\n\n"
                f"## Diff Stat\n\n```text\n{diff_stat}\n```\n\n"
                f"## Generated PR Body\n\n{pr_body}"
            )
            preview_out.write_text(preview_content, encoding="utf-8")

        if dry_run:
            return {
                "status": "dry_run",
                "mode": mode,
                "plugin_id": meta.plugin_id,
                "version": meta.version,
                "upstream_version": upstream_version,
                "sync_branch": sync_branch,
                "changed_files": sorted(set(changed_files)),
                "preserved_locales": preserved_locales,
                "diff_stat": diff_stat,
                "pr_title": pr_title,
                "pr_body": pr_body,
                "dry_run": True,
            }

        if not fork_repo:
            raise PublishError("COMMUNITY_FORK_REPO / --fork-repo is required for live publishing")
        if not token:
            raise PublishError("COMMUNITY_PR_TOKEN is required for live publishing")

        fork_owner, fork_name = _parse_github_slug(fork_repo)
        if f"{fork_owner.lower()}/{fork_name.lower()}" == f"{upstream_owner.lower()}/{upstream_name.lower()}":
            raise PublishError("fork repository must differ from upstream repository")

        # Check all open PR pages BEFORE pushing so we fail early on conflicting manual PRs.
        open_prs: list[dict[str, Any]] = []
        for page in range(1, 21):
            batch = api_request_fn(
                api_base,
                f"/repos/{upstream_owner}/{upstream_name}/pulls?state=open&per_page=100&page={page}",
                token,
                method="GET",
            )
            if not isinstance(batch, list):
                raise PublishError("GitHub API returned unexpected payload when listing open pull requests")
            open_prs.extend(batch)
            if len(batch) < 100:
                break

        existing_pr, conflicting_pr = find_existing_open_pr(
            open_prs,
            fork_owner=fork_owner,
            sync_branch=sync_branch,
            plugin_id=meta.plugin_id,
            slug=meta.slug,
        )
        if conflicting_pr is not None:
            raise PublishError(
                f"refusing to open duplicate PR: fork owner {fork_owner!r} already has an open PR "
                f"#{conflicting_pr.get('number')} ({conflicting_pr.get('html_url')}) for {meta.plugin_id}"
            )

        # Push strictly to the fork using an ephemeral credential helper (no secrets in URL/config).
        push_target = fork_git_url or _normalize_repo_url(fork_repo)
        if push_target.startswith("https://"):
            auth_fork_url = push_target.replace("https://", "https://x-access-token@", 1)
            push_args = [
                "-c", "credential.helper=",
                "-c", "http.followRedirects=false",
                "-c", 'credential.helper=!f() { if [ "$1" = get ]; then printf "password=%s\\n" "$PUBLISH_TOKEN"; fi; }; f',
                "push", "--force", auth_fork_url, f"HEAD:refs/heads/{sync_branch}",
            ]
            _run_git(push_args, cwd=work_dir, env={"PUBLISH_TOKEN": token})
        else:
            # Local filesystem path (used in automated local tests only).
            _run_git(
                ["push", "--force", push_target, f"HEAD:refs/heads/{sync_branch}"],
                cwd=work_dir,
            )

        if existing_pr is not None:
            pr_number = existing_pr["number"]
            patch_payload: dict[str, Any] = {"title": pr_title}
            if overwrite_pr_body:
                patch_payload["body"] = pr_body
            updated = api_request_fn(
                api_base,
                f"/repos/{upstream_owner}/{upstream_name}/pulls/{pr_number}",
                token,
                method="PATCH",
                payload=patch_payload,
            )
            return {
                "status": "updated_pr",
                "mode": mode,
                "plugin_id": meta.plugin_id,
                "version": meta.version,
                "upstream_version": upstream_version,
                "sync_branch": sync_branch,
                "pr_number": pr_number,
                "pr_url": (updated or existing_pr).get("html_url"),
                "draft": bool((updated or existing_pr).get("draft", True)),
                "changed_files": sorted(set(changed_files)),
                "preserved_locales": preserved_locales,
                "dry_run": False,
            }

        created = api_request_fn(
            api_base,
            f"/repos/{upstream_owner}/{upstream_name}/pulls",
            token,
            method="POST",
            payload={
                "title": pr_title,
                "head": f"{fork_owner}:{sync_branch}",
                "base": upstream_branch,
                "body": pr_body,
                "draft": True,
                "maintainer_can_modify": True,
            },
        )
        return {
            "status": "created_draft_pr",
            "mode": mode,
            "plugin_id": meta.plugin_id,
            "version": meta.version,
            "upstream_version": upstream_version,
            "sync_branch": sync_branch,
            "pr_number": created.get("number") if isinstance(created, dict) else None,
            "pr_url": created.get("html_url") if isinstance(created, dict) else None,
            "draft": bool(created.get("draft", True)) if isinstance(created, dict) else True,
            "changed_files": sorted(set(changed_files)),
            "preserved_locales": preserved_locales,
            "dry_run": False,
        }


def _env_bool(name: str, default: bool) -> bool:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    val = raw.strip().lower()
    if val in ("1", "true", "yes", "on"):
        return True
    if val in ("0", "false", "no", "off"):
        return False
    raise PublishError(f"invalid boolean value for {name}: {raw!r}")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Validate and sync pangolin/ to a community-plugins fork and Draft PR."
    )
    parser.add_argument(
        "--repo-root",
        default=str(Path(__file__).resolve().parents[1]),
        help="Path to this plugin repository root (default: parent of scripts/)",
    )
    parser.add_argument(
        "--plugin-dir",
        default="pangolin",
        help="Plugin subdirectory relative to repo root (default: pangolin)",
    )
    parser.add_argument(
        "--validate-only",
        action="store_true",
        help="Validate the local plugin directory and exit without touching git or GitHub",
    )
    parser.add_argument(
        "--upstream-repo",
        default=os.environ.get("UPSTREAM_REPO", "noctalia-dev/community-plugins"),
        help="Upstream repository slug or git URL (default: noctalia-dev/community-plugins)",
    )
    parser.add_argument(
        "--upstream-branch",
        default=os.environ.get("UPSTREAM_BRANCH", "main"),
        help="Upstream base branch (default: main)",
    )
    parser.add_argument(
        "--fork-repo",
        default=os.environ.get("COMMUNITY_FORK_REPO", ""),
        help="Fork repository slug (e.g. bovf/community-plugins) or git URL",
    )
    parser.add_argument(
        "--branch",
        default=os.environ.get("COMMUNITY_SYNC_BRANCH", "sync/pangolin"),
        help="Stable branch name on the fork (default: sync/pangolin)",
    )
    parser.add_argument(
        "--source-repo-url",
        default=os.environ.get("SOURCE_REPO_URL", "https://github.com/bovf/noctalia-pangolin"),
        help="Public source repository URL referenced in PR description",
    )
    parser.add_argument(
        "--git-author-name",
        default=os.environ.get("PUBLISH_GIT_NAME", "bovf"),
        help="Git commit author name for sync commits",
    )
    parser.add_argument(
        "--git-author-email",
        default=os.environ.get("PUBLISH_GIT_EMAIL", "bovf@users.noreply.github.com"),
        help="Git commit author email for sync commits",
    )
    parser.add_argument(
        "--upstream-git-url",
        default="",
        help="Optional git clone URL override for upstream (e.g. local repo for offline dry-run)",
    )
    parser.add_argument(
        "--preview-out",
        default="",
        help="Optional path to write a Markdown preview of the sync diff and PR body",
    )
    parser.add_argument(
        "--overwrite-pr-body",
        action="store_true",
        help="Overwrite an existing open PR description on update (default: preserve human edits)",
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument(
        "--dry-run",
        action="store_true",
        help="Prepare commit and PR preview locally without pushing or calling mutating APIs",
    )
    mode_group.add_argument(
        "--live",
        action="store_true",
        help="Push to fork and open/update Draft PR (still requires COMMUNITY_PR_TOKEN and --fork-repo)",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    repo_root = Path(args.repo_root).resolve()
    plugin_dir = (repo_root / args.plugin_dir).resolve()

    try:
        if args.validate_only:
            meta = validate_local_plugin(plugin_dir)
            print(
                f"OK: validated {meta.plugin_id} v{meta.version} "
                f"(plugin_api={meta.plugin_api}, thumbnail=960x540 WebP)"
            )
            return 0

        if args.dry_run:
            dry_run = True
        elif args.live:
            dry_run = False
        else:
            # Safe default: dry-run unless DRY_RUN=false is explicitly set.
            dry_run = _env_bool("DRY_RUN", True)

        result = run_publish(
            repo_root=repo_root,
            plugin_subdir=args.plugin_dir,
            upstream_repo=args.upstream_repo,
            upstream_branch=args.upstream_branch,
            fork_repo=args.fork_repo.strip() or None,
            sync_branch=args.branch,
            dry_run=dry_run,
            token=os.environ.get("COMMUNITY_PR_TOKEN", "").strip() or None,
            source_repo_url=args.source_repo_url,
            git_author_name=args.git_author_name,
            git_author_email=args.git_author_email,
            preview_out=Path(args.preview_out) if args.preview_out else None,
            overwrite_pr_body=args.overwrite_pr_body,
            upstream_git_url=args.upstream_git_url.strip() or None,
        )
    except PublishError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    status = result["status"]
    if status == "noop":
        print(
            f"No changes in {args.plugin_dir}/ compared to {args.upstream_repo} "
            f"(upstream version {result['upstream_version']}). Nothing to publish."
        )
        return 0

    if status == "dry_run":
        print(
            f"DRY RUN OK: mode={result['mode']} plugin={result['plugin_id']} "
            f"version={result['version']} (upstream={result['upstream_version'] or 'none'}) "
            f"branch={result['sync_branch']} files={len(result['changed_files'])}"
        )
        if result["preserved_locales"]:
            print("Preserved upstream locales:", ", ".join(result["preserved_locales"]))
        print("PR Title:", result["pr_title"])
        print("Diff stat:\n" + result["diff_stat"])
        return 0

    print(
        f"SUCCESS: {status} for {result['plugin_id']} v{result['version']} -> "
        f"{result.get('pr_url')} (draft={result.get('draft')})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
