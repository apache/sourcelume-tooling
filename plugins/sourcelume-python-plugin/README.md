<!--
  Licensed to the Apache Software Foundation (ASF) under one
  or more contributor license agreements.  See the NOTICE file
  distributed with this work for additional information regarding
  copyright ownership.  The ASF licenses this file to You under the
  Apache License, Version 2.0 (the "License"); you may not use this
  file except in compliance with the License.  You may obtain a copy
  of the License at

  http://www.apache.org/licenses/LICENSE-2.0

  Unless required by applicable law or agreed to in writing, software
  distributed under the License is distributed on an "AS IS" BASIS,
  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
  See the License for the specific language governing permissions and
  limitations under the License.
-->

# Apache Sourcelume Python Plugin (`sourcelume-python-plugin`)

The `sourcelume-python-plugin` extracts metadata directly from a Python project's `pyproject.toml` (coordinates, organization, developers, license), generates canonical [Sourcelume 0.0.1 Provenance Records](https://sourcelume.apache.org/schema/0.0.1/sourcelume.schema.json), validates them against the registry schema, and publishes them to the registry.

## Goals

| Goal | Description |
|---|---|
| `sourcelume verify` | Checks local files against the SHA-256 digests in a record, offline. |
| `sourcelume generate` | Generates a `provenance-record.json` spec file from project metadata. |
| `sourcelume validate` | Validates the spec against the registry's `/records/validate` endpoint. |
| `sourcelume publish` | Submits a record to the registry (`POST /records`). |

---

## Quickstart & Usage

### 1. Installation

The plugin requires Python 3.11+ and Typer 0.16.0+.
Install it locally using `uv`.

```bash
cd plugins/sourcelume-python-plugin
uv sync
```

### 2. Command-Line Execution

Run commands using `uv run` to ensure they are executed within the managed virtual environment:

```bash
# Generate the record
uv run sourcelume generate .

# Validate the record
uv run sourcelume validate . --registry-url http://localhost:8082

# Publish the record
uv run sourcelume publish . --registry-url http://localhost:8082 --token "$REGISTRY_TOKEN"
```

### 3. Validate or publish an existing record

Use `--record-file` to select a single record, such as a dataset or training
record exported by Apache Front Range. Both commands send the original file
bytes to the registry. Only `publish` stores the record.

```bash
uv run sourcelume validate --record-file records/corpus.jsonld
uv run sourcelume validate --record-file records/model.jsonld

# Publish the dataset first so the model's reference resolves on read.
uv run sourcelume publish --record-file records/corpus.jsonld
uv run sourcelume publish --record-file records/model.jsonld
```

Without `--record-file`, both commands read `provenance-record.json` from
the project directory, which defaults to the current directory. Pass either
a project directory or `--record-file`.

---

## Configuration

The following configuration options are supported via CLI flags:

| Parameter | CLI Flag | Description |
|---|---|---|
| `overwrite` | `--overwrite` | Allow `generate` to replace an existing record. By default, identical output is reused and a difference stops generation. |
| `record_file` | `--record-file` | Path to an existing record for `validate` or `publish`. Relative paths start at the current working directory. |
| `registry_url` | `--registry-url` | URL of the Sourcelume Registry. Default: `http://localhost:8082`. |
| `token` | `--token` | Bearer token for authentication. |
| `username` | `--username` | Registry username for HTTP Basic Auth. |
| `password` | `--password` | Registry password for HTTP Basic Auth. |
| `allow_conflict`| `--allow-conflict`| Warn and exit with code 0 on HTTP 409. The existing record stays unchanged. |

---

## Offline verification

Use a local training or dataset record with a non-empty `distribution`. Each entry
must have a `contentUrl` and a `sha256`. For a Front Range export, set `contentUrls`
in the model metadata for every weight file, shard and index you want to distribute.

```bash
uv run sourcelume verify --record-file records/model.jsonld --artifact ./model
uv run sourcelume verify --record-file records/corpus.jsonld --artifact ./data.jsonl
```

- A single file requires exactly one entry. The local file can be renamed.
- For a directory, the longest shared directory prefix of the decoded URL paths
  maps to `--artifact`. URLs ending in `/release/unet/model.bin` and
  `/release/vae/model.bin` therefore require `unet/model.bin` and `vae/model.bin`.
  With one URL, its file must be at the root. Duplicate relative paths, symbolic
  links, missing files and digest mismatches fail verification.
- A training record checked against a directory must cover all detected weights
  (`.safetensors`, `.bin`, `.gguf`, `.pt`, `.pth`, `.ckpt`, `.onnx`), any
  `.safetensors.index.json` or `.bin.index.json` files and the shards named
  in each index. File type detection ignores case. Paths must match the record
  exactly, including case. Shards must be alongside their index. Other unlisted
  files appear as `Not checked`.

The command never downloads files or contacts the registry. Exit code 0 means the
covered files match the supplied record. Schema validation, publisher identity
and signatures are outside this check.

## Building and Testing

### Development

```bash
cd plugins/sourcelume-python-plugin

# Run tests
uv run pytest
```

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
