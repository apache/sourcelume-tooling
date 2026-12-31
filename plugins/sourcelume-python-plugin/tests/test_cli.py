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

"""Tests for Sourcelume CLI."""

import json
import stat

import pytest
from typer.testing import CliRunner
import respx
import httpx
import typer
from sourcelume.cli import app, generate

runner = CliRunner()


def test_cli_generate_command(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[project]
name = "cli-test-pkg"
version = "0.1.0"
license = { text = "Apache-2.0" }
authors = [{ name = "Jane Doe" }]
"""
    )

    result = runner.invoke(app, ["generate", str(tmp_path)])
    assert result.exit_code == 0
    assert "Successfully generated" in result.stdout

    output = tmp_path / "provenance-record.json"
    # Simulate a previous build without sleeping for a change of second.
    original = output.read_bytes()
    previous = original.replace(json.loads(original)["created"].encode(), b"2020-01-01T00:00:00Z")
    output.write_bytes(previous)
    assert runner.invoke(app, ["generate", str(tmp_path)]).exit_code == 0
    assert output.read_bytes() == previous

    output.write_bytes(previous + b"\r\n")
    with pytest.raises(typer.Exit):
        generate(tmp_path)
    assert output.read_bytes() == previous + b"\r\n"


@pytest.mark.parametrize("license_field", [
    "",
    'license = "   "',
    'license = { file = "LICENSE" }',
    'classifiers = ["License :: OSI Approved"]',
    'classifiers = ["License :: Other/Proprietary License"]',
    'classifiers = ["License :: Public Domain"]',
])
def test_generate_without_license_iri_writes_a_draft(tmp_path, license_field):
    (tmp_path / "pyproject.toml").write_text(
        f'[project]\nname = "example"\nversion = "1.0"\nauthors = [{{ name = "Jane Doe" }}]\n{license_field}\n'
    )
    result = runner.invoke(app, ["generate", str(tmp_path)])

    assert result.exit_code == 0
    record = json.loads((tmp_path / "provenance-record.json").read_text())
    assert "license" not in record
    assert "licenseCategory" not in record
    assert "Supply a license" in result.output


def test_generate_with_dynamic_version_writes_a_draft(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nname = "dynamic-pkg"\ndynamic = ["version"]\nlicense = { text = "Apache-2.0" }\nauthors = [{ name = "Jane Doe" }]\n'
    )
    result = runner.invoke(app, ["generate", str(tmp_path)])

    assert result.exit_code == 0
    record = json.loads((tmp_path / "provenance-record.json").read_text())
    assert record["name"] == "dynamic-pkg"
    assert record["identifier"] == "sourcelume://python/dynamic-pkg"
    assert "version" not in record
    assert "id" not in record
    assert "Draft written to" in result.output
    assert "Supply a version before validation." in result.output


def test_generate_without_name_writes_a_draft(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nversion = "1.0.0"\nlicense = { text = "Apache-2.0" }\nauthors = [{ name = "Jane Doe" }]\n'
    )
    result = runner.invoke(app, ["generate", str(tmp_path)])

    assert result.exit_code == 0
    record = json.loads((tmp_path / "provenance-record.json").read_text())
    assert record["version"] == "1.0.0"
    assert "name" not in record
    assert "id" not in record
    assert "identifier" not in record
    assert "Draft written to" in result.output
    assert "Supply a name before validation." in result.output


def test_generate_without_pyproject_writes_a_draft(tmp_path):
    result = runner.invoke(app, ["generate", str(tmp_path)])

    assert result.exit_code == 0
    record = json.loads((tmp_path / "provenance-record.json").read_text())
    for field in ("id", "identifier", "name", "version", "license", "licenseCategory", "creator"):
        assert field not in record
    assert "Draft written to" in result.output
    assert "Supply name, version, license, and creator before validation." in result.output


TRAINING_RECORD = {
    "type": "TrainingProvenanceRecord",
    "name": "Tiny char-LM",
    "modelUri": "tiny-lm",
    "modelVersion": "v1",
    "disclosure": "complete",
    "trainingData": [
        {
            "dataset": "https://sourcelume.apache.org/records/sample/gutenberg-alice-1865",
            "phase": "pretraining",
            "tokens": 20000,
            "share": 1.0,
        }
    ],
}


@respx.mock
def test_cli_validate_command(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[project]
name = "cli-test-pkg"
version = "0.1.0"
license = { text = "Apache-2.0" }
authors = [{ name = "Jane Doe" }]
"""
    )

    # Generate first
    gen_result = runner.invoke(app, ["generate", str(tmp_path)])
    assert gen_result.exit_code == 0

    # Mock validation endpoint
    respx.post("http://localhost:8082/records/validate").mock(
        return_value=httpx.Response(200, json={"conforms": True})
    )

    val_result = runner.invoke(app, ["validate", str(tmp_path), "--registry-url", "http://localhost:8082"])
    assert val_result.exit_code == 0
    assert "Validation successful!" in val_result.stdout


