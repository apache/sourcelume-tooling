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

"""Offline checks for the files named in a record's distribution."""

import hashlib
import json
import socket

import pytest
from typer.testing import CliRunner

from sourcelume.cli import app


def entry(name, data):
    return {
        "contentUrl": f"https://example.org/release/{name}?download=1",
        "sha256": hashlib.sha256(data).hexdigest(),
    }


def verify(tmp_path, artifact, distribution, record_type="TrainingProvenanceRecord"):
    record = tmp_path / "record.jsonld"
    record.write_text(json.dumps({"type": record_type, "distribution": distribution}))
    return CliRunner().invoke(app, ["verify", "--record-file", str(record), "--artifact", str(artifact)])


@pytest.fixture
def model(tmp_path):
    folder = tmp_path / "model"
    folder.mkdir()
    return folder


def test_verify_shards_offline(tmp_path, model, monkeypatch):
    def no_network(*args, **kwargs):
        pytest.fail("verification must stay offline")

    monkeypatch.setattr(socket, "socket", no_network)
    index = {"weight_map": {"a": "part-1.safetensors", "b": "part-2.safetensors"}}
    files = {
        "model.safetensors.index.json": json.dumps(index).encode(),
        "part-1.safetensors": b"one",
        "part-2.safetensors": b"two",
    }
    for name, data in files.items():
        (model / name).write_bytes(data)
    (model / "README.md").write_text("outside the claim")
    records = model / "provenance" / "records"
    records.mkdir(parents=True)
    (records / "training.json").write_bytes(b"{}")
    (records / "extra.json").write_bytes(b"{}")
    files["provenance/records/training.json"] = b"{}"
    result = verify(tmp_path, model, [entry(name, data) for name, data in files.items()])

    assert result.exit_code == 0, result.output
    assert "SHA-256 matched for 4 files" in result.output
    assert "README.md" in result.output
    assert "Not checked: provenance/records/extra.json" in result.output


def test_moved_tokenizer_config_does_not_match_the_root_file(tmp_path, model):
    (model / "backup").mkdir()
    (model / "model.bin").write_bytes(b"valid")
    (model / "backup" / "tokenizer_config.json").write_bytes(b"{}")
    result = verify(tmp_path, model, [entry("model.bin", b"valid"), entry("tokenizer_config.json", b"{}")])
    assert result.exit_code == 1
    assert "Missing: tokenizer_config.json" in result.output


def test_same_filenames_in_different_directories(tmp_path, model):
    entries = []
    for component in ("unet", "vae"):
        folder = model / component
        folder.mkdir()
        (folder / "model.bin").write_bytes(component.encode())
        (folder / "LICENSE").write_bytes(b"license")
        entries.append(entry(f"{component}/model.bin", component.encode()))

    result = verify(tmp_path, model, entries)
    assert result.exit_code == 0, result.output
    assert "Not checked: unet/LICENSE" in result.output
    assert "Not checked: vae/LICENSE" in result.output

    (model / "unet" / "model.bin").write_bytes(b"vae")
    result = verify(tmp_path, model, entries)
    assert result.exit_code == 1
    assert "SHA-256 mismatch: unet/model.bin" in result.output


def test_a_shard_in_another_directory_does_not_satisfy_the_index(tmp_path, model):
    (model / "weights").mkdir()
    (model / "shard.bin").write_bytes(b"part")
    index = model / "weights" / "pytorch_model.bin.index.json"
    index.write_text(json.dumps({"weight_map": {"a": "shard.bin"}}))
    result = verify(tmp_path, model, [entry(f"weights/{index.name}", index.read_bytes()), entry("shard.bin", b"part")])
    assert result.exit_code == 1
    assert "Missing: weights/shard.bin" in result.output


