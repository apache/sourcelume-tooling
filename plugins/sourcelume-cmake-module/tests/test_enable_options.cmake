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

# Checks that DRY_RUN, FAIL_ON_ERROR and ALLOW_CONFLICT given to
# sourcelume_enable() reach the scripts the build targets run.

set(MODULE_FILE "${CMAKE_CURRENT_LIST_DIR}/../cmake/Sourcelume.cmake")
set(TEST_TMP_DIR "${CMAKE_CURRENT_BINARY_DIR}/tmp_test_enable_options")

file(REMOVE_RECURSE "${TEST_TMP_DIR}")

# Configures a project that calls sourcelume_enable(<args>) and returns the
# generated validate and publish scripts.
function(configure_with name args)
    file(WRITE "${TEST_TMP_DIR}/${name}/CMakeLists.txt"
        "cmake_minimum_required(VERSION 3.19)\n"
        "project(${name} VERSION 1.0.0 LANGUAGES NONE)\n"
        "include(\"${MODULE_FILE}\")\n"
        "sourcelume_enable(${args})\n")
    execute_process(
        COMMAND ${CMAKE_COMMAND} -S "${TEST_TMP_DIR}/${name}" -B "${TEST_TMP_DIR}/${name}/build"
        RESULT_VARIABLE _rc OUTPUT_VARIABLE _out ERROR_VARIABLE _err
    )
    if(NOT _rc EQUAL 0)
        message(FATAL_ERROR "Configuring ${name} failed:\n${_out}\n${_err}")
    endif()
    file(READ "${TEST_TMP_DIR}/${name}/build/sourcelume/run_validate.cmake" _val)
    file(READ "${TEST_TMP_DIR}/${name}/build/sourcelume/run_publish.cmake" _pub)
    set(VAL "${_val}" PARENT_SCOPE)
    set(PUB "${_pub}" PARENT_SCOPE)
endfunction()

function(expect_in text pattern what)
    if(NOT text MATCHES "${pattern}")
        message(FATAL_ERROR "Expected ${what} to match '${pattern}', got:\n${text}")
    endif()
endfunction()

function(expect_not_in text pattern what)
    if(text MATCHES "${pattern}")
        message(FATAL_ERROR "Expected ${what} not to match '${pattern}', got:\n${text}")
    endif()
endfunction()

# 1. No options: nothing extra is passed, so the existing defaults apply.
configure_with(defaults "")
foreach(_kw DRY_RUN FAIL_ON_ERROR ALLOW_CONFLICT)
    expect_not_in("${VAL}" "${_kw}" "run_validate.cmake (defaults)")
    expect_not_in("${PUB}" "${_kw}" "run_publish.cmake (defaults)")
endforeach()

# 2. Documented form with values.
configure_with(values "DRY_RUN TRUE FAIL_ON_ERROR FALSE ALLOW_CONFLICT TRUE")
expect_in("${VAL}" "DRY_RUN" "run_validate.cmake (values)")
expect_in("${VAL}" "FAIL_ON_ERROR \"FALSE\"" "run_validate.cmake (values)")
expect_not_in("${VAL}" "ALLOW_CONFLICT" "run_validate.cmake (values)")
expect_in("${PUB}" "DRY_RUN" "run_publish.cmake (values)")
expect_in("${PUB}" "FAIL_ON_ERROR \"FALSE\"" "run_publish.cmake (values)")
expect_in("${PUB}" "ALLOW_CONFLICT" "run_publish.cmake (values)")

# 3. FALSE values pass nothing for DRY_RUN and ALLOW_CONFLICT.
configure_with(falses "DRY_RUN FALSE ALLOW_CONFLICT FALSE")
expect_not_in("${PUB}" "DRY_RUN" "run_publish.cmake (falses)")
expect_not_in("${PUB}" "ALLOW_CONFLICT" "run_publish.cmake (falses)")

# 4. A bare keyword means TRUE.
configure_with(bare "DRY_RUN ALLOW_CONFLICT")
expect_in("${PUB}" "DRY_RUN" "run_publish.cmake (bare)")
expect_in("${PUB}" "ALLOW_CONFLICT" "run_publish.cmake (bare)")

