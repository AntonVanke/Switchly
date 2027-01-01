package com.antonvanke.switchly.watch;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.net.URI;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;

final class WatchState {
    static JSONObject obj(Object... pairs) {
        JSONObject result = new JSONObject();
        try {
            for (int n=0; n<pairs.length; n+=2) result.put((String)pairs[n], pairs[n+1]);
        } catch (JSONException e) { throw new IllegalArgumentException(e); }
        return result;
    }

    static String relay(String input) {
        String address = input.trim();
        URI uri = URI.create(address.contains("://") ? address : "https://" + address);
        if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null ||
                uri.getRawUserInfo() != null || uri.getRawQuery() != null || uri.getRawFragment() != null ||
                (!uri.getRawPath().isEmpty() && !"/".equals(uri.getRawPath())) ||
                uri.getPort() == 0 || uri.getPort() > 65535 || uri.getRawAuthority().endsWith(":"))
            throw new IllegalArgumentException();
        return uri.getRawAuthority().toLowerCase(Locale.ROOT);
    }

    static JSONObject ticket(String method, JSONObject params) {
        if (!method.equals("answer") && !method.equals("send") && !method.equals("enqueue"))
            throw new IllegalArgumentException();
        try {
            JSONObject payload = new JSONObject(params.toString());
            payload.put(idName(method), UUID.randomUUID().toString());
            return obj("method",method, "params",payload, "state","pending");
        } catch (JSONException e) { throw new IllegalArgumentException(e); }
    }

    static boolean outstanding(JSONObject ticket) {
        return ticket != null && ("pending".equals(ticket.optString("state")) || "unknown".equals(ticket.optString("state")));
    }

    static String idName(String method) { return "answer".equals(method) ? "clientAnswerId" : "clientMessageId"; }

    static JSONObject settle(JSONObject ticket, JSONObject result, String error, boolean uncertain) {
        String method = ticket.optString("method");
        JSONObject params = ticket.optJSONObject("params");
        String state = "unknown", message = error;
        if (!error.isEmpty()) {
            if (!uncertain) state = "failed";
        } else if (result != null) {
            if (result.has("failed") || result.optBoolean("occupied")) {
                state = "failed";
                message = result.optString("failed","任务正在执行，请选择跟随或引导");
            } else if (result.optBoolean("pending")) {
                state = "pending";
            } else if (!result.optBoolean("unknown") && !params.optString("threadId").isEmpty() &&
                    params.optString("threadId").equals(result.optString("threadId")) &&
                    (!"answer".equals(method) || !params.optString("requestId").isEmpty() &&
                            params.optString("requestId").equals(result.optString("requestId"))) &&
                    (!"enqueue".equals(method) || !result.optString("queued").isEmpty())) {
                state = "ok";
            }
        }
        if (state.equals("unknown") && message.isEmpty()) message = "未收到 Mac 回执，请核对原任务";
        return obj("method",method, "params",params, "state",state, "error",message, "result",result);
    }

    static final class Alerts {
        private Map<String,String> seen = new HashMap<>();
        private boolean exhausted;

        interface Sink { void emit(String task, String phase); }

        void update(JSONObject overview, Sink sink) {
            Map<String,String> current = new HashMap<>();
            JSONArray rows = overview.optJSONArray("threads");
            String selected = overview.optString("threadId");
            JSONObject history = overview.optJSONObject("history");
            for (int i=0; rows != null && i<rows.length(); i++) {
                JSONObject row = rows.optJSONObject(i);
                if (row == null) continue;
                String id = row.optString("id"), state = row.optString("state");
                if (id.isEmpty()) continue;
                if (id.equals(selected) && history != null) {
                    state = history.optString("state", state);
                    JSONArray items = history.optJSONArray("items");
                    for (int j=0; state.equals("waiting") && items != null && j<items.length(); j++) {
                        JSONObject item = items.optJSONObject(j);
                        if (item != null && "approval".equals(item.optString("kind")) && !item.has("answered")) state = "approval";
                    }
                }
                current.put(id, state);
                String previous = seen.get(id);
                if (state.equals(previous)) continue;
                if ("approval".equals(state) || "waiting".equals(state) ||
                        (active(previous) && ("idle".equals(state) || "failed".equals(state) || "paused".equals(state)))) {
                    sink.emit(id, state);
                } else if (previous != null) sink.emit(id, "clear");
            }
            for (String id : seen.keySet()) if (!current.containsKey(id)) sink.emit(id, "clear");
            seen = current;
            JSONArray accounts = overview.optJSONArray("accounts");
            boolean empty = false;
            for (int i=0; accounts != null && i<accounts.length(); i++) {
                JSONObject account = accounts.optJSONObject(i);
                if (account == null || !account.optBoolean("current")) continue;
                JSONObject quotas = account.optJSONObject("quotas");
                if (quotas == null) break;
                for (String unit : new String[]{"5h","7d","month"}) {
                    JSONObject window = quotas.optJSONObject(unit);
                    if (window != null && window.optDouble("remaining",Double.NaN) == 0) empty = true;
                }
            }
            if (empty != exhausted) sink.emit("",empty ? "exhausted" : "clear");
            exhausted = empty;
        }

        private boolean active(String state) {
            return "running".equals(state) || "thinking".equals(state) || "reconnecting".equals(state)
                    || "waiting".equals(state) || "approval".equals(state);
        }
    }
}