def test_verify_one_file(tmp_path):
    artifact = tmp_path / "renamed.gguf"
    artifact.write_bytes(b"weights")
    claim = entry("model.gguf", b"weights")
    claim["sha256"] = claim["sha256"].upper()
    assert verify(tmp_path, artifact, [claim]).exit_code == 0

    artifact.write_bytes(b"changed")
    result = verify(tmp_path, artifact, [claim])
    assert result.exit_code == 1
    assert "mismatch" in result.output
    assert artifact.read_bytes() == b"changed"


def test_single_file_does_not_need_a_filename_in_the_url(tmp_path):
    data = tmp_path / "data.jsonl"
    data.write_bytes(b"data")
    claim = entry("", b"data")
    assert verify(tmp_path, data, [claim], "ProvenanceRecord").exit_code == 0
    assert verify(tmp_path, tmp_path, [claim], "ProvenanceRecord").exit_code == 1


def test_report_all_file_problems(tmp_path, model):
    (model / "model.safetensors").write_bytes(b"changed")
    (model / "adapter.safetensors").write_bytes(b"unlisted")
    index = model / "model.safetensors.index.json"
    index.write_bytes(b"{}")
    result = verify(tmp_path, model, [
        entry("model.safetensors", b"original"), entry(index.name, b"{}"), entry("config.json", b"{}"),
    ])

    assert result.exit_code == 1
    assert "mismatch: model.safetensors" in result.output
    assert "model.safetensors.index.json: Invalid weight_map" in result.output
    assert "Missing: config.json" in result.output
    assert "Uncovered: adapter.safetensors" in result.output


@pytest.mark.parametrize("name", ["model.SAFETENSORS", "model.safetensors.INDEX.JSON"])
def test_unlisted_weights_and_indexes_with_uppercase_suffixes(tmp_path, model, name):
    (model / "part.safetensors").write_bytes(b"part")
    (model / name).write_bytes(b"extra")
    result = verify(tmp_path, model, [entry("part.safetensors", b"part")])
    assert result.exit_code == 1
    assert f"Uncovered: {name}" in result.output


def test_weight_suffix_ignores_case_but_record_paths_are_exact(tmp_path, model):
    weights = model / "model.SAFETENSORS"
    weights.write_bytes(b"weights")
    result = verify(tmp_path, model, [entry(weights.name, b"weights")])
    assert result.exit_code == 0, result.output

    result = verify(tmp_path, model, [entry("model.safetensors", b"weights")])
    assert result.exit_code == 1
    assert "Missing: model.safetensors" in result.output
    assert "Uncovered: model.SAFETENSORS" in result.output


@pytest.mark.parametrize("name", ["model.safetensors.index.json", "model.safetensors.INDEX.JSON"])
def test_index_names_a_shard_missing_from_both_record_and_disk(tmp_path, model, name):
    (model / "other.safetensors").write_bytes(b"other")
    index = model / name
    index.write_text(json.dumps({"weight_map": {"a": "part.safetensors"}}))
    result = verify(tmp_path, model, [entry(name, index.read_bytes()), entry("other.safetensors", b"other")])
    assert result.exit_code == 1
    assert "Missing: part.safetensors" in result.output


@pytest.mark.parametrize("covered", [False, True])
def test_check_the_index_before_reading_shard_names(tmp_path, model, covered):
    (model / "model.bin").write_bytes(b"weights")
    index = model / "pytorch_model.bin.index.json"
    index.write_bytes(b"corrupted")
    entries = [entry("model.bin", b"weights")]
    if covered:
        entries.append(entry(index.name, b'{"weight_map":{"a":"model.bin"}}'))
    result = verify(tmp_path, model, entries)
    assert result.exit_code == 1
    reason = "SHA-256 mismatch" if covered else "Uncovered"
    assert f"{reason}: {index.name}" in result.output


@pytest.mark.parametrize("mapping", [{}, {"x": "../external.bin"}, {"x": ["file.bin"]}])
def test_reject_invalid_weight_map(tmp_path, model, mapping):
    index = model / "model.safetensors.index.json"
    index.write_text(json.dumps({"weight_map": mapping}))
    result = verify(tmp_path, model, [entry(index.name, index.read_bytes())])
    assert result.exit_code == 1
    assert "Invalid weight_map" in result.output


