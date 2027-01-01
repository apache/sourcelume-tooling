#
# Licensed to the Apache Software Foundation (ASF) under one or more
# contributor license agreements.  See the NOTICE file distributed with
# this work for additional information regarding copyright ownership.
# The ASF licenses this file to You under the Apache License, Version 2.0
# (the "License"); you may not use this file except in compliance with
# the License.  You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

"""Check a Sourcelume distribution against local files without fetching URLs."""

import hashlib
import json
import posixpath
import re
from pathlib import Path
from urllib.parse import unquote, urlsplit


_WEIGHTS = (".safetensors", ".bin", ".gguf", ".pt", ".pth", ".ckpt", ".onnx")
_INDEXES = (".safetensors.index.json", ".bin.index.json")


def _unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"Duplicate JSON key: {key!r}")
        result[key] = value
    return result


def _read_object(path: Path) -> dict:
    if path.is_symlink():
        raise ValueError(f"Cannot verify a symbolic link: {path}")
    if not path.is_file():
        raise ValueError(f"Not a regular file: {path}")
    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=_unique_keys)
    if not isinstance(data, dict):
        raise ValueError("Expected a JSON object.")
    return data


def _is_filename(name: object) -> bool:
    if not isinstance(name, str) or name in ("", ".", ".."):
        return False
    return name.isprintable() and "/" not in name and "\\" not in name


def _distribution(record: dict, filename: str | None = None) -> dict[str, str]:
    entries = record.get("distribution")
    if not isinstance(entries, list) or not entries:
        raise ValueError("No files to verify: distribution must be a non-empty list.")
    if filename is not None and len(entries) != 1:
        raise ValueError("Provide a directory for a distribution with multiple files.")
    expected = {}
    for i, item in enumerate(entries):
        if not isinstance(item, dict):
            raise ValueError(f"Invalid distribution[{i}]")
        digest = item.get("sha256")
        if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", digest):
            raise ValueError(f"Invalid distribution[{i}].sha256")
        url = item.get("contentUrl")
        parts = urlsplit(url) if isinstance(url, str) else None
        if not parts or not parts.scheme:
            raise ValueError(f"Invalid distribution[{i}].contentUrl")
        if filename is not None:
            return {filename: digest.lower()}
        segments = [unquote(part, errors="strict") for part in parts.path.removeprefix("/").split("/")]
        if not all(map(_is_filename, segments)):
            raise ValueError(f"Invalid path in distribution[{i}].contentUrl")
        name = "/".join(segments)
        if name in expected:
            raise ValueError(f"Duplicate distribution path: {name}")
        expected[name] = digest.lower()

    # Keep the layout below the shared URL directory, independent of what is on disk.
    prefix = posixpath.commonpath([posixpath.dirname(name) for name in expected])
    return {name.removeprefix(prefix + "/"): digest for name, digest in expected.items()}


def _shards(index: Path) -> set[str]:
    mapping = _read_object(index).get("weight_map")
    if not isinstance(mapping, dict) or not mapping or not all(map(_is_filename, mapping.values())):
        raise ValueError("Invalid weight_map")
    return set(mapping.values())


def _local_files(root: Path) -> dict[str, Path]:
    # Only paths discovered locally are opened. The record supplies no filesystem paths.
    files = {}
    pending = [root]
    while pending:
        for path in pending.pop().iterdir():
            if path.is_symlink():
                raise ValueError(f"Cannot verify a symbolic link: {path.relative_to(root)}")
            if path.is_file():
                files[path.relative_to(root).as_posix()] = path
            elif path.is_dir():
                pending.append(path)
    return files


def verify_artifact(record_file: Path, artifact: Path) -> tuple[int, list[str]]:
    """Return the number of matching checksums and names outside the claim."""
    record = _read_object(record_file)
    if record.get("type") not in ("TrainingProvenanceRecord", "ProvenanceRecord"):
        raise ValueError("Expected a TrainingProvenanceRecord or ProvenanceRecord.")
    if artifact.is_symlink():
        raise ValueError(f"Cannot verify a symbolic link: {artifact}")
    single = artifact.is_file()
    if not single and not artifact.is_dir():
        raise ValueError(f"Artifact not found: {artifact}")

    expected = _distribution(record, artifact.name if single else None)
    files = {artifact.name: artifact} if single else _local_files(artifact)
    required = set(expected)
    problems: set[str] = set()
    model_dir = not single and record["type"] == "TrainingProvenanceRecord"
    if model_dir:
        if not any(name.lower().endswith(_WEIGHTS) for name in files):
            problems.add("No supported model weights found in the directory.")
        required.update(name for name in files if name.lower().endswith(_WEIGHTS + _INDEXES))

    for name in expected.keys() & files.keys():
        path = files[name]
        try:
            with path.open("rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            if digest != expected[name]:
                problems.add(f"SHA-256 mismatch: {name}")
            elif model_dir and name.lower().endswith(_INDEXES):
                parent = posixpath.dirname(name)
                required.update(posixpath.join(parent, shard) for shard in _shards(path))
        except (ValueError, OSError) as exc:
            problems.add(f"{name}: {exc}")

    unchecked = files.keys() - expected.keys()
    problems.update(f"Missing: {name}" for name in required - files.keys())
    problems.update(f"Uncovered: {name}" for name in required & unchecked)
    if problems:
        raise ValueError("\n".join(sorted(problems)))
    return len(expected), sorted(unchecked)
