/*
 * Licensed to the Apache Software Foundation (ASF) under one or more
 * contributor license agreements.  See the NOTICE file distributed with
 * this work for additional information regarding copyright ownership.
 * The ASF licenses this file to You under the Apache License, Version 2.0
 * (the "License"); you may not use this file except in compliance with
 * the License.  You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package org.apache.sourcelume.tooling.maven.mojo;

import com.sun.net.httpserver.HttpServer;
import org.apache.maven.plugin.MojoExecutionException;
import org.apache.maven.plugin.MojoFailureException;
import org.apache.maven.project.MavenProject;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

import java.io.File;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.concurrent.atomic.AtomicReference;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class MojoTest {

    private HttpServer server;
    private String serverUrl;
    private MavenProject project;
    private final AtomicReference<byte[]> lastRequestBody = new AtomicReference<>();

    @TempDir
    Path tempDir;

    @BeforeEach
    void setUp() throws Exception {
        project = new MavenProject();
        project.setGroupId("org.apache.sourcelume");
        project.setArtifactId("test-artifact");
        project.setVersion("0.1.0");
        lastRequestBody.set(null);

        server = HttpServer.create(new InetSocketAddress("localhost", 0), 0);
        serve("/records/validate", 200, "{\"conforms\":true}");
        serve("/records", 201, "{\"recordStatus\":\"VALIDATED\",\"qualifiedName\":\"urn:test\"}");
        server.start();
        serverUrl = "http://localhost:" + server.getAddress().getPort();
    }

    private void serve(String path, int status, String body) {
        server.createContext(path, exchange -> {
            lastRequestBody.set(exchange.getRequestBody().readAllBytes());
            byte[] response = body.getBytes(StandardCharsets.UTF_8);
            exchange.getResponseHeaders().set("Content-Type", "application/json");
            exchange.sendResponseHeaders(status, response.length);
            try (OutputStream os = exchange.getResponseBody()) {
                os.write(response);
            }
        });
    }

    @AfterEach
    void tearDown() {
        if (server != null) {
            server.stop(0);
        }
    }

    @Test
    void generateRequiresConsentToReplaceADraftAndPreservesOtherLinks() throws Exception {
        Path output = tempDir.resolve("target/sourcelume/provenance-record.json");
        GenerateMojo mojo = new GenerateMojo();
        mojo.setProject(project);
        mojo.setOutputFile(output.toFile());
        mojo.setFailOnError(true);
        mojo.execute();

        String content = Files.readString(output);
        assertThat(content).contains("urn:sourcelume:maven:org.apache.sourcelume:test-artifact:0.1.0");
        assertThat(content).contains("sourcelume://maven/org.apache.sourcelume/test-artifact");
        assertThat(content).doesNotContain("\"license\"", "\"licenseCategory\"");

        Path draft = Files.createLink(tempDir.resolve("draft.json"), output);
        mojo.setLicense("MIT");
        assertThatThrownBy(mojo::execute).hasMessageContaining("sourcelume.overwrite");
        assertThat(Files.readString(output)).isEqualTo(content);
        mojo.overwrite = true;
        mojo.execute();
        assertThat(Files.readString(output)).contains("https://spdx.org/licenses/MIT.html");
        assertThat(Files.readString(draft)).isEqualTo(content);
    }

    @ParameterizedTest
    @CsvSource({"validate,false", "publish,false", "publish,true"})
    void refusesToReplaceOrSubmitAnUnrelatedOutput(String goal, boolean dryRun) throws Exception {
        String original = "{\"type\":\"TrainingProvenanceRecord\",\"trainingData\":[{}]}\r\n";
        Path output = Files.writeString(tempDir.resolve("provenance-record.json"), original);
        AbstractSourcelumeMojo mojo = goal.equals("validate") ? new ValidateMojo() : new PublishMojo();
        mojo.setProject(project);
        mojo.setOutputFile(output.toFile());
        mojo.setFailOnError(true);
        mojo.setRegistryUrl(serverUrl);
        mojo.setDryRun(dryRun);

        assertThatThrownBy(mojo::execute)
            .isInstanceOf(MojoExecutionException.class)
            .hasMessageContaining("sourcelume.overwrite");
        assertThat(Files.readString(output)).isEqualTo(original);
        assertThat(lastRequestBody.get()).isNull();
    }

    @Test
    void publishUsesTheValidatedBytesAndStopsAfterAnEdit() throws Exception {
        Path output = tempDir.resolve("target/sourcelume/provenance-record.json");
        Files.createDirectories(output.getParent());
        Files.writeString(output, "draft");
        GenerateMojo generate = new GenerateMojo();
        generate.setProject(project);
        generate.setOutputFile(output.toFile());
        generate.setFailOnError(true);
        generate.overwrite = true;
        generate.execute();
        byte[] original = Files.readAllBytes(output);

        ValidateMojo validate = new ValidateMojo();
        validate.setProject(project);
        validate.setOutputFile(output.toFile());
        validate.setRegistryUrl(serverUrl);
        validate.setFailOnError(true);
        validate.execute();
        assertThat(lastRequestBody.getAndSet(null)).isEqualTo(original);

        PublishMojo publish = publishTo(serverUrl);
        publish.execute();
        assertThat(lastRequestBody.getAndSet(null)).isEqualTo(original);
        assertThat(Files.readAllBytes(output)).isEqualTo(original);

        String edited = Files.readString(output) + "\r\n";
        Files.writeString(output, edited);
        assertThatThrownBy(publish::execute).hasMessageContaining("sourcelume.recordFile");
        assertThat(lastRequestBody.get()).isNull();
        assertThat(Files.readString(output)).isEqualTo(edited);
    }

    @ParameterizedTest
    @CsvSource(textBlock = """
        validate, 200, {"conforms":false}
        validate, 200, {"conforms":"true"}
        validate, 200, {"conforms":1}
        validate, 200, {"conforms":true} garbage
        validate, 200, {}
        validate, 201, {"conforms":true}
        validate, 422, {"conforms":true}
        publish,  200, {"recordStatus":"PENDING"}
        publish,  201, {}
        publish,  201, not JSON
        publish,  201, {"recordStatus":"VALIDATED"}{}
        publish,  202, {"recordStatus":"VALIDATED"}
        publish,  409, {"recordStatus":"VALIDATED"}
        """)
    void requiresRegistryConfirmation(String goal, int status, String body) {
        serve("/test", status, body);
        AbstractSourcelumeMojo mojo = goal.equals("validate") ? new ValidateMojo() : new PublishMojo();
        mojo.setProject(project);
        mojo.setOutputFile(tempDir.resolve("target/sourcelume/provenance-record.json").toFile());
        mojo.setRegistryUrl(serverUrl + "/test");
        mojo.setFailOnError(true);

        assertThatThrownBy(mojo::execute)
            .isInstanceOf(MojoFailureException.class)
            .hasMessageContaining("HTTP " + status);
    }

    @Test
    void testPublishMojoDryRun() throws Exception {
        File outputFile = tempDir.resolve("target/sourcelume/provenance-record.json").toFile();

        PublishMojo mojo = new PublishMojo();
        mojo.setProject(project);
        mojo.setOutputFile(outputFile);
        mojo.setRegistryUrl(serverUrl);
        mojo.setDryRun(true);

        mojo.execute();
        assertThat(outputFile).exists();
    }

    @Test
    void testPublishMojoLive() throws Exception {
        File outputFile = tempDir.resolve("target/sourcelume/provenance-record.json").toFile();

        PublishMojo mojo = new PublishMojo();
        mojo.setProject(project);
        mojo.setOutputFile(outputFile);
        mojo.setRegistryUrl(serverUrl);
        mojo.setUsername("user");
        mojo.setPassword("pass");
        mojo.setFailOnError(true);

        mojo.execute();
        assertThat(outputFile).exists();
    }

    @Test
    void testPublishMojoFailsWhenTheRecordIsStoredAsIncomplete() throws Exception {
        serveIncomplete();

        PublishMojo mojo = publishTo(serverUrl + "/incomplete");
        mojo.setFailOnError(true);

        assertThatThrownBy(mojo::execute)
            .isInstanceOf(MojoFailureException.class)
            .hasMessageContaining("INCOMPLETE")
            .hasMessageContaining("/: required property 'license' not found");
    }

    @Test
    void testPublishMojoOnlyWarnsAboutAnIncompleteRecordWithoutFailOnError() throws Exception {
        serveIncomplete();

        PublishMojo mojo = publishTo(serverUrl + "/incomplete");
        mojo.setFailOnError(false);

        mojo.execute();
    }

    private void serveIncomplete() {
        serve("/incomplete", 201, "{\"recordStatus\":\"INCOMPLETE\",\"validationIssues\":"
            + "\"[{\\\"path\\\":\\\"/\\\",\\\"message\\\":\\\"required property 'license' not found\\\"}]\"}");
    }

    private PublishMojo publishTo(String registryUrl) {
        PublishMojo mojo = new PublishMojo();
        mojo.setProject(project);
        mojo.setOutputFile(tempDir.resolve("target/sourcelume/provenance-record.json").toFile());
        mojo.setRegistryUrl(registryUrl);
        return mojo;
    }

    @Test
    void testPublishMojoFailureWhenServerReturnsError() throws Exception {
        serve("/records-error", 500, "{\"error\":\"invalid\"}");

        File outputFile = tempDir.resolve("target/sourcelume/provenance-record.json").toFile();

        PublishMojo mojo = new PublishMojo();
        mojo.setProject(project);
        mojo.setOutputFile(outputFile);
        mojo.setRegistryUrl(serverUrl + "/records-error");
        mojo.setFailOnError(true);

        assertThatThrownBy(mojo::execute)
            .isInstanceOf(Exception.class);
    }

    @Test
    void testPublishMojoFailsWhenConfiguredRecordFileIsMissing() {
        File missing = tempDir.resolve("does-not-exist.json").toFile();
        File outputFile = tempDir.resolve("target/sourcelume/provenance-record.json").toFile();

        PublishMojo mojo = new PublishMojo();
        mojo.setProject(project);
        mojo.setOutputFile(outputFile);
        mojo.setRecordFile(missing);
        mojo.setRegistryUrl(serverUrl);

        assertThatThrownBy(mojo::execute)
            .isInstanceOf(MojoExecutionException.class)
            .hasMessageContaining(missing.getAbsolutePath());
        assertThat(outputFile).doesNotExist();
        assertThat(lastRequestBody.get()).isNull();
    }

    @Test
    void testValidateMojoFailsWhenConfiguredRecordFileIsDirectory() {
        File outputFile = tempDir.resolve("target/sourcelume/provenance-record.json").toFile();

        ValidateMojo mojo = new ValidateMojo();
        mojo.setProject(project);
        mojo.setOutputFile(outputFile);
        mojo.setRecordFile(tempDir.toFile());
        mojo.setRegistryUrl(serverUrl);

        assertThatThrownBy(mojo::execute)
            .isInstanceOf(MojoExecutionException.class)
            .hasMessageContaining(tempDir.toFile().getAbsolutePath());
        assertThat(outputFile).doesNotExist();
        assertThat(lastRequestBody.get()).isNull();
    }

    @Test
    void testPublishMojoSendsConfiguredRecordFileByteForByte() throws Exception {
        byte[] raw = ("{\r\n  \"type\": \"TrainingProvenanceRecord\",\r\n"
            + "  \"name\": \"Æblegrød – bytes test\"\r\n}\r\n").getBytes(StandardCharsets.UTF_8);
        Path recordFile = tempDir.resolve("custom-record.json");
        Files.write(recordFile, raw);
        File outputFile = tempDir.resolve("target/sourcelume/provenance-record.json").toFile();

        PublishMojo mojo = new PublishMojo();
        mojo.setProject(project);
        mojo.setOutputFile(outputFile);
        mojo.setRecordFile(recordFile.toFile());
        mojo.setRegistryUrl(serverUrl);

        mojo.execute();

        assertThat(lastRequestBody.get()).isEqualTo(raw);
        assertThat(outputFile).doesNotExist();
    }

    @Test
    void testValidateMojoSendsConfiguredRecordFileByteForByte() throws Exception {
        byte[] raw = ("{\r\n  \"type\": \"TrainingProvenanceRecord\",\r\n"
            + "  \"name\": \"Æblegrød – bytes test\"\r\n}\r\n").getBytes(StandardCharsets.UTF_8);
        Path recordFile = tempDir.resolve("custom-record.json");
        Files.write(recordFile, raw);
        File outputFile = tempDir.resolve("target/sourcelume/provenance-record.json").toFile();

        ValidateMojo mojo = new ValidateMojo();
        mojo.setProject(project);
        mojo.setOutputFile(outputFile);
        mojo.setRecordFile(recordFile.toFile());
        mojo.setRegistryUrl(serverUrl);

        mojo.execute();

        assertThat(lastRequestBody.get()).isEqualTo(raw);
        assertThat(outputFile).doesNotExist();
    }
}