@respx.mock
def test_cli_publish_command(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[project]
name = "cli-test-pkg"
version = "0.1.0"
license = { text = "Apache-2.0" }
authors = [{ name = "Jane Doe" }]
"""
    )

    runner.invoke(app, ["generate", str(tmp_path)])

    respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(201, json={"recordStatus": "VALIDATED", "qualifiedName": "urn:test"})
    )

    pub_result = runner.invoke(app, ["publish", str(tmp_path), "--registry-url", "http://localhost:8082"])
    assert pub_result.exit_code == 0
    assert "Publication successful!" in pub_result.stdout


@respx.mock
def test_cli_publish_conflict_command(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[project]
name = "cli-test-pkg"
version = "0.1.0"
license = { text = "Apache-2.0" }
authors = [{ name = "Jane Doe" }]
"""
    )

    runner.invoke(app, ["generate", str(tmp_path)])

    respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(409, json={"error": "Conflict"})
    )

    # Without allow-conflict -> failure
    pub_result_fail = runner.invoke(app, ["publish", str(tmp_path), "--registry-url", "http://localhost:8082"])
    assert pub_result_fail.exit_code == 1
    assert "Publication failed" in (pub_result_fail.stdout + pub_result_fail.stderr)

    # Allowing the conflict only makes it non-fatal.
    pub_result_ok = runner.invoke(app, ["publish", str(tmp_path), "--registry-url", "http://localhost:8082", "--allow-conflict"])
    assert pub_result_ok.exit_code == 0
    assert "HTTP 409" in pub_result_ok.output
    assert "Publication successful!" not in pub_result_ok.output


@pytest.mark.parametrize(
    "command, status, body",
    [
        ("validate", 200, '{"conforms":false}'),
        ("validate", 200, '{"conforms":"true"}'),
        ("validate", 200, '{"conforms":1}'),
        ("validate", 200, '{"conforms":true} garbage'),
        ("validate", 200, '{}'),
        ("validate", 201, '{"conforms":true}'),
        ("validate", 422, '{"conforms":true}'),
        ("publish", 200, '{"recordStatus":"PENDING"}'),
        ("publish", 201, '{}'),
        ("publish", 201, 'not JSON'),
        ("publish", 201, '{"recordStatus":"VALIDATED"}{}'),
        ("publish", 202, '{"recordStatus":"VALIDATED"}'),
        ("publish", 204, ''),
    ],
)
@respx.mock
def test_cli_requires_registry_confirmation(tmp_path, command, status, body):
    (tmp_path / "provenance-record.json").write_text(json.dumps(TRAINING_RECORD))
    endpoint = "/records/validate" if command == "validate" else "/records"
    respx.post("http://localhost:8082" + endpoint).mock(return_value=httpx.Response(status, text=body))

    result = runner.invoke(app, [command, str(tmp_path), "--registry-url", "http://localhost:8082"])

    assert result.exit_code == 1
    assert f"HTTP {status}" in result.output
    assert "successful!" not in result.output


