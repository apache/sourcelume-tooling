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

import typer
import json
from datetime import datetime
from pathlib import Path
from shutil import copymode
from tempfile import TemporaryDirectory
from typing import Annotated, Optional
from pydantic import ValidationError
from .generator import SourcelumeGenerator
from .client import SourcelumeClient
from .models import ProvenanceRecord
from .verify import verify_artifact

app = typer.Typer(help="Apache Sourcelume Tooling CLI")

ProjectDir = Annotated[Optional[Path], typer.Argument(help="Project directory (defaults to the current directory).")]
# Collect occurrences so a repeated option cannot silently select the last file.
RecordFiles = Annotated[Optional[list[Path]], typer.Option("--record-file", help="Path to one JSON or JSON-LD record.")]


def get_record_path(project_dir: Path) -> Path:
    return project_dir / "provenance-record.json"


def _submission_path(project_dir: Optional[Path], record_files: Optional[list[Path]]) -> Path:
    if record_files and (project_dir is not None or len(record_files) > 1):
        raise typer.BadParameter("Specify either PROJECT_DIR or a single --record-file.")

    record_path = record_files[0] if record_files else get_record_path((project_dir or Path(".")).resolve())
    if not record_path.exists():
        hint = "" if record_files else " Run 'generate' first."
        typer.echo(f"Error: {record_path} not found.{hint}", err=True)
        raise typer.Exit(code=1)
    if not record_path.is_file():
        typer.echo(f"Error: {record_path} is not a file.", err=True)
        raise typer.Exit(code=1)
    return record_path


def load_submission(record_path: Path) -> bytes:
    """Loads a record for submission to the registry, as the file's exact bytes.

    Dataset records (`type: ProvenanceRecord`) are checked against the plugin's
    own model before they leave the machine. Every other record type — the
    spec grows them faster than a local model can — is judged by the registry,
    which is the authority anyway. Either way the file is sent as it is: the
    registry stores and hashes the bytes it receives, so re-serializing here
    would change what the record says (fields the model lacks, its defaults)
    and what a signature over the file covers.
    """
    record_data = record_path.read_bytes()
    try:
        # Decode strictly: the registry accepts only UTF-8 without a BOM, and
        # json.loads on bytes would also accept a BOM or UTF-16.
        parsed = json.loads(record_data.decode("utf-8"))
    except (json.JSONDecodeError, UnicodeDecodeError) as e:
        typer.echo(f"Error: {record_path} is not valid JSON: {e}", err=True)
        raise typer.Exit(code=1)
    if not isinstance(parsed, dict):
        typer.echo(f"Error: {record_path} is not a JSON object.", err=True)
        raise typer.Exit(code=1)
    if parsed.get("type", "ProvenanceRecord") == "ProvenanceRecord":
        try:
            ProvenanceRecord.model_validate_json(record_data)
        except ValidationError as e:
            typer.echo(f"Error: {record_path} is not a valid dataset record: {e}", err=True)
            raise typer.Exit(code=1)
    return record_data

def _missing_draft_fields(record: ProvenanceRecord) -> list[str]:
    missing = []
    if record.name is None:
        missing.append("name")
    if record.version is None:
        missing.append("version")
    if record.license is None:
        missing.append("license")
    if record.creator is None:
        missing.append("creator")
    return missing


def _format_missing_fields(fields: list[str]) -> str:
    if len(fields) == 1:
        return f"a {fields[0]}"
    if len(fields) == 2:
        return f"{fields[0]} and {fields[1]}"
    return f"{', '.join(fields[:-1])}, and {fields[-1]}"


def _generate_record(path: Path, overwrite: bool) -> tuple[ProvenanceRecord, bool]:
    """Return the generated record and whether the output was written."""
    # A string such as "False" from a CLI parser must never authorize replacement.
    overwrite = overwrite is True
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise OSError(f"Expected a regular file at {path}")
    generator = SourcelumeGenerator(str(path.parent))
    if path.exists() and not overwrite:
        # A repeat build may reuse the creation time, but every byte must match.
        original = path.read_bytes()
        conflict = FileExistsError(f"{path} already exists. Use --overwrite to replace it.")
        try:
            created = json.loads(original)["created"]
            datetime.strptime(created, "%Y-%m-%dT%H:%M:%SZ")
        except (ValueError, TypeError, KeyError, RecursionError):
            raise conflict from None

        record = generator.generate(created=created)
        if record.to_json_ld().encode("utf-8") != original:
            raise conflict
        return record, False

    record = generator.generate()
    payload = record.to_json_ld().encode("utf-8")
    if not overwrite:
        with path.open("xb") as output:
            output.write(payload)
        return record, True

    with TemporaryDirectory(dir=path.parent) as temp:
        staged = Path(temp) / path.name
        staged.write_bytes(payload)
        if path.exists():
            copymode(path, staged)
        staged.replace(path)
    return record, True


