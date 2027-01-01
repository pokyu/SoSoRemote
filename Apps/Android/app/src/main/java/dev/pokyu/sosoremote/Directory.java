package dev.pokyu.sosoremote;

import org.json.JSONObject;

import java.io.IOException;
import java.util.concurrent.TimeUnit;

import okhttp3.MediaType;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;

final class Directory {
    private static final String ENDPOINT = "https://remote.sosobase.com/v1/";
    private static final MediaType JSON = MediaType.get("application/json; charset=utf-8");
    private final OkHttpClient client = new OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .retryOnConnectionFailure(false).connectTimeout(12,TimeUnit.SECONDS).readTimeout(15,TimeUnit.SECONDS)
            .pingInterval(20,TimeUnit.SECONDS).build();

    static final class Error extends IOException {
        final int status;
        Error(int status) { super("Directory status " + status); this.status = status; }
    }
    private Request.Builder request(String route, AccountStore.Login login) {
        Request.Builder builder = new Request.Builder().url(ENDPOINT + route);
        if (login != null) builder.header("Authorization","Bearer " + login.token);
        return builder;
    }
    JSONObject call(String route, AccountStore.Login login, JSONObject body) throws Exception {
        Request.Builder builder = request(route,login);
        if (route.startsWith("devices/")) {
            if (body == null) builder.delete();
            else builder.patch(RequestBody.create(body.toString(),JSON));
        } else if (body != null) builder.post(RequestBody.create(body.toString(),JSON));
        try (Response res = client.newCall(builder.build()).execute()) {
            if (!res.isSuccessful() || res.body() == null) throw new Error(res.code());
            return new JSONObject(res.body().string());
        }
    }
    JSONObject changes(AccountStore.Login login,long revision) throws Exception {
        Request request = request("devices",login).header("Prefer","wait=8")
                .header("X-Directory-Revision",Long.toString(revision)).build();
        try (Response res = client.newCall(request).execute()) {
            if (res.code()==204) return null;
            if (!res.isSuccessful() || res.body()==null) throw new Error(res.code());
            return new JSONObject(res.body().string());
        }
    }

    // Each desktop session owns a separate Directory, including its long polls.
    void cancel() { client.dispatcher().cancelAll(); }

    WebSocket relay(AccountStore.Login login, java.util.UUID relayID, WebSocketListener listener) {
        return client.newWebSocket(request("relay",login)
                .header("X-Relay-ID",relayID.toString()).build(),listener);
    }

    WebSocket connect(AccountStore.Login login, WebSocketListener listener) {
        return client.newWebSocket(request("assist",login)
                .header("X-SoSoRemote-Assist","mac-viewer").build(),listener);
    }
}