@respx.mock
def test_cli_validate_passes_model_records_through_untouched(tmp_path):
    (tmp_path / "provenance-record.json").write_text(json.dumps(TRAINING_RECORD))
    route = respx.post("http://localhost:8082/records/validate").mock(
        return_value=httpx.Response(200, json={"conforms": True})
    )

    result = runner.invoke(app, ["validate", str(tmp_path), "--registry-url", "http://localhost:8082"])

    assert result.exit_code == 0
    assert "Validation successful!" in result.stdout
    sent = json.loads(route.calls.last.request.content)
    assert sent == TRAINING_RECORD  # verbatim: no model ever reshaped it


@respx.mock
def test_cli_publish_passes_model_records_through_untouched(tmp_path):
    (tmp_path / "provenance-record.json").write_text(json.dumps(TRAINING_RECORD))
    route = respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(200, json={"recordStatus": "VALIDATED"})
    )

    result = runner.invoke(app, ["publish", str(tmp_path), "--registry-url", "http://localhost:8082"])

    assert result.exit_code == 0
    assert "Publication successful!" in result.stdout
    assert json.loads(route.calls.last.request.content) == TRAINING_RECORD



@respx.mock
def test_cli_publish_fails_when_the_registry_stores_the_record_as_incomplete(tmp_path):
    (tmp_path / "provenance-record.json").write_text(json.dumps(TRAINING_RECORD))
    respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(
            201,
            json={
                "recordStatus": "INCOMPLETE",
                "validationIssues": json.dumps([{"path": "/", "message": "required property 'license' not found"}]),
            },
        )
    )

    result = runner.invoke(app, ["publish", str(tmp_path), "--registry-url", "http://localhost:8082"])

    assert result.exit_code == 1
    assert "Publication successful!" not in result.output
    assert "INCOMPLETE" in result.output
    assert "/: required property 'license' not found" in result.output


@respx.mock
def test_cli_publish_allow_conflict_shows_the_registry_reason(tmp_path):
    (tmp_path / "provenance-record.json").write_text(json.dumps(TRAINING_RECORD))
    respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(409, json={"reason": "The id belongs to a VALIDATED record"})
    )

    result = runner.invoke(
        app, ["publish", str(tmp_path), "--registry-url", "http://localhost:8082", "--allow-conflict"]
    )

    assert result.exit_code == 0
    assert "The id belongs to a VALIDATED record" in result.output

def test_cli_rejects_broken_json_with_a_clean_error(tmp_path):
    (tmp_path / "provenance-record.json").write_text("{not json")

    result = runner.invoke(app, ["validate", str(tmp_path), "--registry-url", "http://localhost:8082"])

    assert result.exit_code == 1
    assert "not valid JSON" in result.output


# A valid dataset record whose content the plugin's model would change if it
# re-serialized it: a field the model doesn't have (contentCreatedEnd), a
# creator without a role, no licenseCategory, plus CRLF line ends and
# non-ASCII text that a re-encoding would not keep byte for byte.
DATASET_RECORD_BYTES = (
    '{\r\n'
    '  "@context": "https://sourcelume.apache.org/context/0.0.1/sourcelume.jsonld",\r\n'
    '  "id": "https://example.org/records/bytes-test",\r\n'
    '  "type": "ProvenanceRecord",\r\n'
    '  "identifier": "https://example.org/datasets/bytes-test",\r\n'
    '  "name": "Æblegrød – bytes test",\r\n'
    '  "license": "https://spdx.org/licenses/CC0-1.0.html",\r\n'
    '  "creator": [{"type": "schema:Organization", "name": "Example Org"}],\r\n'
    '  "created": "2026-11-06T00:00:00Z",\r\n'
    '  "added": "2026-11-06T00:00:00Z",\r\n'
    '  "contentCreated": "2020-01-01T00:00:00Z",\r\n'
    '  "contentCreatedEnd": "2020-12-31T00:00:00Z",\r\n'
    '  "origin": "Collected for the test",\r\n'
    '  "custodyChain": [{"agent": "https://example.org/agents/a", "action": "collected", "startTime": "2020-01-01T00:00:00Z"}]\r\n'
    '}\r\n'
).encode("utf-8")


