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

#[=======================================================================[.rst:
Sourcelume
----------

Apache Sourcelume CMake module for generating, validating, and submitting
canonical Sourcelume Provenance Records (JSON-LD) to a Sourcelume Registry.

Functions
^^^^^^^^^

::

  sourcelume_enable(
      [RECORD_ID <id>]
      [DATASET_IDENTIFIER <uri>]
      [DATASET_NAME <name>]
      [VERSION <version>]
      [LICENSE <license>]
      [LICENSE_CATEGORY <category>]
      [LICENSE_NOTE <note>]
      [LICENSE_SCOPE <scope>]
      [ORIGIN <origin>]
      [CREATOR_NAME <name>]
      [CREATOR_TYPE <type>]
      [CREATOR_ROLE <role>]
      [CUSTODY_AGENT <agent>]
      [CUSTODY_ACTION <action>]
      [REGISTRY_URL <url>]
      [USERNAME <username>]
      [OUTPUT_FILE <path>]
      [FAIL_ON_ERROR <TRUE|FALSE>]
      [DRY_RUN <TRUE|FALSE>]
      [ALLOW_CONFLICT <TRUE|FALSE>]
  )

``sourcelume_enable()`` rejects ``PASSWORD`` and ``TOKEN``, because the helper
scripts it generates would store them in the build directory. The targets read
``SOURCELUME_REGISTRY_PASSWORD`` and ``SOURCELUME_REGISTRY_TOKEN`` from the
environment when they run.

::

  sourcelume_generate(...)
  sourcelume_validate(...)
  sourcelume_publish(...)

Custom Targets
^^^^^^^^^^^^^^

When ``sourcelume_enable()`` is called, the following targets are defined:
- ``sourcelume_generate`` (alias: ``sourcelume-generate``)
- ``sourcelume_validate`` (alias: ``sourcelume-validate``)
- ``sourcelume_publish``  (alias: ``sourcelume-publish``)

#]=======================================================================]

cmake_minimum_required(VERSION 3.19)

# -----------------------------------------------------------------------------
# Utility: Escape JSON strings
# -----------------------------------------------------------------------------
function(_sourcelume_escape_json INPUT_STR OUTPUT_VAR)
    string(REPLACE "\\" "\\\\" _ESC "${INPUT_STR}")
    string(REPLACE "\"" "\\\"" _ESC "${_ESC}")
    string(REPLACE "\n" "\\n" _ESC "${_ESC}")
    string(REPLACE "\r" "\\r" _ESC "${_ESC}")
    string(REPLACE "\t" "\\t" _ESC "${_ESC}")
    set(${OUTPUT_VAR} "${_ESC}" PARENT_SCOPE)
endfunction()

# Quote a value as a safe CMake string argument for generated helper scripts.
function(_sourcelume_quote_cmake INPUT_STR OUTPUT_VAR)
    string(REPLACE "\\" "\\\\" _ESC "${INPUT_STR}")
    string(REPLACE "\"" "\\\"" _ESC "${_ESC}")
    string(REPLACE "\$" "\\\$" _ESC "${_ESC}")
    set(${OUTPUT_VAR} "\"${_ESC}\"" PARENT_SCOPE)
endfunction()

# Append a keyword and safely quoted value if the value is non-empty.
function(_sourcelume_append_arg OUT_VAR KEY VALUE)
    if(NOT "${VALUE}" STREQUAL "")
        _sourcelume_quote_cmake("${VALUE}" _Q_VAL)
        set(_CUR "${${OUT_VAR}}")
        string(APPEND _CUR "\n    ${KEY} ${_Q_VAL}")
        set(${OUT_VAR} "${_CUR}" PARENT_SCOPE)
    endif()
endfunction()

