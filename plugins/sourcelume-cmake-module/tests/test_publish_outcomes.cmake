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

# Run each registry response in a child process so we can check FATAL_ERROR.

if(DEFINED CASE_ACTION)
    include("${CMAKE_CURRENT_LIST_DIR}/../cmake/Sourcelume.cmake")
    set(CURL_EXECUTABLE "${FAKE_CURL}")
    cmake_language(CALL "sourcelume_${CASE_ACTION}"
        REGISTRY_URL "http://localhost:8082"
        RECORD_FILE "${RECORD_FILE}"
        FAIL_ON_ERROR ${CASE_FAIL_ON_ERROR}
        ${CASE_OPTION}
    )
    return()
endif()

if(CMAKE_HOST_WIN32)
    message(STATUS "Skipping publish outcome tests: the fake curl is a POSIX shell script")
    return()
endif()

unset(ENV{SOURCELUME_ALLOW_CONFLICT})
set(TEST_TMP_DIR "${CMAKE_CURRENT_BINARY_DIR}/tmp_test_publish_outcomes")
file(REMOVE_RECURSE "${TEST_TMP_DIR}")
file(MAKE_DIRECTORY "${TEST_TMP_DIR}")
set(RECORD_FILE "${TEST_TMP_DIR}/record.json")
file(WRITE "${RECORD_FILE}" "{}")