@pytest.mark.parametrize(
    "original", [json.dumps(TRAINING_RECORD).encode(), DATASET_RECORD_BYTES, b""],
    ids=["training", "dataset", "empty"],
)
def test_generate_requires_consent_to_replace_an_existing_record(tmp_path, original):
    output = tmp_path / "provenance-record.json"
    output.write_bytes(original)
    output.chmod(0o600)
    source = tmp_path / "original.json"
    source.hardlink_to(output)

    result = runner.invoke(app, ["generate", str(tmp_path)])
    assert result.exit_code == 1
    assert "--overwrite" in result.output
    assert output.read_bytes() == original

    result = runner.invoke(app, ["generate", "--overwrite", str(tmp_path)])
    assert result.exit_code == 0
    assert json.loads(output.read_bytes())["type"] == "ProvenanceRecord"
    assert source.read_bytes() == original
    assert stat.S_IMODE(output.stat().st_mode) == stat.S_IMODE(source.stat().st_mode)


def test_generate_requires_a_boolean_overwrite_flag(tmp_path):
    output = tmp_path / "provenance-record.json"
    output.write_bytes(DATASET_RECORD_BYTES)
    # Older Typer/Click combinations passed the default as a nonempty string.
    with pytest.raises(typer.Exit):
        generate(tmp_path, overwrite="False")
    assert output.read_bytes() == DATASET_RECORD_BYTES


def test_generate_does_not_follow_a_dangling_symlink(tmp_path):
    target = tmp_path / "external"
    output = tmp_path / "provenance-record.json"
    output.symlink_to(target)
    result = runner.invoke(app, ["generate", str(tmp_path)])
    assert result.exit_code == 1
    assert not target.exists()
    assert output.is_symlink()


@respx.mock
def test_cli_validate_sends_dataset_records_byte_for_byte(tmp_path):
    (tmp_path / "provenance-record.json").write_bytes(DATASET_RECORD_BYTES)
    route = respx.post("http://localhost:8082/records/validate").mock(
        return_value=httpx.Response(200, json={"conforms": True})
    )

    result = runner.invoke(app, ["validate", str(tmp_path), "--registry-url", "http://localhost:8082"])

    assert result.exit_code == 0
    assert route.calls.last.request.content == DATASET_RECORD_BYTES


@respx.mock
def test_cli_publish_sends_dataset_records_byte_for_byte(tmp_path):
    (tmp_path / "provenance-record.json").write_bytes(DATASET_RECORD_BYTES)
    route = respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(201, json={"recordStatus": "VALIDATED"})
    )

    result = runner.invoke(app, ["publish", str(tmp_path), "--registry-url", "http://localhost:8082"])

    assert result.exit_code == 0
    assert route.calls.last.request.content == DATASET_RECORD_BYTES


@pytest.mark.parametrize("command, endpoint, verdict, payload", [
    ("validate", "/records/validate", {"conforms": True}, DATASET_RECORD_BYTES),
    ("publish", "/records", {"recordStatus": "VALIDATED"}, json.dumps(TRAINING_RECORD, indent=2).encode()),
], ids=["validate-dataset", "publish-training"])
@respx.mock
def test_cli_uses_explicit_record_file(tmp_path, monkeypatch, command, endpoint, verdict, payload):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "provenance-record.json").write_text("unrelated draft")
    (tmp_path / "records").mkdir()
    (tmp_path / "records" / "export.jsonld").write_bytes(payload)
    route = respx.post("http://localhost:8082" + endpoint).mock(return_value=httpx.Response(200, json=verdict))

    result = runner.invoke(app, [command, "--record-file", "records/export.jsonld"])

    assert result.exit_code == 0, result.output
    assert route.calls.last.request.content == payload


