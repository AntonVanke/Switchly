package com.antonvanke.switchly;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.net.Uri;
import android.os.IBinder;
import java.util.UUID;

public final class TaskService extends Service {
    private static final String PREF = "switchly-tasks", LIVE = "live", ALERTS = "tasks", STOP = "stop";
    private static final int ONGOING = 71, HANDOFF = 72;

    private static void channels(Context app) {
        NotificationManager manager=app.getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel(LIVE,"后台连接",NotificationManager.IMPORTANCE_LOW));
        manager.createNotificationChannel(new NotificationChannel(ALERTS,"任务提醒",NotificationManager.IMPORTANCE_HIGH));
    }

    static boolean enabled(Context app) {
        return app.getSharedPreferences(PREF, MODE_PRIVATE).getBoolean("enabled",false)
                && app.getSystemService(NotificationManager.class).areNotificationsEnabled();
    }

    static boolean toggle(Activity app, boolean enabled) {
        Intent service = new Intent(app, TaskService.class);
        if (enabled) {
            try { channels(app); app.startForegroundService(service); }
            catch (RuntimeException e) { enabled = false; }
        } else {
            app.stopService(service);
            app.getSharedPreferences(PREF, MODE_PRIVATE).edit().clear().apply();
            app.getSystemService(NotificationManager.class).cancelAll();
        }
        app.getSharedPreferences(PREF, MODE_PRIVATE).edit().putBoolean("enabled",enabled).apply();
        return enabled;
    }

    private static PendingIntent open(Context app, String id, boolean handoff) {
        Intent intent = new Intent(app,MainActivity.class).setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        if (id != null) {
            String route=handoff?"handoff":"task";
            intent.putExtra(route,id).setData(Uri.fromParts("switchly-"+route,id,null));
        }
        return PendingIntent.getActivity(app,id == null ? 0 : id.hashCode(),intent,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    static void notifyTask(Context app, String id, String state) {
        if (!enabled(app) || id == null || state == null) return;
        try { if (!UUID.fromString(id).toString().equals(id)) return; }
        catch (IllegalArgumentException invalid) { return; }
        android.content.SharedPreferences prefs = app.getSharedPreferences(PREF, MODE_PRIVATE);
        String label;
        boolean handoff = false;
        switch (state) {
            case "handoffThread": label="手表请求打开对话"; handoff=true; break;
            case "handoffAccount": label="手表请求切换账号"; handoff=true; break;
            case "handoffClear":
                if (id.equals(prefs.getString("handoff",null))) {
                    app.getSystemService(NotificationManager.class).cancel(HANDOFF);
                    prefs.edit().remove("handoff").apply();
                }
                return;
            case "approval": label="有操作等待确认"; break;
            case "waiting": label="有问题等待回答"; break;
            case "failed": label="任务执行失败"; break;
            case "paused": label="任务已暂停"; break;
            case "idle": label="任务已完成"; break;
            case "clear":
                prefs.edit().remove(id).apply();
                app.getSystemService(NotificationManager.class).cancel(id,1);
                return;
            default: return;
        }
        if (handoff) prefs.edit().putString("handoff",id).apply();
        else if ("waiting".equals(state)) {
            if (prefs.getBoolean(id,false)) return;
            prefs.edit().putBoolean(id,true).apply();
        } else prefs.edit().remove(id).apply();
        Notification message = new Notification.Builder(app, ALERTS)
                .setSmallIcon(android.R.drawable.stat_notify_chat).setContentTitle("Switchly")
                .setContentText(label).setContentIntent(open(app,id,handoff))
                .setTimeoutAfter(handoff?300000:0)
                .setAutoCancel(true).setVisibility(Notification.VISIBILITY_PRIVATE)
                .setCategory(Notification.CATEGORY_MESSAGE).build();
        NotificationManager manager=app.getSystemService(NotificationManager.class);
        if (handoff) manager.notify(HANDOFF,message);
        else manager.notify(id,1,message);
    }

    @Override public void onCreate() {
        super.onCreate();
        channels(this);
    }

    @Override public int onStartCommand(Intent request,int flags,int startId) {
        if (request != null && STOP.equals(request.getAction())) {
            getSharedPreferences(PREF, MODE_PRIVATE).edit().clear().apply();
            getSystemService(NotificationManager.class).cancelAll();
            stopForeground(STOP_FOREGROUND_REMOVE);
            stopSelf();
            return START_NOT_STICKY;
        }
        PendingIntent stop = PendingIntent.getService(this, 0,
                new Intent(this,TaskService.class).setAction(STOP),PendingIntent.FLAG_IMMUTABLE);
        Notification notification=new Notification.Builder(this,LIVE)
                .setSmallIcon(android.R.drawable.stat_notify_chat).setContentTitle("Switchly")
                .setContentText("正在接收任务提醒").setContentIntent(open(this,null,false))
                .setOngoing(true).setOnlyAlertOnce(true).setCategory(Notification.CATEGORY_SERVICE)
                .addAction(new Notification.Action.Builder(null,"停止",stop).build()).build();
        if (Build.VERSION.SDK_INT>=34) startForeground(ONGOING,notification,ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING);
        else startForeground(ONGOING,notification);
        return START_NOT_STICKY;
    }

    @Override public IBinder onBind(Intent intent) { return null; }
}