# 5. An empty value (for example an unset variable) does not turn a flag on.
configure_with(empties "DRY_RUN \"\${NOT_SET_ANYWHERE}\" ALLOW_CONFLICT \"\" FAIL_ON_ERROR \"\"")
expect_not_in("${PUB}" "DRY_RUN" "run_publish.cmake (empties)")
expect_not_in("${PUB}" "ALLOW_CONFLICT" "run_publish.cmake (empties)")
expect_not_in("${PUB}" "FAIL_ON_ERROR" "run_publish.cmake (empties)")
expect_not_in("${VAL}" "FAIL_ON_ERROR" "run_validate.cmake (empties)")

# 6. Both dry-run targets must reuse the original bytes when the clock changes.
set(build "${TEST_TMP_DIR}/values/build")
set(record "${build}/sourcelume/provenance-record.json")
set(ENV{SOURCE_DATE_EPOCH} "1577836800")
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --target sourcelume_generate
    COMMAND_ERROR_IS_FATAL ANY)
file(SHA256 "${record}" original)
set(ENV{SOURCE_DATE_EPOCH} "1609459200")
# An inherited environment variable must never enable replacement.
set(ENV{SOURCELUME_OVERWRITE} "1")
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}"
    --target sourcelume_generate sourcelume_validate sourcelume_publish
    OUTPUT_VARIABLE out COMMAND_ERROR_IS_FATAL ANY)
file(SHA256 "${record}" actual)
if(NOT actual STREQUAL original)
    message(FATAL_ERROR "Build targets replaced the generated record\n${out}")
endif()
expect_in("${out}" "\\[DRY-RUN\\] Simulating validation" "sourcelume_validate")
expect_in("${out}" "\\[DRY-RUN\\] Simulating publish" "sourcelume_publish")

file(APPEND "${record}" "\r\n")
file(SHA256 "${record}" edited)
# Reconfiguring must also preserve a record linked to a helper script.
file(CREATE_LINK "${record}" "${build}/sourcelume/run_publish.cmake")
execute_process(COMMAND "${CMAKE_COMMAND}" -S "${TEST_TMP_DIR}/values" -B "${build}"
    COMMAND_ERROR_IS_FATAL ANY)
if(CMAKE_HOST_UNIX)
    foreach(script IN ITEMS run_validate.cmake run_publish.cmake)
        execute_process(COMMAND ls -l "${build}/sourcelume/${script}" OUTPUT_VARIABLE mode)
        if(NOT mode MATCHES "^-rw-------")
            message(FATAL_ERROR "Expected private permissions for ${script}, got ${mode}")
        endif()
    endforeach()
endif()
execute_process(COMMAND "${CMAKE_COMMAND}" --build "${build}" --target sourcelume_publish
    RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
file(SHA256 "${record}" actual)
if(rc EQUAL 0 OR NOT actual STREQUAL edited OR NOT "${out}${err}" MATCHES "SOURCELUME_OVERWRITE")
    message(FATAL_ERROR "Expected publish to stop at an edited output\n${out}\n${err}")
endif()

execute_process(COMMAND "${CMAKE_COMMAND}" -DSOURCELUME_OVERWRITE=ON -P sourcelume/run_generate.cmake
    WORKING_DIRECTORY "${build}" COMMAND_ERROR_IS_FATAL ANY)
file(READ "${record}" replaced)
expect_in("${replaced}" "2021-01-01T00:00:00Z" "explicit replacement")

# 7. Special CMake characters in option values must survive round-trip through
# generated helper scripts without syntax errors, splitting, or variable expansion.
set(special_dir "${TEST_TMP_DIR}/special")
file(WRITE "${special_dir}/CMakeLists.txt"
"cmake_minimum_required(VERSION 3.19)
project(special VERSION 1.0.0 LANGUAGES NONE)
include(\"${MODULE_FILE}\")
" [=[sourcelume_enable(
    LICENSE MIT
    CREATOR_NAME "Acme \"Labs\"; \${PROJECT_NAME} \\ core"
    LICENSE_NOTE "Dual-licensed; see \"NOTICE\" \\ \${CMAKE_VERSION}"
    DRY_RUN TRUE
)
]=])
execute_process(
    COMMAND "${CMAKE_COMMAND}" -S "${special_dir}" -B "${special_dir}/build"
    COMMAND_ERROR_IS_FATAL ANY
)
execute_process(
    COMMAND "${CMAKE_COMMAND}" --build "${special_dir}/build" --target sourcelume_generate
    COMMAND_ERROR_IS_FATAL ANY
)
file(READ "${special_dir}/build/sourcelume/provenance-record.json" special_json)
string(JSON actual_creator GET "${special_json}" "creator" 0 "name")
set(expected_creator "Acme \"Labs\"; \${PROJECT_NAME} \\ core")
if(NOT actual_creator STREQUAL expected_creator)
    message(FATAL_ERROR "Expected creator '${expected_creator}', got '${actual_creator}'")