@pytest.mark.parametrize("command", ["validate", "publish"])
@pytest.mark.parametrize("first_arg", [".", "--record-file=provenance-record.json"])
@respx.mock
def test_cli_rejects_ambiguous_record_paths(tmp_path, monkeypatch, command, first_arg):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "provenance-record.json").write_bytes(DATASET_RECORD_BYTES)
    record_file = tmp_path / "model.jsonld"
    record_file.write_text(json.dumps(TRAINING_RECORD))

    result = runner.invoke(app, [command, first_arg, "--record-file", str(record_file)])

    assert result.exit_code == 2
    assert "Specify either PROJECT_DIR" in result.output
    assert not respx.calls


@respx.mock
def test_missing_record_file_never_falls_back_to_project_record(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    (tmp_path / "provenance-record.json").write_bytes(DATASET_RECORD_BYTES)

    result = runner.invoke(app, ["publish", "--record-file", "missing.jsonld"])

    assert result.exit_code == 1
    assert "missing.jsonld not found" in result.output
    assert not respx.calls


def test_cli_rejects_json_that_is_not_an_object(tmp_path):
    (tmp_path / "provenance-record.json").write_text("[1, 2]")

    result = runner.invoke(app, ["validate", str(tmp_path), "--registry-url", "http://localhost:8082"])

    assert result.exit_code == 1
    assert "not a JSON object" in result.output


@respx.mock
def test_cli_rejects_a_record_that_is_not_plain_utf8_before_sending(tmp_path):
    route = respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(201, json={"recordStatus": "VALIDATED"})
    )
    model = json.dumps(TRAINING_RECORD)
    for name, raw in [("bom", b"\xef\xbb\xbf" + model.encode("utf-8")), ("utf16", model.encode("utf-16"))]:
        (tmp_path / "provenance-record.json").write_bytes(raw)

        result = runner.invoke(app, ["publish", str(tmp_path), "--registry-url", "http://localhost:8082"])

        assert result.exit_code == 1, name
        assert "not valid JSON" in result.output, name
    assert not route.called


@respx.mock
def test_cli_validate_and_publish_fail_cleanly_when_record_is_a_directory(tmp_path):
    (tmp_path / "provenance-record.json").mkdir()
    validate_route = respx.post("http://localhost:8082/records/validate").mock(
        return_value=httpx.Response(200, json={"conforms": True})
    )
    publish_route = respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(201, json={"recordStatus": "VALIDATED"})
    )

    for cmd in ("validate", "publish"):
        result = runner.invoke(app, [cmd, str(tmp_path), "--registry-url", "http://localhost:8082"])
        assert result.exit_code == 1, cmd
        assert result.exception is None or isinstance(result.exception, SystemExit), cmd
        assert "not a file" in result.output, cmd

    assert not validate_route.called
    assert not publish_route.called


@respx.mock
def test_cli_validate_and_publish_fail_cleanly_when_record_is_missing(tmp_path):
    validate_route = respx.post("http://localhost:8082/records/validate").mock(
        return_value=httpx.Response(200, json={"conforms": True})
    )
    publish_route = respx.post("http://localhost:8082/records").mock(
        return_value=httpx.Response(201, json={"recordStatus": "VALIDATED"})
    )

    for cmd in ("validate", "publish"):
        result = runner.invoke(app, [cmd, str(tmp_path), "--registry-url", "http://localhost:8082"])
        assert result.exit_code == 1, cmd
        assert "not found" in result.output, cmd

    assert not validate_route.called
    assert not publish_route.called
