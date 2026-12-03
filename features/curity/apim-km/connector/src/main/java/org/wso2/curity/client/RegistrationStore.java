package org.wso2.curity.client;

import com.google.gson.Gson;
import com.google.gson.reflect.TypeToken;
import org.apache.commons.logging.Log;
import org.apache.commons.logging.LogFactory;
import org.wso2.carbon.utils.CarbonUtils;

import java.io.IOException;
import java.lang.reflect.Type;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.HashMap;
import java.util.Map;

/**
 * Keeps the RFC 7592 registration access token and client configuration URI per client_id, which Curity
 * returns only once, at registration. Without them a client can't be read, updated or deleted later.
 *
 * Stored as JSON in {@code <carbon.home>/repository/data/curity-km/registrations.json} (mode 600).
 * Demo-grade: on a pod without a persistent volume the file is lost on restart; the connector then
 * degrades to "client id only" for older clients instead of failing.
 */
final class RegistrationStore {

    private static final Log log = LogFactory.getLog(RegistrationStore.class);
    private static final Gson GSON = new Gson();
    private static final Type TYPE = new TypeToken<Map<String, Map<String, String>>>() { }.getType();

    private final Path file;
    private final Map<String, Map<String, String>> entries = new HashMap<>();

    RegistrationStore() {
        String home;
        try {
            home = CarbonUtils.getCarbonHome();
        } catch (RuntimeException | LinkageError e) {
            home = System.getProperty("carbon.home", ".");
        }
        this.file = Paths.get(home, "repository", "data", "curity-km", "registrations.json");
        load();
    }

    /**
     * @param metadata the client's registration response as JSON, WITHOUT client_secret and registration access
     *                 token. Curity rotates the client secret on every RFC 7592 read, so the connector answers
     *                 "retrieve" from this copy instead of reading the client at Curity.
     */
    synchronized void put(String clientId, String registrationAccessToken, String registrationClientUri,
                          String metadata) {
        Map<String, String> e = new HashMap<>();
        e.put(CurityConstants.REGISTRATION_ACCESS_TOKEN, registrationAccessToken);
        e.put(CurityConstants.REGISTRATION_CLIENT_URI, registrationClientUri);
        if (metadata != null) {
            e.put(CurityConstants.CLIENT_METADATA, metadata);
        }
        entries.put(clientId, e);
        save();
    }

    synchronized Map<String, String> get(String clientId) {
        Map<String, String> e = entries.get(clientId);
        return e == null ? null : new HashMap<>(e);
    }

    synchronized void remove(String clientId) {
        if (entries.remove(clientId) != null) {
            save();
        }
    }

    private void load() {
        if (!Files.exists(file)) {
            return;
        }
        try {
            Map<String, Map<String, String>> m =
                    GSON.fromJson(new String(Files.readAllBytes(file), StandardCharsets.UTF_8), TYPE);
            if (m != null) {
                entries.putAll(m);
            }
        } catch (IOException | RuntimeException e) {
            log.warn("Could not read Curity registration store " + file + ": " + e.getMessage());
        }
    }

    private void save() {
        try {
            Files.createDirectories(file.getParent());
            Path tmp = file.resolveSibling("registrations.json.tmp");
            Files.write(tmp, GSON.toJson(entries, TYPE).getBytes(StandardCharsets.UTF_8));
            try {
                Files.setPosixFilePermissions(tmp, PosixFilePermissions.fromString("rw-------"));
            } catch (UnsupportedOperationException ignored) {
                // non-POSIX file system
            }
            Files.move(tmp, file, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } catch (IOException e) {
            log.warn("Could not write Curity registration store " + file + ": " + e.getMessage());
        }
    }
}