endif()
string(JSON actual_note GET "${special_json}" "licenseNote")
set(expected_note "Dual-licensed; see \"NOTICE\" \\ \${CMAKE_VERSION}")
if(NOT actual_note STREQUAL expected_note)
    message(FATAL_ERROR "Expected licenseNote '${expected_note}', got '${actual_note}'")
endif()
execute_process(
    COMMAND "${CMAKE_COMMAND}" --build "${special_dir}/build" --target sourcelume_validate sourcelume_publish
    COMMAND_ERROR_IS_FATAL ANY
)

# 8. Credentials are never written to disk: sourcelume_enable() rejects them and
# the targets read them from the environment when they run.
foreach(_kw TOKEN PASSWORD)
    set(_dir "${TEST_TMP_DIR}/reject_${_kw}")
    file(WRITE "${_dir}/CMakeLists.txt"
        "cmake_minimum_required(VERSION 3.19)\n"
        "project(reject VERSION 1.0.0 LANGUAGES NONE)\n"
        "include(\"${MODULE_FILE}\")\n"
        "sourcelume_enable(${_kw} s3cr3t-value)\n")
    execute_process(
        COMMAND "${CMAKE_COMMAND}" -S "${_dir}" -B "${_dir}/build"
        RESULT_VARIABLE _rc OUTPUT_VARIABLE _out ERROR_VARIABLE _err
    )
    if(_rc EQUAL 0)
        message(FATAL_ERROR "Expected sourcelume_enable(${_kw} ...) to fail")
    endif()
    expect_in("${_err}" "SOURCELUME_REGISTRY_${_kw}" "error for ${_kw}")
    expect_not_in("${_out}${_err}" "s3cr3t-value" "output for ${_kw}")
endforeach()

if(NOT CMAKE_HOST_WIN32)
    configure_with(runtime "USERNAME ci-user LICENSE MIT CREATOR_NAME Example")
    set(_build "${TEST_TMP_DIR}/runtime/build")
    set(_curl_log "${TEST_TMP_DIR}/runtime/curl-args.txt")
    set(_fake_curl "${TEST_TMP_DIR}/runtime/curl.sh")
    file(WRITE "${_fake_curl}"
        "#!/bin/sh\nprintf '%s\\n' \"$@\" >> '${_curl_log}'\n"
        "printf '{\"recordStatus\":\"VALIDATED\"}\\n201'\n")
    file(CHMOD "${_fake_curl}" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
    execute_process(
        COMMAND "${CMAKE_COMMAND}" --build "${_build}" --target sourcelume_generate
        COMMAND_ERROR_IS_FATAL ANY
    )
    foreach(_auth "SOURCELUME_REGISTRY_TOKEN=s3cr3t-token|Authorization: Bearer s3cr3t-token"
                  "SOURCELUME_REGISTRY_PASSWORD=s3cr3t-password|ci-user:s3cr3t-password")
        string(REPLACE "|" ";" _auth "${_auth}")
        list(GET _auth 0 _env)
        list(GET _auth 1 _sent)
        file(REMOVE "${_curl_log}")
        execute_process(
            COMMAND "${CMAKE_COMMAND}" -E env --unset=SOURCELUME_REGISTRY_TOKEN "${_env}"
                "${CMAKE_COMMAND}" "-DCURL_EXECUTABLE=${_fake_curl}" -P "${_build}/sourcelume/run_publish.cmake"
            COMMAND_ERROR_IS_FATAL ANY
        )
        file(READ "${_curl_log}" _args)
        expect_in("${_args}" "${_sent}" "curl arguments with ${_env}")
    endforeach()
    file(GLOB_RECURSE _files "${_build}/*")
    foreach(_file IN LISTS _files)
        file(STRINGS "${_file}" _hits REGEX "s3cr3t")
        if(_hits)
            message(FATAL_ERROR "Credential written to ${_file}")
        endif()
    endforeach()
endif()

file(REMOVE_RECURSE "${TEST_TMP_DIR}")
message(STATUS "sourcelume_enable option assertions passed!")
