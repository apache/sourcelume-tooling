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

set(MODULE_FILE "${CMAKE_CURRENT_LIST_DIR}/../cmake/Sourcelume.cmake")
set(TEST_TMP_DIR "${CMAKE_CURRENT_BINARY_DIR}/tmp_test_script_mode")
set(OUT_FILE "${TEST_TMP_DIR}/script-record.json")

file(REMOVE_RECURSE "${TEST_TMP_DIR}")
file(MAKE_DIRECTORY "${TEST_TMP_DIR}")

# Generation must stop at an existing training record. An explicit replacement
# may change the output, but must leave the other hard link intact.
set(source "${TEST_TMP_DIR}/training.json")
file(WRITE "${source}" "{\"type\":\"TrainingProvenanceRecord\",\"trainingData\":[{}]}\r\n")
file(SHA256 "${source}" original)
file(CREATE_LINK "${source}" "${OUT_FILE}")
execute_process(COMMAND "${CMAKE_COMMAND}" -DSOURCELUME_ACTION=generate
    "-DSOURCELUME_OUTPUT_FILE=${OUT_FILE}" -DSOURCELUME_OVERWRITE=OFF -P "${MODULE_FILE}"
    RESULT_VARIABLE rc ERROR_VARIABLE err)
file(SHA256 "${OUT_FILE}" actual)
if(rc EQUAL 0 OR NOT actual STREQUAL original OR NOT err MATCHES "SOURCELUME_OVERWRITE")
    message(FATAL_ERROR "Expected an output conflict\n${err}")
endif()

execute_process(
    COMMAND ${CMAKE_COMMAND}
        -DSOURCELUME_ACTION=generate
        -DSOURCELUME_OVERWRITE=ON
        -DSOURCELUME_PROJECT_NAME=script-mode-proj
        -DSOURCELUME_VERSION=3.0.0
        -DSOURCELUME_OUTPUT_FILE=${OUT_FILE}
        -DSOURCELUME_LICENSE=MIT
        -DSOURCELUME_LICENSE_SCOPE=code
        -DSOURCELUME_CUSTODY_AGENT=https://example.org/agents/ci
        -DSOURCELUME_CUSTODY_ACTION=ci_script_build
        -P "${MODULE_FILE}"
    RESULT_VARIABLE _RES_GEN
    ERROR_VARIABLE _GEN_ERR
)

if(NOT _RES_GEN EQUAL 0)
    message(FATAL_ERROR "Script mode generation failed with exit code: ${_RES_GEN}")
endif()
if(_GEN_ERR MATCHES "CMP0174")
    message(FATAL_ERROR "Unexpected CMP0174 warning in script mode:\n${_GEN_ERR}")
endif()

if(NOT EXISTS "${OUT_FILE}")
    message(FATAL_ERROR "Output file not found after script mode generation: ${OUT_FILE}")
endif()

file(READ "${OUT_FILE}" _GEN_JSON)
string(JSON REC_LIC GET "${_GEN_JSON}" "license")
if(NOT REC_LIC STREQUAL "https://spdx.org/licenses/MIT.html")
    message(FATAL_ERROR "Expected MIT license IRI, got: ${REC_LIC}")
endif()

string(JSON REC_SCOPE GET "${_GEN_JSON}" "licenseScope")
if(NOT REC_SCOPE STREQUAL "code")
    message(FATAL_ERROR "Expected licenseScope 'code', got: ${REC_SCOPE}")
endif()

string(JSON REC_AGENT GET "${_GEN_JSON}" "custodyChain" 0 "agent")
if(NOT REC_AGENT STREQUAL "https://example.org/agents/ci")
    message(FATAL_ERROR "Expected custody agent 'https://example.org/agents/ci', got: ${REC_AGENT}")
endif()

string(JSON REC_ACTION GET "${_GEN_JSON}" "custodyChain" 0 "action")
if(NOT REC_ACTION STREQUAL "ci_script_build")
    message(FATAL_ERROR "Expected custody action 'ci_script_build', got: ${REC_ACTION}")
endif()

file(SHA256 "${source}" after)
if(NOT after STREQUAL original)
    message(FATAL_ERROR "Generation modified the linked source record")
endif()

# Validate and publish must forward SOURCELUME_FAIL_ON_ERROR=OFF in script mode.
execute_process(
    COMMAND ${CMAKE_COMMAND}
        -DSOURCELUME_ACTION=validate
        -DSOURCELUME_REGISTRY_URL=http://127.0.0.1:1
        -DSOURCELUME_RECORD_FILE=${OUT_FILE}
        -DSOURCELUME_FAIL_ON_ERROR=OFF
        -P "${MODULE_FILE}"
    RESULT_VARIABLE _RES_VAL
    OUTPUT_VARIABLE _VAL_OUT
    ERROR_VARIABLE _VAL_ERR
)
if(NOT _RES_VAL EQUAL 0 OR NOT _VAL_ERR MATCHES "CMake Warning"
    OR NOT _VAL_ERR MATCHES "(Failed to connect to registry|Validation failed with HTTP)")
    message(FATAL_ERROR "Expected validate with FAIL_ON_ERROR=OFF to warn and exit 0 (rc=${_RES_VAL})\n${_VAL_ERR}")
endif()

execute_process(
    COMMAND ${CMAKE_COMMAND}
        -DSOURCELUME_ACTION=publish
        -DSOURCELUME_REGISTRY_URL=http://127.0.0.1:1
        -DSOURCELUME_RECORD_FILE=${OUT_FILE}
        -DSOURCELUME_FAIL_ON_ERROR=OFF
        -P "${MODULE_FILE}"
    RESULT_VARIABLE _RES_PUB
    OUTPUT_VARIABLE _PUB_OUT
    ERROR_VARIABLE _PUB_ERR
)
if(NOT _RES_PUB EQUAL 0 OR NOT _PUB_ERR MATCHES "CMake Warning"
    OR NOT _PUB_ERR MATCHES "(Failed to connect to registry|Publish failed with HTTP)")
    message(FATAL_ERROR "Expected publish with FAIL_ON_ERROR=OFF to warn and exit 0 (rc=${_RES_PUB})\n${_PUB_ERR}")
endif()

file(REMOVE_RECURSE "${TEST_TMP_DIR}")
message(STATUS "Script mode execution assertions passed!")