@pytest.mark.parametrize("distribution", [
    None, [], [{"contentUrl": "https://example.org/model.bin", "sha256": "bogus"}],
    [entry("a/model.bin", b"one"), entry("a/%6dodel.bin", b"two")],
    [entry("a/%2E%2E/model.bin", b"two")],
    [entry("..%2Foutside", b"secret")],
])
def test_reject_unusable_distribution(tmp_path, model, distribution):
    (tmp_path / "outside").write_bytes(b"secret")
    (model / "model.bin").write_bytes(b"two")
    result = verify(tmp_path, model, distribution)
    assert result.exit_code == 1
    assert "distribution" in result.output
    assert "download=1" not in result.output


@pytest.mark.parametrize("directory", [False, True], ids=["file", "directory"])
def test_reject_symlink_as_artifact(tmp_path, model, directory):
    weights = model / "model.bin"
    weights.write_bytes(b"weights")
    link = tmp_path / "link"
    link.symlink_to(model if directory else weights, target_is_directory=directory)

    result = verify(tmp_path, link, [entry(weights.name, b"weights")])
    assert result.exit_code == 1
    assert "symbolic link" in result.output


def test_reject_symlink_as_record_file(tmp_path, model):
    weights = model / "model.bin"
    weights.write_bytes(b"weights")
    target = tmp_path / "target-record.jsonld"
    target.write_text(json.dumps({
        "type": "TrainingProvenanceRecord",
        "distribution": [entry(weights.name, b"weights")],
    }))
    link = tmp_path / "record-link.jsonld"
    link.symlink_to(target)

    result = CliRunner().invoke(app, ["verify", "--record-file", str(link), "--artifact", str(weights)])
    assert result.exit_code == 1
    assert "symbolic link" in result.output


def test_reject_external_link(tmp_path, model):
    outside = tmp_path / "outside"
    outside.write_bytes(b"secret")
    (model / "model.bin").symlink_to(outside)
    result = verify(tmp_path, model, [entry("model.bin", b"secret")])
    assert result.exit_code == 1
    assert "model.bin" in result.output


def test_dataset_matches_percent_encoded_filename(tmp_path):
    folder = tmp_path / "corpus"
    folder.mkdir()
    (folder / "my data.jsonl").write_bytes(b"data")
    result = verify(tmp_path, folder, [entry("my%20data.jsonl", b"data")], "ProvenanceRecord")
    assert result.exit_code == 0, result.output


def test_one_file_cannot_stand_for_multiple_entries(tmp_path):
    artifact = tmp_path / "a.bin"
    artifact.write_bytes(b"a")
    result = verify(tmp_path, artifact, [entry("a.bin", b"a"), entry("b.bin", b"b")])
    assert result.exit_code == 1
    assert "directory" in result.output


def test_config_alone_is_not_a_model(tmp_path, model):
    (model / "config.json").write_bytes(b"{}")
    result = verify(tmp_path, model, [entry("config.json", b"{}")])
    assert result.exit_code == 1
    assert "weights" in result.output


def test_reject_duplicate_json_keys(tmp_path):
    artifact = tmp_path / "model.bin"
    artifact.write_bytes(b"weights")
    record = tmp_path / "record.jsonld"
    items = json.dumps([entry(artifact.name, artifact.read_bytes())])
    record.write_text('{"type":"TrainingProvenanceRecord","distribution":[],"distribution":' + items + '}')
    result = CliRunner().invoke(app, ["verify", "--record-file", str(record), "--artifact", str(artifact)])
    assert result.exit_code == 1
    assert "Duplicate" in result.output


@pytest.mark.parametrize("option", ["--record-file", "--artifact"])
def test_reject_repeated_options(option):
    args = ["verify", "--record-file", "one", "--artifact", "two", option, "three"]
    result = CliRunner().invoke(app, args)
    assert result.exit_code == 2
    assert "once" in result.output