@app.command()
def generate(
    project_dir: Path = typer.Argument(Path("."), help="Directory of the Python project"),
    overwrite: Annotated[bool, typer.Option("--overwrite", help="Replace an existing provenance record.")] = False,
):
    """Generates a `provenance-record.json` from project metadata."""
    project_dir = Path(project_dir).resolve()
    if not project_dir.is_dir():
        typer.echo(f"Error: {project_dir} is not a directory.", err=True)
        raise typer.Exit(code=1)

    typer.echo(f"Generating provenance record for {project_dir}...")
    output_path = get_record_path(project_dir)
    try:
        record, written = _generate_record(output_path, overwrite)
    except OSError as exc:
        typer.echo(f"Error: {exc}", err=True)
        raise typer.Exit(code=1)

    missing = _missing_draft_fields(record)
    if missing:
        status = "Draft written to" if written else "Draft unchanged at"
        typer.echo(
            f"{status} {output_path}. Supply {_format_missing_fields(missing)} before validation.",
            err=True,
        )
        return

    if not written:
        typer.echo(f"Record unchanged: {output_path}")
        return

    typer.echo(f"Successfully generated: {output_path}")


@app.command()
def validate(
    project_dir: ProjectDir = None,
    registry_url: str = typer.Option("http://localhost:8082", "--registry-url", "-u", envvar="SOURCELUME_REGISTRY_URL"),
    token: Optional[str] = typer.Option(None, "--token", "-t", envvar="SOURCELUME_REGISTRY_TOKEN"),
    username: Optional[str] = typer.Option(None, "--username", "-n", envvar="SOURCELUME_REGISTRY_USERNAME"),
    password: Optional[str] = typer.Option(None, "--password", "-p", envvar="SOURCELUME_REGISTRY_PASSWORD"),
    *,
    record_files: RecordFiles = None,
):
    """Validates a record against the registry. Defaults to PROJECT_DIR/provenance-record.json."""
    record_path = _submission_path(project_dir, record_files)

    typer.echo(f"Validating {record_path} against {registry_url}...")

    record = load_submission(record_path)

    client = SourcelumeClient(
        registry_url=registry_url,
        token=token,
        username=username,
        password=password
    )

    try:
        response = client.validate(record)
        if response.validation_succeeded:
            typer.echo("✅ Validation successful!")
        else:
            detail = response.error_message or (
                f"Validation failed with HTTP {response.status_code}. Expected HTTP 200 with conforms=true. "
                f"Registry response: {response.body or '(empty)'}"
            )
            typer.echo(f"❌ {detail}", err=True)
            raise typer.Exit(code=1)
    finally:
        client.close()


@app.command()
def publish(
    project_dir: ProjectDir = None,
    registry_url: str = typer.Option("http://localhost:8082", "--registry-url", "-u", envvar="SOURCELUME_REGISTRY_URL"),
    token: Optional[str] = typer.Option(None, "--token", "-t", envvar="SOURCELUME_REGISTRY_TOKEN"),
    username: Optional[str] = typer.Option(None, "--username", "-n", envvar="SOURCELUME_REGISTRY_USERNAME"),
    password: Optional[str] = typer.Option(None, "--password", "-p", envvar="SOURCELUME_REGISTRY_PASSWORD"),
    allow_conflict: bool = typer.Option(False, "--allow-conflict", "-c", envvar="SOURCELUME_ALLOW_CONFLICT"),
    *,
    record_files: RecordFiles = None,
):
    """Submits a record to the registry. Defaults to PROJECT_DIR/provenance-record.json."""
    record_path = _submission_path(project_dir, record_files)

    typer.echo(f"Publishing {record_path} to {registry_url}...")

    record = load_submission(record_path)

    client = SourcelumeClient(
        registry_url=registry_url,
        token=token,
        username=username,
        password=password
    )

    try:
        response = client.publish(record)
        if response.is_success and response.is_incomplete:
            typer.echo(
                "❌ Publication incomplete: the registry stored the record as INCOMPLETE. "
                "Fix these issues and publish again:",
                err=True,
            )
            for line in response.validation_issues:
                typer.echo(f"  - {line}", err=True)
            raise typer.Exit(code=1)
        elif response.publication_succeeded:
            typer.echo("✅ Publication successful!")
        elif response.is_conflict and allow_conflict:
            typer.echo(
                f"⚠️ The registry refused the record (HTTP 409): {response.reason or response.body}. "
                "Continuing as --allow-conflict is set.",
                err=True,
            )
        else:
            detail = response.error_message or (
                f"HTTP {response.status_code}. Expected HTTP 200 or 201 with recordStatus=VALIDATED. "
                f"Registry response: {response.body or '(empty)'}"
            )
            typer.echo(f"❌ Publication failed: {detail}", err=True)
            raise typer.Exit(code=1)
    finally:
        client.close()


@app.command()
def verify(
    record_file: Annotated[list[Path], typer.Option("--record-file", metavar="FILE", help="Local Sourcelume record.")],
    artifact: Annotated[list[Path], typer.Option("--artifact", metavar="PATH", help="Local file or directory to check.")],
):
    """Check distribution SHA-256 digests offline. No registry or downloads."""
    if len(record_file) != 1 or len(artifact) != 1:
        raise typer.BadParameter("Specify --record-file and --artifact exactly once each.")
    try:
        count, unchecked = verify_artifact(record_file[0], artifact[0])
    except (ValueError, OSError) as exc:
        typer.echo(f"Error: {exc}", err=True)
        raise typer.Exit(code=1) from exc

    for name in unchecked:
        typer.echo(f"Not checked: {name}", err=True)
    typer.echo(f"SHA-256 matched for {count} {'file' if count == 1 else 'files'} in distribution.")


if __name__ == "__main__":
    app()
