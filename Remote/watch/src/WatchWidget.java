package com.antonvanke.switchly.watch;

import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.pm.PackageManager;
import android.widget.RemoteViews;
import org.json.JSONArray;
import org.json.JSONObject;

public final class WatchWidget extends AppWidgetProvider {
    @Override public void onUpdate(Context context, AppWidgetManager manager, int[] ids) {
        WatchClient client = WatchClient.get(context);
        render(context,client.online ? client.overview : null);
    }

    static void render(Context context, JSONObject overview) {
        if (!context.getPackageManager().hasSystemFeature(PackageManager.FEATURE_APP_WIDGETS)) return;
        AppWidgetManager manager = AppWidgetManager.getInstance(context);
        if (manager == null) return;
        int[] ids = manager.getAppWidgetIds(new ComponentName(context,WatchWidget.class));
        if (ids.length == 0) return;
        RemoteViews views = new RemoteViews(context.getPackageName(),R.layout.glance);
        views.setOnClickPendingIntent(R.id.face, WatchService.open(context,null,true));
        if (overview != null) {
            JSONArray accounts = overview.optJSONArray("accounts");
            for (int i=0; accounts != null && i<accounts.length(); i++) {
                JSONObject account = accounts.optJSONObject(i);
                if (account == null || !account.optBoolean("current")) continue;
                JSONObject quotas = account.optJSONObject("quotas");
                JSONObject quota = quotas == null ? null : quotas.optJSONObject("5h");
                String value = quota == null || quota.isNull("remaining") ? "-" : quota.optInt("remaining")+"%";
                views.setTextViewText(R.id.quota,"5 小时剩余 "+value);
            }
            int count = 0;
            JSONArray rows = overview.optJSONArray("threads");
            for (int i=0; rows != null && i<rows.length(); i++) {
                JSONObject row = rows.optJSONObject(i);
                if (row != null && "waiting".equals(row.optString("state"))) count++;
            }
            if (count != 0) views.setTextViewText(R.id.state,count+" 项待处理");
        }
        manager.updateAppWidget(ids,views);
    }
}