function(_sourcelume_verdict BODY KEY EXPECTED_TYPE OUTPUT_VAR)
    set(${OUTPUT_VAR} "" PARENT_SCOPE)

    # Some CMake versions accept comments and trailing commas. Mask escaped
    # characters and strings so punctuation in registry messages is harmless.
    string(REGEX REPLACE [[\\.]] "_" _TOKENS "${BODY}")
    string(REGEX REPLACE [["[^"]*"]] "_" _TOKENS "${_TOKENS}")
    if(_TOKENS MATCHES "/" OR _TOKENS MATCHES ",[ \t\r\n]*(\\]|}|$)")
        return()
    endif()

    # CMake can ignore trailing input. Read the same response inside both
    # containers so a stray ']' or '}' cannot close both of them early.
    string(JSON _TYPE ERROR_VARIABLE _ERR TYPE "[${BODY}]" 0 "${KEY}")
    if(NOT _TYPE STREQUAL EXPECTED_TYPE)
        return()
    endif()
    string(JSON _VALUE ERROR_VARIABLE _ERR GET "{\"response\":${BODY}}" "response" "${KEY}")
    if(NOT _ERR)
        set(${OUTPUT_VAR} "${_VALUE}" PARENT_SCOPE)
    endif()
endfunction()

# -----------------------------------------------------------------------------
# Utility: Format the validationIssues of a registry answer as "  - path: message"
# lines (the registry sends them as a JSON array inside a string)
# -----------------------------------------------------------------------------
function(_sourcelume_issue_lines RESP_BODY OUTPUT_VAR)
    set(_LINES "")
    string(JSON _ISSUES ERROR_VARIABLE _ERR GET "${RESP_BODY}" "validationIssues")
    if(NOT _ERR)
        string(JSON _COUNT ERROR_VARIABLE _ERR LENGTH "${_ISSUES}")
        if(_ERR)
            string(APPEND _LINES "\n  - ${_ISSUES}")
        elseif(_COUNT GREATER 0)
            math(EXPR _LAST "${_COUNT} - 1")
            foreach(_I RANGE ${_LAST})
                string(JSON _PATH ERROR_VARIABLE _PATH_ERR GET "${_ISSUES}" ${_I} "path")
                string(JSON _MESSAGE ERROR_VARIABLE _MESSAGE_ERR GET "${_ISSUES}" ${_I} "message")
                if(_PATH_ERR OR _PATH STREQUAL "")
                    string(APPEND _LINES "\n  - ${_MESSAGE}")
                else()
                    string(APPEND _LINES "\n  - ${_PATH}: ${_MESSAGE}")
                endif()
            endforeach()
        endif()
    endif()
    set(${OUTPUT_VAR} "${_LINES}" PARENT_SCOPE)
endfunction()

# -----------------------------------------------------------------------------
# Utility: Map license input to canonical SPDX IRI
# -----------------------------------------------------------------------------
function(_sourcelume_to_spdx_iri INPUT_LIC OUTPUT_VAR)
    string(STRIP "${INPUT_LIC}" _LIC_CLEAN)
    if(_LIC_CLEAN STREQUAL "")
        set(${OUTPUT_VAR} "" PARENT_SCOPE)
        return()
    endif()

    string(TOLOWER "${_LIC_CLEAN}" _NORM)

    # Apache Licenses
    if(_NORM STREQUAL "apache-2.0" OR _NORM STREQUAL "apache 2.0" OR _NORM STREQUAL "apache-2"
        OR _NORM STREQUAL "apache license, version 2.0" OR _NORM STREQUAL "apache license 2.0"
        OR _NORM STREQUAL "the apache software license, version 2.0"
        OR _NORM STREQUAL "the apache license, version 2.0"
        OR _NORM STREQUAL "http://www.apache.org/licenses/license-2.0.txt"
        OR _NORM STREQUAL "https://www.apache.org/licenses/license-2.0.txt"
        OR _NORM STREQUAL "http://www.apache.org/licenses/license-2.0"
        OR _NORM STREQUAL "https://www.apache.org/licenses/license-2.0"
        OR _NORM STREQUAL "http://www.apache.org/licenses/license-2.0.html"
        OR _NORM STREQUAL "https://www.apache.org/licenses/license-2.0.html")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/Apache-2.0.html" PARENT_SCOPE)
        return()
    endif()

    # MIT
    if(_NORM STREQUAL "mit" OR _NORM STREQUAL "mit license" OR _NORM STREQUAL "the mit license"
        OR _NORM STREQUAL "http://opensource.org/licenses/mit"
        OR _NORM STREQUAL "https://opensource.org/licenses/mit")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/MIT.html" PARENT_SCOPE)
        return()
    endif()

    # BSD Licenses
    if(_NORM STREQUAL "bsd-3-clause" OR _NORM STREQUAL "bsd 3-clause" OR _NORM STREQUAL "bsd-3"
        OR _NORM STREQUAL "the 3-clause bsd license" OR _NORM STREQUAL "revised bsd license"
        OR _NORM STREQUAL "new bsd license")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/BSD-3-Clause.html" PARENT_SCOPE)
        return()
    endif()

    if(_NORM STREQUAL "bsd-2-clause" OR _NORM STREQUAL "bsd 2-clause" OR _NORM STREQUAL "bsd-2"
        OR _NORM STREQUAL "simplified bsd license")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/BSD-2-Clause.html" PARENT_SCOPE)
        return()
    endif()

    # Creative Commons & Open Data
    if(_NORM STREQUAL "cc0" OR _NORM STREQUAL "cc0-1.0" OR _NORM STREQUAL "cc0 1.0"
        OR _NORM STREQUAL "cc0 1.0 universal" OR _NORM STREQUAL "public domain")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/CC0-1.0.html" PARENT_SCOPE)
        return()
    endif()

    if(_NORM STREQUAL "cc-by-4.0" OR _NORM STREQUAL "cc by 4.0"
        OR _NORM STREQUAL "creative commons attribution 4.0"
        OR _NORM STREQUAL "creative commons attribution 4.0 international")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/CC-BY-4.0.html" PARENT_SCOPE)
        return()
    endif()

    if(_NORM STREQUAL "odc-by" OR _NORM STREQUAL "odc-by-1.0"
        OR _NORM STREQUAL "open data commons attribution license")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/ODC-By-1.0.html" PARENT_SCOPE)
        return()
    endif()

    if(_NORM STREQUAL "odbl" OR _NORM STREQUAL "odbl-1.0"
        OR _NORM STREQUAL "open database license")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/ODbL-1.0.html" PARENT_SCOPE)
        return()
    endif()

    # Eclipse Public License
    if(_NORM STREQUAL "epl-2.0" OR _NORM STREQUAL "epl 2.0"
        OR _NORM STREQUAL "eclipse public license 2.0"
        OR _NORM STREQUAL "eclipse public license - v 2.0")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/EPL-2.0.html" PARENT_SCOPE)
        return()
    endif()

    if(_NORM STREQUAL "epl-1.0" OR _NORM STREQUAL "epl 1.0"
        OR _NORM STREQUAL "eclipse public license 1.0"
        OR _NORM STREQUAL "eclipse public license - v 1.0")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/EPL-1.0.html" PARENT_SCOPE)
        return()
    endif()

    # GNU Licenses
    if(_NORM STREQUAL "gpl-3.0" OR _NORM STREQUAL "gpl-3.0-only" OR _NORM STREQUAL "gpl 3.0"
        OR _NORM STREQUAL "gnu general public license v3.0")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/GPL-3.0-only.html" PARENT_SCOPE)
        return()
    endif()

    if(_NORM STREQUAL "lgpl-3.0" OR _NORM STREQUAL "lgpl-3.0-only" OR _NORM STREQUAL "lgpl 3.0"
        OR _NORM STREQUAL "gnu lesser general public license v3.0")
        set(${OUTPUT_VAR} "https://spdx.org/licenses/LGPL-3.0-only.html" PARENT_SCOPE)
        return()
    endif()

    # If already an SPDX URL
    if(_LIC_CLEAN MATCHES "^https?://spdx\\.org/licenses/")
        if(_LIC_CLEAN MATCHES "^http://")
            string(SUBSTRING "${_LIC_CLEAN}" 7 -1 _REST)
            set(${OUTPUT_VAR} "https://${_REST}" PARENT_SCOPE)
        else()
            set(${OUTPUT_VAR} "${_LIC_CLEAN}" PARENT_SCOPE)
        endif()
        return()
    endif()

    # If starts with http://, https://, or urn:
    if(_LIC_CLEAN MATCHES "^(https?://|urn:)")
        set(${OUTPUT_VAR} "${_LIC_CLEAN}" PARENT_SCOPE)
        return()
    endif()

    # Never build an IRI from an unidentified string: it would claim a license
    # that may not exist.
    set(${OUTPUT_VAR} "" PARENT_SCOPE)
endfunction()

# Replace directory entries, never truncate a linked record or helper script.
function(_sourcelume_write_file path content)
    string(RANDOM LENGTH 16 _suffix)
    set(_staged "${path}.${_suffix}.tmp")
    if(CMAKE_HOST_UNIX AND NOT "NO_REPLACE" IN_LIST ARGN)
        # Helper scripts can contain credentials. Restrict access before writing
        # any content, including when replacing a private record.
        file(WRITE "${_staged}" "")
        file(CHMOD "${_staged}" PERMISSIONS OWNER_READ OWNER_WRITE)
    endif()
    file(WRITE "${_staged}" "${content}")
    if(CMAKE_VERSION VERSION_GREATER_EQUAL "3.21")
        file(RENAME "${_staged}" "${path}" RESULT _result ${ARGN})
    elseif("NO_REPLACE" IN_LIST ARGN AND CMAKE_HOST_UNIX)
        # CMake 3.19/3.20 lack NO_REPLACE and file(CREATE_LINK) clobbers existing files.
        execute_process(COMMAND ln "${_staged}" "${path}"
            WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}" RESULT_VARIABLE _result)
    elseif("NO_REPLACE" IN_LIST ARGN AND (EXISTS "${path}" OR IS_SYMLINK "${path}"))
        set(_result "Output already exists")
    else()
        file(RENAME "${_staged}" "${path}")
        return()
    endif()
    file(REMOVE "${_staged}")
    if(NOT _result STREQUAL "0")
        message(FATAL_ERROR "[Sourcelume] Cannot write ${path}: ${_result}")
    endif()
endfunction()

# Resolve once so file(), if(EXISTS) and curl all use the same record, even
# when cmake -S is invoked from outside the project.
function(_sourcelume_record_path variable base)
    set(path "${${variable}}")
    if("${path}" STREQUAL "")
        set(${variable} "${CMAKE_CURRENT_BINARY_DIR}/sourcelume/provenance-record.json" PARENT_SCOPE)
        return()
    endif()
    if(NOT IS_ABSOLUTE "${path}")
        set(${variable} "${base}/${path}" PARENT_SCOPE)
    endif()
endfunction()

# -----------------------------------------------------------------------------
# Core Function: Generate Sourcelume Provenance Record JSON
# -----------------------------------------------------------------------------
function(sourcelume_generate)
    set(options FAIL_ON_ERROR DRY_RUN)
    set(oneValueArgs
        TARGET_NAME
        PROJECT_NAME
        OUTPUT_FILE
        RECORD_ID
        DATASET_IDENTIFIER
        DATASET_NAME
        VERSION
        LICENSE
        LICENSE_CATEGORY
        LICENSE_NOTE
        LICENSE_SCOPE
        ORIGIN
        CREATOR_NAME
        CREATOR_TYPE
        CREATOR_ROLE
        CUSTODY_AGENT
        CUSTODY_ACTION
        CREATED
        ADDED
        CONTENT_CREATED
    )
    cmake_parse_arguments(PARSE_ARGV 0 SL "${options}" "${oneValueArgs}" "")

    # Resolve Project / Target name
    if(NOT SL_PROJECT_NAME)
        if(CMAKE_PROJECT_NAME)
            set(SL_PROJECT_NAME "${CMAKE_PROJECT_NAME}")
        elseif(PROJECT_NAME)
            set(SL_PROJECT_NAME "${PROJECT_NAME}")
        else()
            set(SL_PROJECT_NAME "unknown-cmake-project")
        endif()
    endif()

    # Resolve Version
    if(NOT SL_VERSION)
        if(PROJECT_VERSION)
            set(SL_VERSION "${PROJECT_VERSION}")
        elseif(CMAKE_PROJECT_VERSION)
            set(SL_VERSION "${CMAKE_PROJECT_VERSION}")
        else()
            set(SL_VERSION "0.0.1")
        endif()
    endif()

    _sourcelume_record_path(SL_OUTPUT_FILE "${CMAKE_CURRENT_SOURCE_DIR}")
    if(IS_SYMLINK "${SL_OUTPUT_FILE}" OR IS_DIRECTORY "${SL_OUTPUT_FILE}")
        message(FATAL_ERROR "[Sourcelume] Expected a regular output file at ${SL_OUTPUT_FILE}")
    endif()
    set(_no_replace NO_REPLACE)
    # This script also runs as a prerequisite of validate and publish.
    # Only an explicit CMake variable may authorize replacement.
    if(SOURCELUME_OVERWRITE)
        set(_no_replace "")
    endif()

    # Record ID
    if(NOT SL_RECORD_ID)
        set(SL_RECORD_ID "urn:sourcelume:cmake:${SL_PROJECT_NAME}:${SL_VERSION}")
    endif()

    # Dataset Identifier
    if(NOT SL_DATASET_IDENTIFIER)
        set(SL_DATASET_IDENTIFIER "sourcelume://cmake/${SL_PROJECT_NAME}")
    endif()

    # Dataset Name
    if(NOT SL_DATASET_NAME)
        if(PROJECT_DESCRIPTION AND NOT PROJECT_DESCRIPTION STREQUAL "")
            set(SL_DATASET_NAME "${PROJECT_DESCRIPTION}")
        else()
            set(SL_DATASET_NAME "${SL_PROJECT_NAME}")
        endif()
    endif()

    # License
    _sourcelume_to_spdx_iri("${SL_LICENSE}" SL_RESOLVED_LICENSE)
    if(NOT SL_RESOLVED_LICENSE)
        message(WARNING "[Sourcelume] No license found. Set LICENSE to a known license name "
            "or a license URL before validation.")
    elseif(NOT SL_LICENSE_CATEGORY AND SL_RESOLVED_LICENSE MATCHES
        "^https://spdx\\.org/licenses/(Apache-2\\.0|MIT|BSD-3-Clause|BSD-2-Clause|CC0-1\\.0|CC-BY-4\\.0|ODC-By-1\\.0|ODbL-1\\.0|EPL-2\\.0|EPL-1\\.0|GPL-3\\.0-only|LGPL-3\\.0-only)\\.html$")
        set(SL_LICENSE_CATEGORY "open-source")
    endif()

    # Timestamps (ISO-8601 UTC)
    # Replay the previous build time only for a byte-for-byte comparison.
    if(_no_replace AND NOT SL_CREATED AND EXISTS "${SL_OUTPUT_FILE}")
        file(READ "${SL_OUTPUT_FILE}" _PREVIOUS)
        string(JSON _CREATED ERROR_VARIABLE _ERR GET "${_PREVIOUS}" created)
        if(NOT _ERR AND _CREATED MATCHES "^[0-9]+-[0-9]+-[0-9]+T[0-9]+:[0-9]+:[0-9]+Z$")
            set(SL_CREATED "${_CREATED}")
        endif()
    endif()
    if(NOT SL_CREATED)
        string(TIMESTAMP SL_CREATED "%Y-%m-%dT%H:%M:%SZ" UTC)
    endif()
    if(NOT SL_ADDED)
        set(SL_ADDED "${SL_CREATED}")
    endif()
    if(NOT SL_CONTENT_CREATED)
        set(SL_CONTENT_CREATED "${SL_CREATED}")
    endif()

    # Origin
    if(NOT SL_ORIGIN)
        if(PROJECT_HOMEPAGE_URL AND NOT PROJECT_HOMEPAGE_URL STREQUAL "")
            set(SL_ORIGIN "${PROJECT_HOMEPAGE_URL}")
        else()
            # Try git remote url if available
            find_package(Git QUIET)
            if(Git_FOUND AND CMAKE_CURRENT_SOURCE_DIR)
                execute_process(
                    COMMAND "${GIT_EXECUTABLE}" config --get remote.origin.url
                    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}"
                    OUTPUT_VARIABLE _GIT_ORIGIN
                    OUTPUT_STRIP_TRAILING_WHITESPACE
                    ERROR_QUIET
                )
                if(_GIT_ORIGIN AND NOT _GIT_ORIGIN STREQUAL "")
                    set(SL_ORIGIN "${_GIT_ORIGIN}")
                endif()
            endif()
        endif()
        if(NOT SL_ORIGIN)
            set(SL_ORIGIN "https://sourcelume.apache.org/cmake/${SL_PROJECT_NAME}")
        endif()
    endif()

    # Creator
    if(NOT SL_CREATOR_NAME)
        # "Humanity" is the placeholder include(CPack) sets, not a real vendor.
        if(CPACK_PACKAGE_VENDOR AND NOT CPACK_PACKAGE_VENDOR STREQUAL "Humanity")
            set(SL_CREATOR_NAME "${CPACK_PACKAGE_VENDOR}")
            set(SL_CREATOR_TYPE "schema:Organization")
        elseif(CPACK_PACKAGE_CONTACT AND NOT CPACK_PACKAGE_CONTACT STREQUAL "")
            set(SL_CREATOR_NAME "${CPACK_PACKAGE_CONTACT}")
            set(SL_CREATOR_TYPE "schema:Person")
        else()
            message(WARNING "[Sourcelume] No creator found. Set CREATOR_NAME before validation.")
        endif()
    endif()
    if(NOT SL_CREATOR_TYPE)
        set(SL_CREATOR_TYPE "schema:Organization")
    endif()
    if(NOT SL_CREATOR_ROLE)
        set(SL_CREATOR_ROLE "originator")
    endif()

    # Custody Chain
    if(NOT SL_CUSTODY_AGENT)
        set(SL_CUSTODY_AGENT "https://sourcelume.apache.org/agents/cmake-module")
    endif()
    if(NOT SL_CUSTODY_ACTION)
        set(SL_CUSTODY_ACTION "cmake_build_and_provenance_generation")
    endif()

    # Escape JSON strings
    _sourcelume_escape_json("${SL_RECORD_ID}" ESC_ID)
    _sourcelume_escape_json("${SL_DATASET_IDENTIFIER}" ESC_IDENTIFIER)
    _sourcelume_escape_json("${SL_DATASET_NAME}" ESC_NAME)
    _sourcelume_escape_json("${SL_VERSION}" ESC_VERSION)
    _sourcelume_escape_json("${SL_RESOLVED_LICENSE}" ESC_LICENSE)
    _sourcelume_escape_json("${SL_LICENSE_CATEGORY}" ESC_LICENSE_CAT)
    _sourcelume_escape_json("${SL_CREATOR_TYPE}" ESC_CREATOR_TYPE)
    _sourcelume_escape_json("${SL_CREATOR_NAME}" ESC_CREATOR_NAME)
    _sourcelume_escape_json("${SL_CREATOR_ROLE}" ESC_CREATOR_ROLE)
    _sourcelume_escape_json("${SL_CREATED}" ESC_CREATED)
    _sourcelume_escape_json("${SL_ADDED}" ESC_ADDED)
    _sourcelume_escape_json("${SL_CONTENT_CREATED}" ESC_CONTENT_CREATED)
    _sourcelume_escape_json("${SL_ORIGIN}" ESC_ORIGIN)
    _sourcelume_escape_json("${SL_CUSTODY_AGENT}" ESC_CUSTODY_AGENT)
    _sourcelume_escape_json("${SL_CUSTODY_ACTION}" ESC_CUSTODY_ACTION)

    # Build JSON Record
    set(RECORD_JSON "{\n")
    string(APPEND RECORD_JSON "  \"@context\": \"https://sourcelume.apache.org/context/0.0.1/sourcelume.jsonld\",\n")
    string(APPEND RECORD_JSON "  \"id\": \"${ESC_ID}\",\n")
    string(APPEND RECORD_JSON "  \"type\": \"ProvenanceRecord\",\n")
    string(APPEND RECORD_JSON "  \"identifier\": \"${ESC_IDENTIFIER}\",\n")
    string(APPEND RECORD_JSON "  \"name\": \"${ESC_NAME}\",\n")
    string(APPEND RECORD_JSON "  \"version\": \"${ESC_VERSION}\"")
    if(SL_RESOLVED_LICENSE)
        string(APPEND RECORD_JSON ",\n  \"license\": \"${ESC_LICENSE}\"")
    endif()
    if(SL_LICENSE_CATEGORY)
        string(APPEND RECORD_JSON ",\n  \"licenseCategory\": \"${ESC_LICENSE_CAT}\"")
    endif()

    if(SL_LICENSE_NOTE)
        _sourcelume_escape_json("${SL_LICENSE_NOTE}" ESC_LICENSE_NOTE)
        string(APPEND RECORD_JSON ",\n  \"licenseNote\": \"${ESC_LICENSE_NOTE}\"")
    endif()

    if(SL_LICENSE_SCOPE)
        _sourcelume_escape_json("${SL_LICENSE_SCOPE}" ESC_LICENSE_SCOPE)
        string(APPEND RECORD_JSON ",\n  \"licenseScope\": \"${ESC_LICENSE_SCOPE}\"")
    endif()

    if(SL_CREATOR_NAME)
        string(APPEND RECORD_JSON ",\n  \"creator\": [\n")
        string(APPEND RECORD_JSON "    {\n")
        string(APPEND RECORD_JSON "      \"type\": \"${ESC_CREATOR_TYPE}\",\n")
        string(APPEND RECORD_JSON "      \"name\": \"${ESC_CREATOR_NAME}\",\n")
        string(APPEND RECORD_JSON "      \"role\": \"${ESC_CREATOR_ROLE}\"\n")
        string(APPEND RECORD_JSON "    }\n")
        string(APPEND RECORD_JSON "  ]")
    endif()
    string(APPEND RECORD_JSON ",\n  \"created\": \"${ESC_CREATED}\",\n")
    string(APPEND RECORD_JSON "  \"added\": \"${ESC_ADDED}\",\n")
    string(APPEND RECORD_JSON "  \"contentCreated\": \"${ESC_CONTENT_CREATED}\",\n")
    string(APPEND RECORD_JSON "  \"origin\": \"${ESC_ORIGIN}\",\n")
    string(APPEND RECORD_JSON "  \"custodyChain\": [\n")
    string(APPEND RECORD_JSON "    {\n")
    string(APPEND RECORD_JSON "      \"agent\": \"${ESC_CUSTODY_AGENT}\",\n")
    string(APPEND RECORD_JSON "      \"action\": \"${ESC_CUSTODY_ACTION}\",\n")
    string(APPEND RECORD_JSON "      \"startTime\": \"${ESC_ADDED}\"\n")
    string(APPEND RECORD_JSON "    }\n")
    string(APPEND RECORD_JSON "  ]\n")
    string(APPEND RECORD_JSON "}\n")

    if(_no_replace AND EXISTS "${SL_OUTPUT_FILE}")
        # file(READ) normalizes line endings. Hash the on-disk bytes directly.
        file(SHA256 "${SL_OUTPUT_FILE}" _ACTUAL)
        string(SHA256 _EXPECTED "${RECORD_JSON}")
        if(_ACTUAL STREQUAL _EXPECTED)
            message(STATUS "[Sourcelume] Record unchanged: ${SL_OUTPUT_FILE}")
            return()
        endif()
        message(FATAL_ERROR "[Sourcelume] ${SL_OUTPUT_FILE} already exists. "
            "Use RECORD_FILE to validate or publish it, or rerun the generation script with -DSOURCELUME_OVERWRITE=ON to replace it.")
    endif()

    _sourcelume_write_file("${SL_OUTPUT_FILE}" "${RECORD_JSON}" ${_no_replace})

    message(STATUS "[Sourcelume] Generated Provenance Record: ${SL_RECORD_ID}")
    message(STATUS "[Sourcelume] Record file written to: ${SL_OUTPUT_FILE}")
endfunction()

# -----------------------------------------------------------------------------
# Core Function: Validate Provenance Record against Sourcelume Registry
# -----------------------------------------------------------------------------
function(sourcelume_validate)
    set(options DRY_RUN)
    set(oneValueArgs
        REGISTRY_URL
        USERNAME
        PASSWORD
        TOKEN
        RECORD_FILE
        FAIL_ON_ERROR
    )
    cmake_parse_arguments(PARSE_ARGV 0 SL "${options}" "${oneValueArgs}" "")

    # Resolve Registry URL
    if(NOT SL_REGISTRY_URL)
        if(DEFINED ENV{SOURCELUME_REGISTRY_URL})
            set(SL_REGISTRY_URL "$ENV{SOURCELUME_REGISTRY_URL}")
        else()
            set(SL_REGISTRY_URL "http://localhost:8082")
        endif()
    endif()
    string(REGEX REPLACE "/+$" "" SL_REGISTRY_URL "${SL_REGISTRY_URL}")

    _sourcelume_record_path(SL_RECORD_FILE "${CMAKE_CURRENT_SOURCE_DIR}")
    if(NOT EXISTS "${SL_RECORD_FILE}")
        message(FATAL_ERROR "[Sourcelume] Provenance Record file not found: ${SL_RECORD_FILE}. Run 'sourcelume_generate' first.")
    endif()
    if(IS_DIRECTORY "${SL_RECORD_FILE}")
        message(FATAL_ERROR "[Sourcelume] Provenance Record path is not a file: ${SL_RECORD_FILE}")
    endif()

    # Resolve Auth
    if(NOT SL_TOKEN AND DEFINED ENV{SOURCELUME_REGISTRY_TOKEN})
        set(SL_TOKEN "$ENV{SOURCELUME_REGISTRY_TOKEN}")
    endif()
    if(NOT SL_USERNAME AND DEFINED ENV{SOURCELUME_REGISTRY_USERNAME})
        set(SL_USERNAME "$ENV{SOURCELUME_REGISTRY_USERNAME}")
    endif()
    if(NOT SL_PASSWORD AND DEFINED ENV{SOURCELUME_REGISTRY_PASSWORD})
        set(SL_PASSWORD "$ENV{SOURCELUME_REGISTRY_PASSWORD}")
    endif()

    if(SL_DRY_RUN OR SOURCELUME_DRY_RUN OR "$ENV{SOURCELUME_DRY_RUN}")
        message(STATUS "[Sourcelume] [DRY-RUN] Simulating validation with registry: ${SL_REGISTRY_URL}/records/validate")
        file(READ "${SL_RECORD_FILE}" _RECORD_CONTENT)
        message(STATUS "[Sourcelume] [DRY-RUN] Record content:\n${_RECORD_CONTENT}")
        return()
    endif()

    message(STATUS "[Sourcelume] Validating Provenance Record against registry: ${SL_REGISTRY_URL}/records/validate")

    # Build curl arguments
    find_program(CURL_EXECUTABLE curl)
    if(NOT CURL_EXECUTABLE)
        message(FATAL_ERROR "[Sourcelume] 'curl' command is required for registry communication.")
    endif()

    set(CURL_CMD "${CURL_EXECUTABLE}" -s -S -w "\n%{http_code}" -X POST "${SL_REGISTRY_URL}/records/validate"
        -H "Content-Type: application/json"
        -H "Accept: application/json"
        --data-binary "@${SL_RECORD_FILE}"
    )

    if(SL_TOKEN AND NOT SL_TOKEN STREQUAL "")
        list(APPEND CURL_CMD -H "Authorization: Bearer ${SL_TOKEN}")
    elseif(SL_USERNAME AND NOT SL_USERNAME STREQUAL "")
        list(APPEND CURL_CMD -u "${SL_USERNAME}:${SL_PASSWORD}")
    endif()

    execute_process(
        COMMAND ${CURL_CMD}
        OUTPUT_VARIABLE _RESP_RAW
        ERROR_VARIABLE _CURL_ERR
        RESULT_VARIABLE _CURL_RES
    )

    if(NOT _CURL_RES EQUAL 0)
        set(_ERR_MSG "[Sourcelume] Failed to connect to registry at ${SL_REGISTRY_URL}: ${_CURL_ERR}")
        if(SL_FAIL_ON_ERROR OR NOT DEFINED SL_FAIL_ON_ERROR)
            message(FATAL_ERROR "${_ERR_MSG}")
        else()
            message(WARNING "${_ERR_MSG}")
            return()
        endif()
    endif()

    # Split response body and status code
    string(REGEX MATCH "([0-9]+)$" _HTTP_CODE "${_RESP_RAW}")
    string(REGEX REPLACE "\n?[0-9]+$" "" _RESP_BODY "${_RESP_RAW}")

    _sourcelume_verdict("${_RESP_BODY}" conforms BOOLEAN _CONFORMS)
    if(_HTTP_CODE EQUAL 200 AND _CONFORMS)
        message(STATUS "[Sourcelume] Validation succeeded (HTTP ${_HTTP_CODE}): ${_RESP_BODY}")
    else()
        set(_ERR_MSG "[Sourcelume] Validation failed with HTTP ${_HTTP_CODE}. ")
        if(_HTTP_CODE GREATER_EQUAL 200 AND _HTTP_CODE LESS 300)
            string(APPEND _ERR_MSG "Expected HTTP 200 with conforms=true. ")
        endif()
        string(APPEND _ERR_MSG "${_RESP_BODY}")
        if(SL_FAIL_ON_ERROR OR NOT DEFINED SL_FAIL_ON_ERROR)
            message(FATAL_ERROR "${_ERR_MSG}")
        else()
            message(WARNING "${_ERR_MSG}")
        endif()
    endif()
endfunction()

# -----------------------------------------------------------------------------
# Core Function: Publish Provenance Record to Sourcelume Registry
# -----------------------------------------------------------------------------
function(sourcelume_publish)
    set(options DRY_RUN ALLOW_CONFLICT)
    set(oneValueArgs
        REGISTRY_URL
        USERNAME
        PASSWORD
        TOKEN
        RECORD_FILE
        FAIL_ON_ERROR
    )
    cmake_parse_arguments(PARSE_ARGV 0 SL "${options}" "${oneValueArgs}" "")

    # Resolve Registry URL
    if(NOT SL_REGISTRY_URL)
        if(DEFINED ENV{SOURCELUME_REGISTRY_URL})
            set(SL_REGISTRY_URL "$ENV{SOURCELUME_REGISTRY_URL}")
        else()
            set(SL_REGISTRY_URL "http://localhost:8082")
        endif()
    endif()
    string(REGEX REPLACE "/+$" "" SL_REGISTRY_URL "${SL_REGISTRY_URL}")

    _sourcelume_record_path(SL_RECORD_FILE "${CMAKE_CURRENT_SOURCE_DIR}")
    if(NOT EXISTS "${SL_RECORD_FILE}")
        message(FATAL_ERROR "[Sourcelume] Provenance Record file not found: ${SL_RECORD_FILE}. Run 'sourcelume_generate' first.")
    endif()
    if(IS_DIRECTORY "${SL_RECORD_FILE}")
        message(FATAL_ERROR "[Sourcelume] Provenance Record path is not a file: ${SL_RECORD_FILE}")
    endif()

    # Resolve Auth
    if(NOT SL_TOKEN AND DEFINED ENV{SOURCELUME_REGISTRY_TOKEN})
        set(SL_TOKEN "$ENV{SOURCELUME_REGISTRY_TOKEN}")
    endif()
    if(NOT SL_USERNAME AND DEFINED ENV{SOURCELUME_REGISTRY_USERNAME})
        set(SL_USERNAME "$ENV{SOURCELUME_REGISTRY_USERNAME}")
    endif()
    if(NOT SL_PASSWORD AND DEFINED ENV{SOURCELUME_REGISTRY_PASSWORD})
        set(SL_PASSWORD "$ENV{SOURCELUME_REGISTRY_PASSWORD}")
    endif()

    if(SL_DRY_RUN OR SOURCELUME_DRY_RUN OR "$ENV{SOURCELUME_DRY_RUN}")
        message(STATUS "[Sourcelume] [DRY-RUN] Simulating publish to Sourcelume Registry: ${SL_REGISTRY_URL}/records")
        file(READ "${SL_RECORD_FILE}" _RECORD_CONTENT)
        message(STATUS "[Sourcelume] [DRY-RUN] Record to submit:\n${_RECORD_CONTENT}")
        return()
    endif()

    message(STATUS "[Sourcelume] Submitting Provenance Record to registry: ${SL_REGISTRY_URL}/records")

    find_program(CURL_EXECUTABLE curl)
    if(NOT CURL_EXECUTABLE)
        message(FATAL_ERROR "[Sourcelume] 'curl' command is required for registry communication.")
    endif()

    set(CURL_CMD "${CURL_EXECUTABLE}" -s -S -w "\n%{http_code}" -X POST "${SL_REGISTRY_URL}/records"
        -H "Content-Type: application/json"
        -H "Accept: application/json"
        --data-binary "@${SL_RECORD_FILE}"
    )

    if(SL_TOKEN AND NOT SL_TOKEN STREQUAL "")
        list(APPEND CURL_CMD -H "Authorization: Bearer ${SL_TOKEN}")
    elseif(SL_USERNAME AND NOT SL_USERNAME STREQUAL "")
        list(APPEND CURL_CMD -u "${SL_USERNAME}:${SL_PASSWORD}")
    endif()

    execute_process(
        COMMAND ${CURL_CMD}
        OUTPUT_VARIABLE _RESP_RAW
        ERROR_VARIABLE _CURL_ERR
        RESULT_VARIABLE _CURL_RES
    )

    if(NOT _CURL_RES EQUAL 0)
        set(_ERR_MSG "[Sourcelume] Failed to connect to registry at ${SL_REGISTRY_URL}: ${_CURL_ERR}")
        if(SL_FAIL_ON_ERROR OR NOT DEFINED SL_FAIL_ON_ERROR)
            message(FATAL_ERROR "${_ERR_MSG}")
        else()
            message(WARNING "${_ERR_MSG}")
            return()
        endif()
    endif()

    # Split response body and status code
    string(REGEX MATCH "([0-9]+)$" _HTTP_CODE "${_RESP_RAW}")
    string(REGEX REPLACE "\n?[0-9]+$" "" _RESP_BODY "${_RESP_RAW}")

    # The registry stores an invalid record as INCOMPLETE and still answers 2xx
    _sourcelume_verdict("${_RESP_BODY}" recordStatus STRING _RECORD_STATUS)
    if(_HTTP_CODE GREATER_EQUAL 200 AND _HTTP_CODE LESS 300 AND _RECORD_STATUS STREQUAL "INCOMPLETE")
        _sourcelume_issue_lines("${_RESP_BODY}" _ISSUE_LINES)
        set(_ERR_MSG "[Sourcelume] The registry stored the record as INCOMPLETE; fix these issues and publish again:${_ISSUE_LINES}")
        if(SL_FAIL_ON_ERROR OR NOT DEFINED SL_FAIL_ON_ERROR)
            message(FATAL_ERROR "${_ERR_MSG}")
        else()
            message(WARNING "${_ERR_MSG}")
        endif()
    elseif((_HTTP_CODE EQUAL 200 OR _HTTP_CODE EQUAL 201) AND _RECORD_STATUS STREQUAL "VALIDATED")
        message(STATUS "[Sourcelume] Successfully published record to Sourcelume Registry! Status: ${_HTTP_CODE}")
        message(STATUS "[Sourcelume] Registry response: ${_RESP_BODY}")
    elseif(_HTTP_CODE EQUAL 409)
        string(JSON _REASON ERROR_VARIABLE _JSON_ERR GET "${_RESP_BODY}" "reason")
        if(_JSON_ERR)
            set(_REASON "${_RESP_BODY}")
        endif()
        if(SL_ALLOW_CONFLICT OR SOURCELUME_ALLOW_CONFLICT OR "$ENV{SOURCELUME_ALLOW_CONFLICT}")
            message(WARNING "[Sourcelume] The registry refused the record (HTTP 409): ${_REASON}. Continuing as requested.")
        else()
            set(_ERR_MSG "[Sourcelume] The registry refused the record (HTTP 409): ${_REASON}")
            if(SL_FAIL_ON_ERROR OR NOT DEFINED SL_FAIL_ON_ERROR)
                message(FATAL_ERROR "${_ERR_MSG}")
            else()
                message(WARNING "${_ERR_MSG}")
            endif()
        endif()
    else()
        set(_ERR_MSG "[Sourcelume] Publish failed with HTTP ${_HTTP_CODE}. ")
        if(_HTTP_CODE GREATER_EQUAL 200 AND _HTTP_CODE LESS 300)
            string(APPEND _ERR_MSG "Expected HTTP 200 or 201 with recordStatus=VALIDATED. ")
        endif()
        string(APPEND _ERR_MSG "${_RESP_BODY}")
        if(SL_FAIL_ON_ERROR OR NOT DEFINED SL_FAIL_ON_ERROR)
            message(FATAL_ERROR "${_ERR_MSG}")
        else()
            message(WARNING "${_ERR_MSG}")
        endif()
    endif()
endfunction()

# -----------------------------------------------------------------------------
# Target Setup Function: sourcelume_enable / sourcelume_add_targets
# -----------------------------------------------------------------------------
function(sourcelume_enable)
    set(options)
    set(oneValueArgs
        DRY_RUN
        FAIL_ON_ERROR
        ALLOW_CONFLICT
        TARGET_NAME
        PROJECT_NAME
        OUTPUT_FILE
        RECORD_ID
        DATASET_IDENTIFIER
        DATASET_NAME
        VERSION
        LICENSE
        LICENSE_CATEGORY
        LICENSE_NOTE
        LICENSE_SCOPE
        ORIGIN
        CREATOR_NAME
        CREATOR_TYPE
        CREATOR_ROLE
        CUSTODY_AGENT
        CUSTODY_ACTION
        REGISTRY_URL
        USERNAME
        PASSWORD
        TOKEN
    )
    cmake_parse_arguments(PARSE_ARGV 0 SL "${options}" "${oneValueArgs}" "")

    # The generated scripts would keep these on disk. The values are not echoed.
    foreach(_secret PASSWORD TOKEN)
        if(NOT "${SL_${_secret}}" STREQUAL "")
            message(FATAL_ERROR "[Sourcelume] sourcelume_enable() does not accept ${_secret}: "
                "it would be written to the build directory. Set the environment variable "
                "SOURCELUME_REGISTRY_${_secret} when running the target.")
        endif()
    endforeach()

    # DRY_RUN, FAIL_ON_ERROR and ALLOW_CONFLICT take TRUE|FALSE; a bare keyword
    # means TRUE, an empty value means not set (PARSE_ARGV keeps "" as a value).
    # The generated scripts run under cmake -P, so the choices are written into
    # them here.
    foreach(_flag DRY_RUN FAIL_ON_ERROR ALLOW_CONFLICT)
        if("${_flag}" IN_LIST SL_KEYWORDS_MISSING_VALUES)
            set(SL_${_flag} TRUE)
        endif()
    endforeach()
    set(_SL_RUN_ARGS "")
    if(SL_DRY_RUN)
        string(APPEND _SL_RUN_ARGS "\n    DRY_RUN")
    endif()
    _sourcelume_append_arg(_SL_RUN_ARGS FAIL_ON_ERROR "${SL_FAIL_ON_ERROR}")
    set(_SL_PUBLISH_ARGS "${_SL_RUN_ARGS}")
    if(SL_ALLOW_CONFLICT)
        string(APPEND _SL_PUBLISH_ARGS "\n    ALLOW_CONFLICT")
    endif()

    # Capture project context defaults at configuration time
    if(NOT SL_PROJECT_NAME)
        if(PROJECT_NAME)
            set(SL_PROJECT_NAME "${PROJECT_NAME}")
        elseif(CMAKE_PROJECT_NAME)
            set(SL_PROJECT_NAME "${CMAKE_PROJECT_NAME}")
        endif()
    endif()
    if(NOT SL_VERSION)
        if(PROJECT_VERSION)
            set(SL_VERSION "${PROJECT_VERSION}")
        elseif(CMAKE_PROJECT_VERSION)
            set(SL_VERSION "${CMAKE_PROJECT_VERSION}")
        endif()
    endif()
    if(NOT SL_ORIGIN)
        if(PROJECT_HOMEPAGE_URL)
            set(SL_ORIGIN "${PROJECT_HOMEPAGE_URL}")
        endif()
    endif()
    if(NOT SL_DATASET_NAME)
        if(PROJECT_DESCRIPTION)
            set(SL_DATASET_NAME "${PROJECT_DESCRIPTION}")
        elseif(SL_PROJECT_NAME)
            set(SL_DATASET_NAME "${SL_PROJECT_NAME}")
        endif()
    endif()

    _sourcelume_record_path(SL_OUTPUT_FILE "${CMAKE_CURRENT_BINARY_DIR}")

    set(MODULE_FILE "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/Sourcelume.cmake")
    if(NOT EXISTS "${MODULE_FILE}")
        set(MODULE_FILE "${CMAKE_CURRENT_LIST_FILE}")
    endif()

    # Generate helper script
    set(GEN_SCRIPT "${CMAKE_CURRENT_BINARY_DIR}/sourcelume/run_generate.cmake")
    set(VAL_SCRIPT "${CMAKE_CURRENT_BINARY_DIR}/sourcelume/run_validate.cmake")
    set(PUB_SCRIPT "${CMAKE_CURRENT_BINARY_DIR}/sourcelume/run_publish.cmake")

    file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/sourcelume")
    get_filename_component(_record "${SL_OUTPUT_FILE}" REALPATH BASE_DIR "${CMAKE_CURRENT_BINARY_DIR}")
    foreach(_script IN ITEMS "${GEN_SCRIPT}" "${VAL_SCRIPT}" "${PUB_SCRIPT}")
        get_filename_component(_helper "${_script}" REALPATH)
        if(_record STREQUAL _helper)
            message(FATAL_ERROR "[Sourcelume] OUTPUT_FILE conflicts with helper script ${_script}")
        endif()
    endforeach()

    _sourcelume_quote_cmake("${MODULE_FILE}" _Q_MODULE_FILE)
    _sourcelume_quote_cmake("${SL_OUTPUT_FILE}" _Q_OUTPUT_FILE)

    set(_SL_GEN_ARGS "")
    _sourcelume_append_arg(_SL_GEN_ARGS PROJECT_NAME "${SL_PROJECT_NAME}")
    _sourcelume_append_arg(_SL_GEN_ARGS OUTPUT_FILE "${SL_OUTPUT_FILE}")
    _sourcelume_append_arg(_SL_GEN_ARGS RECORD_ID "${SL_RECORD_ID}")
    _sourcelume_append_arg(_SL_GEN_ARGS DATASET_IDENTIFIER "${SL_DATASET_IDENTIFIER}")
    _sourcelume_append_arg(_SL_GEN_ARGS DATASET_NAME "${SL_DATASET_NAME}")
    _sourcelume_append_arg(_SL_GEN_ARGS VERSION "${SL_VERSION}")
    _sourcelume_append_arg(_SL_GEN_ARGS LICENSE "${SL_LICENSE}")
    _sourcelume_append_arg(_SL_GEN_ARGS LICENSE_CATEGORY "${SL_LICENSE_CATEGORY}")
    _sourcelume_append_arg(_SL_GEN_ARGS LICENSE_NOTE "${SL_LICENSE_NOTE}")
    _sourcelume_append_arg(_SL_GEN_ARGS LICENSE_SCOPE "${SL_LICENSE_SCOPE}")
    _sourcelume_append_arg(_SL_GEN_ARGS ORIGIN "${SL_ORIGIN}")
    _sourcelume_append_arg(_SL_GEN_ARGS CREATOR_NAME "${SL_CREATOR_NAME}")
    _sourcelume_append_arg(_SL_GEN_ARGS CREATOR_TYPE "${SL_CREATOR_TYPE}")
    _sourcelume_append_arg(_SL_GEN_ARGS CREATOR_ROLE "${SL_CREATOR_ROLE}")
    _sourcelume_append_arg(_SL_GEN_ARGS CUSTODY_AGENT "${SL_CUSTODY_AGENT}")
    _sourcelume_append_arg(_SL_GEN_ARGS CUSTODY_ACTION "${SL_CUSTODY_ACTION}")

    set(_SL_AUTH_ARGS "")
    _sourcelume_append_arg(_SL_AUTH_ARGS REGISTRY_URL "${SL_REGISTRY_URL}")
    _sourcelume_append_arg(_SL_AUTH_ARGS USERNAME "${SL_USERNAME}")

    # Generate Script
    _sourcelume_write_file("${GEN_SCRIPT}" "
include(${_Q_MODULE_FILE})
sourcelume_generate(${_SL_GEN_ARGS}
)
")

    # Validate Script
    _sourcelume_write_file("${VAL_SCRIPT}" "
include(${_Q_MODULE_FILE})
sourcelume_validate(${_SL_AUTH_ARGS}
    RECORD_FILE ${_Q_OUTPUT_FILE}${_SL_RUN_ARGS}
)
")

    # Publish Script
    _sourcelume_write_file("${PUB_SCRIPT}" "
include(${_Q_MODULE_FILE})
sourcelume_publish(${_SL_AUTH_ARGS}
    RECORD_FILE ${_Q_OUTPUT_FILE}${_SL_PUBLISH_ARGS}
)
")

    # Define custom targets
    if(NOT TARGET sourcelume_generate)
        add_custom_target(sourcelume_generate
            COMMAND ${CMAKE_COMMAND} -P "${GEN_SCRIPT}"
            COMMENT "[Sourcelume] Generating Provenance Record JSON..."
            VERBATIM
        )
        add_custom_target(sourcelume-generate DEPENDS sourcelume_generate)
    endif()

    if(NOT TARGET sourcelume_validate)
        add_custom_target(sourcelume_validate
            COMMAND ${CMAKE_COMMAND} -P "${VAL_SCRIPT}"
            DEPENDS sourcelume_generate
            COMMENT "[Sourcelume] Validating Provenance Record with registry..."
            VERBATIM
        )
        add_custom_target(sourcelume-validate DEPENDS sourcelume_validate)
    endif()

    if(NOT TARGET sourcelume_publish)
        add_custom_target(sourcelume_publish
            COMMAND ${CMAKE_COMMAND} -P "${PUB_SCRIPT}"
            DEPENDS sourcelume_generate
            COMMENT "[Sourcelume] Publishing Provenance Record to registry..."
            VERBATIM
        )
        add_custom_target(sourcelume-publish DEPENDS sourcelume_publish)
    endif()
endfunction()

# Alias
macro(sourcelume_add_targets)
    sourcelume_enable(${ARGN})
endmacro()

# -----------------------------------------------------------------------------
# Direct Script Execution Mode (cmake -DSOURCELUME_ACTION=... -P Sourcelume.cmake)
# -----------------------------------------------------------------------------
if(DEFINED SOURCELUME_ACTION)
    set(_script_args)
    if(SOURCELUME_ACTION STREQUAL "generate")
        foreach(_pair IN ITEMS
            "PROJECT_NAME:SOURCELUME_PROJECT_NAME"
            "VERSION:SOURCELUME_VERSION"
            "OUTPUT_FILE:SOURCELUME_OUTPUT_FILE"
            "RECORD_ID:SOURCELUME_RECORD_ID"
            "DATASET_IDENTIFIER:SOURCELUME_DATASET_IDENTIFIER"
            "DATASET_NAME:SOURCELUME_DATASET_NAME"
            "LICENSE:SOURCELUME_LICENSE"
            "LICENSE_CATEGORY:SOURCELUME_LICENSE_CATEGORY"
            "LICENSE_NOTE:SOURCELUME_LICENSE_NOTE"
            "LICENSE_SCOPE:SOURCELUME_LICENSE_SCOPE"
            "ORIGIN:SOURCELUME_ORIGIN"
            "CREATOR_NAME:SOURCELUME_CREATOR_NAME"
            "CREATOR_TYPE:SOURCELUME_CREATOR_TYPE"
            "CREATOR_ROLE:SOURCELUME_CREATOR_ROLE"
            "CUSTODY_AGENT:SOURCELUME_CUSTODY_AGENT"
            "CUSTODY_ACTION:SOURCELUME_CUSTODY_ACTION"
        )
            string(REPLACE ":" ";" _parts "${_pair}")
            list(GET _parts 0 _key)
            list(GET _parts 1 _var)
            if(DEFINED ${_var} AND NOT "${${_var}}" STREQUAL "")
                list(APPEND _script_args "${_key}" "${${_var}}")
            endif()
        endforeach()
        sourcelume_generate(${_script_args})
    elseif(SOURCELUME_ACTION STREQUAL "validate")
        foreach(_pair IN ITEMS
            "REGISTRY_URL:SOURCELUME_REGISTRY_URL"
            "RECORD_FILE:SOURCELUME_RECORD_FILE"
            "USERNAME:SOURCELUME_USERNAME"
            "PASSWORD:SOURCELUME_PASSWORD"
            "TOKEN:SOURCELUME_TOKEN"
            "FAIL_ON_ERROR:SOURCELUME_FAIL_ON_ERROR"
        )
            string(REPLACE ":" ";" _parts "${_pair}")
            list(GET _parts 0 _key)
            list(GET _parts 1 _var)
            if(DEFINED ${_var} AND NOT "${${_var}}" STREQUAL "")
                list(APPEND _script_args "${_key}" "${${_var}}")
            endif()
        endforeach()
        if(SOURCELUME_DRY_RUN)
            list(APPEND _script_args DRY_RUN)
        endif()
        sourcelume_validate(${_script_args})
    elseif(SOURCELUME_ACTION STREQUAL "publish")
        foreach(_pair IN ITEMS
            "REGISTRY_URL:SOURCELUME_REGISTRY_URL"
            "RECORD_FILE:SOURCELUME_RECORD_FILE"
            "USERNAME:SOURCELUME_USERNAME"
            "PASSWORD:SOURCELUME_PASSWORD"
            "TOKEN:SOURCELUME_TOKEN"
            "FAIL_ON_ERROR:SOURCELUME_FAIL_ON_ERROR"
        )
            string(REPLACE ":" ";" _parts "${_pair}")
            list(GET _parts 0 _key)
            list(GET _parts 1 _var)
            if(DEFINED ${_var} AND NOT "${${_var}}" STREQUAL "")
                list(APPEND _script_args "${_key}" "${${_var}}")
            endif()
        endforeach()
        if(SOURCELUME_DRY_RUN)
            list(APPEND _script_args DRY_RUN)
        endif()
        if(SOURCELUME_ALLOW_CONFLICT)
            list(APPEND _script_args ALLOW_CONFLICT)
        endif()
        sourcelume_publish(${_script_args})
    else()
        message(FATAL_ERROR "[Sourcelume] Unknown SOURCELUME_ACTION: '${SOURCELUME_ACTION}'. Expected generate, validate, or publish.")
    endif()
endif()
