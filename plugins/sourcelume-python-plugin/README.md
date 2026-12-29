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
| `sourcelume generate` | Generates a `provenance-record.json` spec file from project metadata. |
| `sourcelume validate` | Validates the spec against the registry's `/records/validate` endpoint. |
| `sourcelume publish` | Submits the generated spec to the registry (`POST /records`). |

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

---

## Configuration

The following configuration options are supported via CLI flags:

| Parameter | CLI Flag | Description |
|---|---|---|
| `overwrite` | `--overwrite` | Allow `generate` to replace an existing record. By default, identical output is reused and a difference stops generation. |
| `registry_url` | `--registry-url` | URL of the Sourcelume Registry. Default: `http://localhost:8082`. |
| `token` | `--token` | Bearer token for authentication. |
| `username` | `--username` | Registry username for HTTP Basic Auth. |
| `password` | `--password` | Registry password for HTTP Basic Auth. |
| `allow_conflict`| `--allow-conflict`| Warn and exit with code 0 on HTTP 409. The existing record stays unchanged. |

---

## Building and Testing

### Development

```bash
cd plugins/sourcelume-python-plugin

# Run tests
uv run pytest
```

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
