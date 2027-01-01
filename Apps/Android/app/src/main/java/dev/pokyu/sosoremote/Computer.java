package dev.pokyu.sosoremote;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashSet;
import java.util.List;
import java.util.UUID;

/** Desktop presence is a lease on the directory clock, independent of the phone roster. */
record Computer(UUID account, UUID id, String name, State advertised, long expires) {
    enum State { READY, BUSY, DISABLED, PREPARING, UNSUPPORTED, OFFLINE }

    State state(long now) {
        return now >= expires ? State.OFFLINE : advertised;
    }

    static UUID uuid(JSONObject value, String key) throws JSONException {
        String raw = value.getString(key);
        try {
            UUID id = UUID.fromString(raw);
            if (id.toString().equalsIgnoreCase(raw)) return id;
        } catch (IllegalArgumentException ignored) { }
        throw new JSONException("Invalid " + key);
    }

    static List<Computer> list(JSONObject snapshot, UUID local, long now) throws JSONException {
        UUID account = uuid(snapshot,"accountID");
        long server = Instant.parse(snapshot.getString("serverTime")).toEpochMilli();
        JSONArray entries = snapshot.getJSONArray("devices");
        List<Computer> result = new ArrayList<>();
        HashSet<UUID> seen = new HashSet<>();
        for (int i=0; i<entries.length(); ++i) {
            JSONObject d = entries.getJSONObject(i);
            UUID id = uuid(d,"id");
            if (!seen.add(id)) throw new JSONException("Duplicate device");
            if (id.equals(local) || !"mac".equals(d.optString("platform"))) continue;
            long left = Instant.parse(d.getString("onlineUntil")).toEpochMilli() - server;
            String name = d.getString("name").replaceAll("[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]"," ").trim();
            State state = !d.optBoolean("canHost") ? State.DISABLED : d.has("network") ? State.UNSUPPORTED :
                    switch (d.optString("relayStatus")) {
                        case "ready" -> State.READY;
                        case "busy" -> State.BUSY;
                        case "off" -> State.PREPARING;
                        default -> State.UNSUPPORTED;
                    };
            result.add(new Computer(account,id,name.isEmpty() ? "Mac" : name,state,now+Math.max(0,Math.min(45000,left))));
        }
        if (!seen.contains(local)) throw new JSONException("Local device absent");
        result.sort(Comparator.comparingInt(item -> item.state(now) == State.READY ? 0 : 1));
        return java.util.Collections.unmodifiableList(result);
    }

    UUID checkHost(JSONObject value) throws JSONException {
        if (!id.equals(uuid(value,"id")) || !value.optBoolean("responds") ||
                !(id + ".relay.invalid").equals(value.optString("hostname")))
            throw new JSONException("Stale desktop");
        return uuid(value,"generation");
    }

    UUID checkGrant(JSONObject value, UUID local, UUID generation) throws JSONException {
        if (id.equals(local) || !id.equals(uuid(value,"hostID")) || !local.equals(uuid(value,"controllerID")) ||
                !generation.equals(uuid(value,"generation"))) throw new JSONException("Stale invitation");
        return uuid(value,"relayID");
    }
}
