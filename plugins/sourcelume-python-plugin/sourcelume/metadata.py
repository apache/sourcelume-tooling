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

import os
import datetime
import logging
import subprocess
import re
from typing import Optional, Any
import tomlkit
from .models import ProvenanceRecord, Creator, CustodyChainEntry
from .spdx import CANONICAL_MAP, KNOWN_LICENSE_IRIS, to_spdx_iri


logger = logging.getLogger(__name__)


class MetadataExtractor:
    def __init__(self, project_dir: str):
        self.project_dir = project_dir
        self.pyproject_path = os.path.join(project_dir, "pyproject.toml")

    def extract(self, *, created: Optional[str] = None) -> ProvenanceRecord:
        """Extracts metadata from pyproject.toml and returns a ProvenanceRecord."""
        record_data: dict[str, Any] = {}

        # Try to load pyproject.toml
        if os.path.exists(self.pyproject_path):
            with open(self.pyproject_path, "r", encoding="utf-8") as f:
                try:
                    data = tomlkit.parse(f.read())
                    self._apply_toml_metadata(data, record_data)
                except Exception as exc:
                    logger.warning("Failed to parse %s: %s", self.pyproject_path, exc)

        # Apply fallbacks/defaults if necessary
        self._apply_fallbacks(record_data)

        # Set timestamps (UTC ISO-8601 with Z)
        now_iso = created or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        record_data["added"] = now_iso
        record_data["content_created"] = now_iso
        record_data["created"] = now_iso

        # Set origin if not already set
        if "origin" not in record_data or not record_data["origin"]:
            try:
                origin = subprocess.check_output(
                    ["git", "remote", "get-url", "origin"],
                    cwd=self.project_dir,
                    text=True,
                    stderr=subprocess.DEVNULL,
                ).strip()
                record_data["origin"] = origin
            except Exception:
                pkg_name = record_data.get("name")
                record_data["origin"] = (
                    f"https://sourcelume.apache.org/python/{pkg_name}"
                    if pkg_name
                    else "https://sourcelume.apache.org/python"
                )

        # Initialize custody chain with creation event
        agent = record_data.get("origin") or "https://sourcelume.apache.org/agents/python-plugin"
        if not (agent.startswith("http://") or agent.startswith("https://") or agent.startswith("urn:")):
            clean_agent = re.sub(r"[^a-zA-Z0-9.-]", "_", agent)
            agent = f"urn:sourcelume:agent:{clean_agent}"

        pkg_name = record_data.get("name")
        pkg_version = record_data.get("version")
        if pkg_name and pkg_version:
            action = f"Build and package Python package {pkg_name}:{pkg_version}"
        elif pkg_name:
            action = f"Build and package Python package {pkg_name}"
        else:
            action = "Build and package Python package"

        record_data["custody_chain"] = [
            CustodyChainEntry(
                agent=agent,
                action=action,
                start_time=now_iso
            )
        ]

        return ProvenanceRecord(**record_data)

    def _apply_toml_metadata(self, data: tomlkit.TOMLDocument, record_data: dict[str, Any]):
        # Extract core project metadata
        pep621 = data.get("project", {})
        project = data.get("tool", {}).get("poetry") or pep621

        for key in ("name", "version"):
            val = project.get(key)
            if not (isinstance(val, str) and val.strip()):
                val = pep621.get(key)
            if isinstance(val, str) and val.strip():
                record_data[key] = val.strip()

        # A project may use Poetry for packaging but declare its license in [project].
        license_info = project.get("license", pep621.get("license"))
        license_val = None
        if isinstance(license_info, dict):
            # PEP 621 / Poetry style: {text = "MIT", file = "LICENSE"}
            license_val = license_info.get("text")
        elif isinstance(license_info, str):
            license_val = license_info

        license_iri = to_spdx_iri(license_val)
        declared = isinstance(license_val, str) and license_val.strip()
        if declared and not license_iri:
            logger.warning(
                "License %.80r is not recognized. Use a known license name or a license URL.",
                license_val.strip(),
            )
        # A declared license always wins over classifiers, even if unrecognized.
        if not declared:
            # Only a recognized name below a Trove category identifies a license.
            # "License :: Public Domain" alone, for example, does not imply CC0.
            for classifier in project.get("classifiers", pep621.get("classifiers", [])):
                parts = classifier.split("::")
                if len(parts) >= 3 and parts[0].strip() == "License":
                    license_iri = CANONICAL_MAP.get(parts[-1].strip().lower())
                    if license_iri:
                        break

        if license_iri:
            record_data["license"] = license_iri
            if license_iri in KNOWN_LICENSE_IRIS:
                record_data["license_category"] = "open-source"

        # Handle authors/creators
        authors = project.get("authors", [])
        creators = []
        for author in authors:
            if isinstance(author, dict):
                name = author.get("name")
                if not isinstance(name, str) or not name.strip():
                    continue
                email = author.get("email")
                org_type = "schema:Organization" if "foundation" in name.lower() or "group" in name.lower() or "team" in name.lower() else "schema:Person"
                creators.append(Creator(type=org_type, name=name, role="originator", email=email))
            elif isinstance(author, str):
                stripped = author.strip()
                lt = stripped.find("<")
                gt = stripped.find(">", lt + 1) if lt != -1 else -1
                if lt != -1 and gt != -1:
                    name_part = stripped[:lt].strip()
                    email_part = stripped[lt + 1:gt].strip() or None
                    org_type = "schema:Organization" if "foundation" in name_part.lower() or "group" in name_part.lower() or "team" in name_part.lower() else "schema:Person"
                    creators.append(Creator(type=org_type, name=name_part, role="originator", email=email_part))
                else:
                    org_type = "schema:Organization" if "foundation" in stripped.lower() or "group" in stripped.lower() or "team" in stripped.lower() else "schema:Person"
                    creators.append(Creator(type=org_type, name=stripped, role="originator"))
            else:
                creators.append(Creator(name=str(author), role="originator"))

        creators = [creator for creator in creators if creator.name.strip()]
        if creators:
            record_data["creator"] = creators

    def _apply_fallbacks(self, record_data: dict[str, Any]):
        name = (record_data.get("name") or "").strip()
        if name:
            record_data["name"] = name
        else:
            record_data.pop("name", None)

        version = (record_data.get("version") or "").strip()
        if version:
            record_data["version"] = version
        else:
            record_data.pop("version", None)

        if name:
            slug_name = re.sub(r"\s+", "-", name.lower())
            if not record_data.get("identifier"):
                record_data["identifier"] = f"sourcelume://python/{slug_name}"
            if version and not record_data.get("id"):
                record_data["id"] = f"urn:sourcelume:python:{slug_name}:{version}"