function(run_request ACTION HTTP_CODE BODY FAIL_ON_ERROR)
    set(_BODY_FILE "${TEST_TMP_DIR}/response.json")
    set(_FAKE_CURL "${TEST_TMP_DIR}/curl.sh")
    file(WRITE "${_BODY_FILE}" "${BODY}")
    file(WRITE "${_FAKE_CURL}" "#!/bin/sh\ncat '${_BODY_FILE}'\nprintf '\\n${HTTP_CODE}'\n")
    file(CHMOD "${_FAKE_CURL}" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
    execute_process(
        COMMAND "${CMAKE_COMMAND}"
            -DCASE_ACTION=${ACTION}
            -DCASE_OPTION=${ARGV4}
            -DCASE_FAIL_ON_ERROR=${FAIL_ON_ERROR}
            -DFAKE_CURL=${_FAKE_CURL}
            -DRECORD_FILE=${RECORD_FILE}
            -P "${CMAKE_CURRENT_LIST_FILE}"
        RESULT_VARIABLE _RESULT
        OUTPUT_VARIABLE _OUTPUT
        ERROR_VARIABLE _OUTPUT
    )
    set(_RESULT "${_RESULT}" PARENT_SCOPE)
    set(_OUTPUT "${_OUTPUT}" PARENT_SCOPE)
endfunction()

# CMake wraps long messages, so whitespace runs are compared as single spaces
function(assert_contains OUTPUT EXPECTED)
    string(REGEX REPLACE "[ \t\r\n]+" " " _FLAT "${OUTPUT}")
    string(FIND "${_FLAT}" "${EXPECTED}" _POS)
    if(_POS EQUAL -1)
        message(FATAL_ERROR "Assertion failed: expected output to contain '${EXPECTED}', got:\n${OUTPUT}")
    endif()
endfunction()

set(INCOMPLETE_BODY [=[{"recordStatus":"INCOMPLETE","validationIssues":"[{\"path\":\"/\",\"message\":\"required property 'license' not found\"}]"}]=])

# 1. INCOMPLETE fails the publish and lists the issues
run_request(publish 201 "${INCOMPLETE_BODY}" ON)
if(_RESULT EQUAL 0)
    message(FATAL_ERROR "Assertion failed: an INCOMPLETE record must fail the publish:\n${_OUTPUT}")
endif()
assert_contains("${_OUTPUT}" "stored the record as INCOMPLETE")
assert_contains("${_OUTPUT}" "/: required property 'license' not found")

# 2. With FAIL_ON_ERROR OFF it only warns
run_request(publish 201 "${INCOMPLETE_BODY}" OFF)
if(NOT _RESULT EQUAL 0)
    message(FATAL_ERROR "Assertion failed: FAIL_ON_ERROR OFF must not fail the publish:\n${_OUTPUT}")
endif()
assert_contains("${_OUTPUT}" "stored the record as INCOMPLETE")

# 3. New records and corrected resubmissions both need a positive verdict.
foreach(_CODE 200 201)
    run_request(publish ${_CODE} [=[{"recordStatus":"VALIDATED"}]=] ON)
    if(NOT _RESULT EQUAL 0)
        message(FATAL_ERROR "A VALIDATED record must publish:\n${_OUTPUT}")
    endif()
    assert_contains("${_OUTPUT}" "Successfully published")
endforeach()
run_request(validate 200 [=[{"conforms":true,"message":"https://example.org/ \"quoted\" /* text */ ,] ,}","issues":["ok"]}]=] ON)
if(NOT _RESULT EQUAL 0)
    message(FATAL_ERROR "A conforming record must validate:\n${_OUTPUT}")
endif()
assert_contains("${_OUTPUT}" "Validation succeeded")

# 4. A 409 fails with the registry's reason
run_request(publish 409 [=[{"recordStatus":"VALIDATED","reason":"The id belongs to a VALIDATED record"}]=] ON)
if(_RESULT EQUAL 0)
    message(FATAL_ERROR "Assertion failed: a 409 must fail the publish:\n${_OUTPUT}")
endif()
assert_contains("${_OUTPUT}" "The id belongs to a VALIDATED record")

run_request(publish 409 [=[{"recordStatus":"VALIDATED","reason":"Already stored"}]=] ON ALLOW_CONFLICT)
if(NOT _RESULT EQUAL 0 OR _OUTPUT MATCHES "Successfully published")
    message(FATAL_ERROR "ALLOW_CONFLICT must only warn:\n${_OUTPUT}")
endif()
assert_contains("${_OUTPUT}" "Already stored")
assert_contains("${_OUTPUT}" "Continuing as requested")

# A one-off opt-in must not affect the next publication.
set(ENV{SOURCELUME_ALLOW_CONFLICT} 1)
run_request(publish 409 [=[{"reason":"Already stored"}]=] ON)
unset(ENV{SOURCELUME_ALLOW_CONFLICT})
if(NOT _RESULT EQUAL 0 OR _OUTPUT MATCHES "Successfully published")
    message(FATAL_ERROR "SOURCELUME_ALLOW_CONFLICT must only warn:\n${_OUTPUT}")
endif()
assert_contains("${_OUTPUT}" "Continuing as requested")
run_request(publish 409 [=[{"reason":"Already stored"}]=] ON)
if(_RESULT EQUAL 0)
    message(FATAL_ERROR "Conflict handling leaked into the next request:\n${_OUTPUT}")
endif()
assert_contains("${_OUTPUT}" "Already stored")

run_request(validate 200 [=[{"conforms":false}]=] OFF)
if(NOT _RESULT EQUAL 0 OR _OUTPUT MATCHES "Validation succeeded")
    message(FATAL_ERROR "FAIL_ON_ERROR OFF must only warn:\n${_OUTPUT}")
endif()
assert_contains("${_OUTPUT}" "Validation failed")

function(expect_failure ACTION HTTP_CODE BODY)
    run_request(${ACTION} ${HTTP_CODE} "${BODY}" ON)
    if(_RESULT EQUAL 0 OR _OUTPUT MATCHES "Validation succeeded|Successfully published")
        message(FATAL_ERROR "${ACTION} accepted HTTP ${HTTP_CODE} ${BODY}:\n${_OUTPUT}")
    endif()
    assert_contains("${_OUTPUT}" "HTTP ${HTTP_CODE}")
endfunction()

expect_failure(validate 200 [=[{"conforms":false}]=])
expect_failure(validate 200 [=[{"conforms":"true"}]=])
expect_failure(validate 200 [=[{"conforms":1}]=])
expect_failure(validate 200 "{}")
expect_failure(validate 201 [=[{"conforms":true}]=])
expect_failure(validate 422 [=[{"conforms":true}]=])
expect_failure(publish 200 [=[{"recordStatus":"PENDING"}]=])
expect_failure(publish 201 "{}")
expect_failure(publish 201 "not JSON")
expect_failure(publish 202 [=[{"recordStatus":"VALIDATED"}]=])
expect_failure(publish 204 "")
expect_failure(validate 200 [=[{"conforms":true} garbage]=])
expect_failure(publish 201 [=[{"recordStatus":"VALIDATED"}{}]=])
expect_failure(publish 201 [=[{"recordStatus":"VALIDATED"}]]=])
expect_failure(validate 200 [=[{"conforms":true}}]=])
expect_failure(publish 201 [=[{"recordStatus":"VALIDATED"},]=])
expect_failure(validate 200 [=[{"conforms":true} /* comment */]=])
expect_failure(validate 200 [=[{"conforms":true,}]=])
expect_failure(publish 200 [=[{"recordStatus":"VALIDATED","issues":[1,]}]=])

file(REMOVE_RECURSE "${TEST_TMP_DIR}")
message(STATUS "Publish outcome assertions passed!")
