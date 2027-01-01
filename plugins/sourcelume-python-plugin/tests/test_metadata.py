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

"""Tests for metadata extraction."""

import json
from sourcelume.metadata import MetadataExtractor


def test_metadata_extraction_pep621(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[project]
name = "my-sample-pkg"
version = "1.2.3"
description = "A sample Python package"
license = { text = "MIT" }
authors = [
    { name = "Jane Doe", email = "jane@example.com" },
    { name = "Apache Software Foundation", email = "dev@apache.org" }
]
"""
    )

    extractor = MetadataExtractor(str(tmp_path))
    record = extractor.extract()

    assert record.id == "urn:sourcelume:python:my-sample-pkg:1.2.3"
    assert record.identifier == "sourcelume://python/my-sample-pkg"
    assert record.name == "my-sample-pkg"
    assert record.version == "1.2.3"
    assert record.license == "https://spdx.org/licenses/MIT.html"
    assert record.license_category == "open-source"
    assert len(record.creator) == 2
    assert record.creator[0].name == "Jane Doe"
    assert record.creator[0].type == "schema:Person"
    assert record.creator[1].name == "Apache Software Foundation"
    assert record.creator[1].type == "schema:Organization"
    assert len(record.custody_chain) == 1
    assert record.custody_chain[0].start_time is not None
    assert record.custody_chain[0].action == "Build and package Python package my-sample-pkg:1.2.3"

    json_str = record.to_json_ld()
    data = json.loads(json_str)
    assert data["@context"] == "https://sourcelume.apache.org/context/0.0.1/sourcelume.jsonld"
    assert data["id"] == "urn:sourcelume:python:my-sample-pkg:1.2.3"
    assert data["custodyChain"][0]["startTime"] == record.custody_chain[0].start_time
    assert data["license"] == "https://spdx.org/licenses/MIT.html"


def test_license_classifier_skips_generic_categories(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nlicense = " "\n'
        'classifiers = ["License :: OSI Approved", "License :: OSI Approved :: MIT License"]\n'
    )
    record = MetadataExtractor(str(tmp_path)).extract()
    assert record.license == "https://spdx.org/licenses/MIT.html"


def test_project_license_with_poetry_build_settings(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nlicense = "MIT"\n[tool.poetry]\npackages = []\n'
    )
    record = MetadataExtractor(str(tmp_path)).extract()
    assert record.license == "https://spdx.org/licenses/MIT.html"


def test_metadata_extraction_poetry(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[tool.poetry]
name = "poetry-pkg"
version = "0.5.0"
license = "Apache-2.0"
authors = ["John Smith <john@example.com>"]
"""
    )

    extractor = MetadataExtractor(str(tmp_path))
    record = extractor.extract()

    assert record.id == "urn:sourcelume:python:poetry-pkg:0.5.0"
    assert record.name == "poetry-pkg"
    assert record.license == "https://spdx.org/licenses/Apache-2.0.html"
    assert len(record.creator) == 1
    assert record.creator[0].name == "John Smith"
    assert record.creator[0].email == "john@example.com"
    assert len(record.custody_chain) == 1


def test_metadata_extraction_fallback(tmp_path):
    extractor = MetadataExtractor(str(tmp_path))
    record = extractor.extract()

    assert record.name is None
    assert record.version is None
    assert record.id is None
    assert record.identifier is None
    assert record.license is None
    assert record.license_category is None
    assert record.creator is None
    assert len(record.custody_chain) == 1
    assert record.custody_chain[0].action == "Build and package Python package"

    data = json.loads(record.to_json_ld())
    for field in ("id", "identifier", "name", "version", "license", "licenseCategory", "creator"):
        assert field not in data


def test_metadata_extraction_dynamic_version_leaves_id_unset(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[project]
name = "dynamic-pkg"
dynamic = ["version"]
license = { text = "Apache-2.0" }
"""
    )

    extractor = MetadataExtractor(str(tmp_path))
    record = extractor.extract()

    assert record.name == "dynamic-pkg"
    assert record.version is None
    assert record.identifier == "sourcelume://python/dynamic-pkg"
    assert record.id is None
    assert record.custody_chain[0].action == "Build and package Python package dynamic-pkg"

    data = json.loads(record.to_json_ld())
    assert data["name"] == "dynamic-pkg"
    assert data["identifier"] == "sourcelume://python/dynamic-pkg"
    assert "version" not in data
    assert "id" not in data


def test_metadata_extraction_version_without_name_leaves_id_and_identifier_unset(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[project]
version = "2.1.0"
license = { text = "MIT" }
"""
    )

    extractor = MetadataExtractor(str(tmp_path))
    record = extractor.extract()

    assert record.name is None
    assert record.version == "2.1.0"
    assert record.identifier is None
    assert record.id is None
    assert record.custody_chain[0].action == "Build and package Python package"


def test_metadata_extraction_blank_name_and_version_left_unset(tmp_path):
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        """
[project]
name = "   "
version = "  "
license = "MIT"
"""
    )

    extractor = MetadataExtractor(str(tmp_path))
    record = extractor.extract()

    assert record.name is None
    assert record.version is None
    assert record.identifier is None
    assert record.id is None


def test_unidentified_license_is_left_unset_even_with_a_license_classifier(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        """
[project]
name = "closed-pkg"
version = "1.0.0"
license = "Proprietary"
classifiers = ["License :: OSI Approved :: MIT License"]
"""
    )

    record = MetadataExtractor(str(tmp_path)).extract()

    assert record.license is None
    assert record.license_category is None


def test_license_url_is_kept_without_claiming_a_category(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        """
[project]
name = "url-pkg"
version = "1.0.0"
license = "https://example.org/custom-license"
"""
    )

    record = MetadataExtractor(str(tmp_path)).extract()

    assert record.license == "https://example.org/custom-license"
    assert record.license_category is None


def test_authors_without_a_name_do_not_become_creators(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        """
[project]
name = "anon-pkg"
version = "1.0.0"
authors = [{ email = "someone@example.org" }]
"""
    )

    record = MetadataExtractor(str(tmp_path)).extract()

    assert record.creator is None


def test_authors_with_non_string_name_are_skipped(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        """
[project]
name = "bad-author-pkg"
version = "1.0.0"
authors = [{ name = 123 }, { name = "Jane Doe" }]
"""
    )

    record = MetadataExtractor(str(tmp_path)).extract()

    assert record.creator is not None
    assert [creator.name for creator in record.creator] == ["Jane Doe"]


def test_malformed_pyproject_logs_warning_and_returns_draft(tmp_path, caplog):
    (tmp_path / "pyproject.toml").write_text("[project\nname = 'broken'\n")

    with caplog.at_level("WARNING", logger="sourcelume.metadata"):
        record = MetadataExtractor(str(tmp_path)).extract()

    assert record.name is None
    assert record.version is None
    assert any("Failed to parse" in rec.message for rec in caplog.records)


def test_author_string_parsing_edge_cases(tmp_path):
    (tmp_path / "pyproject.toml").write_text(
        """
[tool.poetry]
name = "edge-pkg"
version = "1.0.0"
authors = [
    "  Jane Doe  ",
    "John Smith <   >",
    "Reversed >Name<",
]
"""
    )

    record = MetadataExtractor(str(tmp_path)).extract()

    assert record.creator is not None
    assert [(c.name, c.email) for c in record.creator] == [
        ("Jane Doe", None),
        ("John Smith", None),
        ("Reversed >Name<", None),
    ]
