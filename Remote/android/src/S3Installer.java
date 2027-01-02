package com.antonvanke.switchly;

import android.Manifest;
import android.app.AlertDialog;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothManager;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;
import android.text.InputType;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.ArrayAdapter;
import android.widget.EditText;
import android.widget.TextView;
import android.widget.FrameLayout;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Locale;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.json.JSONObject;

final class S3Installer {
    static final int SAVE = 19, CONNECT = 42;
    static final String NAME = "Switchly-S3.rpk";
    static final String ASSET = "watch/" + NAME;
    private final MainActivity app;
    private final MiLogin mi;
    private boolean choosingCloud, awaitingPermission;
    private Intent fitness;
    private AlertDialog prompt;
    private S3Bluetooth job;
    private boolean busy;
    private int progress = -1;
    private String result = "";

    S3Installer(MainActivity app) {
        this.app = app;
        this.mi = new MiLogin(app, this);
    }

    void refresh() {
        fitness = app.getPackageManager().getLaunchIntentForPackage("com.mi.health");
        if (fitness == null) fitness = app.getPackageManager().getLaunchIntentForPackage("com.xiaomi.wearable");
    }

    boolean installing() { return job != null; }

    String state() {
        return "{fitness:" + (fitness != null) + ",busy:" + (busy || installing() || mi.running())
                + ",synced:" + mi.synced() + ",count:" + mi.count()
                + ",saved:" + (mi.saved.count() > 0) + ",storedCount:" + mi.saved.count()
                + ",storageError:" + mi.saved.failed()
                + ",installing:" + installing() + ",progress:" + progress
                + ",result:" + JSONObject.quote(result) + "}";
    }

    void update(String message) {
        result = message == null ? "操作未完成，请重试" : message;
        app.publishUpdate();
    }

    void resume() { mi.resume(); }

    void login(boolean refresh) {
        if (!busy && !installing() && !awaitingPermission && (prompt == null || !prompt.isShowing()))
            mi.begin(refresh);
    }

    void logout() {
        if (mi.running() || installing()) return;
        mi.close();
        accountClosed(mi.saved.count() > 0 ? "已退出小米账号，本机手表仍可使用" : "已退出小米账号");
    }

    void forgetWatches() {
        if (busy || installing() || mi.running() || awaitingPermission
                || (prompt != null && prompt.isShowing())) return;
        prompt = new AlertDialog.Builder(app).setTitle("移除本地手表？")
                .setMessage("将删除本机保存的所有手表和设备密钥，并退出本次小米登录。手表与小米运动健康的绑定会保留。")
                .setPositiveButton("移除", (d, i) -> {
                    mi.close();
                    choosingCloud = false;
                    mi.saved.clear();
                })
                .setNegativeButton("取消", null).show();
    }

    void accountClosed(String status) {
        if (choosingCloud) {
            awaitingPermission = false;
            if (prompt != null) { prompt.dismiss(); prompt = null; }
        }
        choosingCloud = false;
        if (!installing()) update(status);
    }

    void devices() {
        if (!busy && !installing() && !awaitingPermission && (prompt == null || !prompt.isShowing()))
            mi.openPicker();
    }

    void chooseWatches() { choose(true); }

    void install() { choose(false); }

    private void choose(boolean cloud) {
        if (busy || installing() || mi.running() || awaitingPermission || (prompt != null && prompt.isShowing())) return;
        if (!cloud) mi.releasePicker();
        choosingCloud = cloud;
        if (Build.VERSION.SDK_INT >= 31 && app.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)
                != PackageManager.PERMISSION_GRANTED) {
            awaitingPermission = true;
            app.requestPermissions(new String[]{Manifest.permission.BLUETOOTH_CONNECT}, CONNECT);
            return;
        }
        try {
            BluetoothManager manager = app.getSystemService(BluetoothManager.class);
            BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
            if (adapter == null) { mi.releasePicker(); update("这台手机不支持蓝牙"); return; }
            if (!adapter.isEnabled()) { settings("请先打开手机蓝牙"); return; }
            if (cloud) { chooseSynced(adapter); return; }
            ArrayList<BluetoothDevice> devices = new ArrayList<>();
            ArrayList<String> names = new ArrayList<>();
            for (BluetoothDevice device : adapter.getBondedDevices()) {
                if (device.getType() == BluetoothDevice.DEVICE_TYPE_LE) continue;
                String name = device.getName();
                if (name == null || name.isEmpty()) name = "蓝牙设备";
                String address = device.getAddress();
                int pos = name.toLowerCase(Locale.ROOT).contains("s3") ? 0 : devices.size();
                devices.add(pos, device);
                names.add(pos, name + "  ·  " + address.substring(address.length() - 5));
            }
            if (devices.isEmpty()) { settings("没有已配对的经典蓝牙设备。请确认手表已与本机配对，保留小米运动健康绑定。"); return; }
            prompt = new AlertDialog.Builder(app).setTitle("选择已配对的 Xiaomi Watch S3")
                    .setItems(names.toArray(new String[0]), (d, i) -> authorize(devices.get(i), names.get(i)))
                    .setNeutralButton("蓝牙设置", (d, i) -> bluetoothSettings())
                    .setNegativeButton("取消", null).show();
        } catch (SecurityException denied) {
            permissionResult(false);
        }
    }

    private void chooseSynced(BluetoothAdapter adapter) {
        S3DeviceList list = mi.watches();
        if (list == null) return;
        Map<String, BluetoothDevice> paired = new HashMap<>();
        for (BluetoothDevice device : adapter.getBondedDevices()) {
            if (device.getType() != BluetoothDevice.DEVICE_TYPE_LE) paired.put(device.getAddress(), device);
        }
        List<S3DeviceList.Entry> entries = new ArrayList<>(list.entries());
        entries.sort((a, b) -> Boolean.compare(b.authorized() && paired.containsKey(b.address),
                                               a.authorized() && paired.containsKey(a.address)));
        ArrayAdapter<S3DeviceList.Entry> rows = new ArrayAdapter<S3DeviceList.Entry>(
                app, android.R.layout.simple_list_item_2, android.R.id.text1, entries) {
            @Override public View getView(int position, View convertView, ViewGroup parent) {
                View row = convertView != null ? convertView : app.getLayoutInflater()
                        .inflate(android.R.layout.simple_list_item_2, parent, false);
                S3DeviceList.Entry watch = entries.get(position);
                TextView name = row.findViewById(android.R.id.text1);
                TextView detail = row.findViewById(android.R.id.text2);
                boolean bonded = paired.containsKey(watch.address);
                String state = !watch.authorized() ? "未获授权" : bonded ? "已配对" : "本机未配对";
                int unit = Math.round(app.getResources().getDisplayMetrics().density * 4);
                row.setPadding(6 * unit, 2 * unit, 6 * unit, 2 * unit);
                name.setText(watch.name);
                name.setTextSize(16);
                detail.setText(watch.address + "  ·  " + state);
                detail.setTextSize(14);
                detail.setTextColor(bonded && watch.authorized() ? 0xff007e72 : 0xff656b72);
                return row;
            }
        };
        prompt = new AlertDialog.Builder(app).setTitle("选择手表安装 Switchly")
                .setAdapter(rows, (d, i) -> {
                    if (mi.watches() != list) return;
                    S3DeviceList.Entry watch = entries.get(i);
                    BluetoothDevice device = paired.get(watch.address);
                    if (!watch.authorized()) {
                        mi.releasePicker();
                        update("小米账号未提供这块表的安装授权，请核对绑定账号并重新同步");
                    } else if (device == null) {
                        settings("这块手表尚未在本机配对。请先在小米运动健康确认绑定，在蓝牙设置中检查配对。");
                    } else {
                        confirmWatch(list, watch, device);
                    }
                })
                .setNegativeButton("取消", (d, i) -> mi.releasePicker())
                .setOnCancelListener(d -> mi.releasePicker()).show();
    }

    private void confirmWatch(S3DeviceList list, S3DeviceList.Entry watch, BluetoothDevice device) {
        prompt = new AlertDialog.Builder(app)
                .setTitle(watch.name + "  ·  " + watch.address.substring(watch.address.length() - 5))
                .setMessage("将安装 Switchly " + BuildInfo.VERSION
                        + "。请先同步数据，暂时断开小米运动健康的连接，保留绑定。")
                .setPositiveButton("开始安装", (d, i) -> {
                    if (mi.watches() != list) return;
                    try {
                        if (!watch.address.equals(device.getAddress()) || device.getBondState() != BluetoothDevice.BOND_BONDED) {
                            mi.releasePicker();
                            update("蓝牙配对已变化，请重新选择手表");
                            return;
                        }
                    } catch (SecurityException denied) { permissionResult(false); return; }
                    byte[] key = watch.takeKey();
                    if (key == null) { update("请重新同步手表"); return; }
                    start(device, key);
                })
                .setNegativeButton("取消", (d, i) -> mi.releasePicker())
                .setOnCancelListener(d -> mi.releasePicker()).show();
    }

    private void bluetoothSettings() {
        try { app.startActivity(new Intent(Settings.ACTION_BLUETOOTH_SETTINGS)); }
        catch (ActivityNotFoundException e) { update("请打开手机蓝牙设置"); }
    }

    private void settings(String message) {
        mi.releasePicker();
        prompt = new AlertDialog.Builder(app).setTitle("连接手表").setMessage(message)
                .setPositiveButton("蓝牙设置", (d, i) -> bluetoothSettings())
                .setNegativeButton("取消", null).show();
    }

    void permissionResult(boolean granted) {
        boolean requested = awaitingPermission;
        awaitingPermission = false;
        if (granted) {
            if (!requested) return;
            if (choosingCloud) devices(); else install();
            return;
        }
        mi.releasePicker();
        prompt = new AlertDialog.Builder(app).setTitle("需要附近设备权限")
                .setMessage("允许后，Switchly 才能连接已配对的手表。")
                .setPositiveButton("打开设置", (d, i) -> app.showPermissions())
                .setNegativeButton("取消", null).show();
    }

    private void authorize(BluetoothDevice device, String name) {
        EditText field = new EditText(app);
        field.setSingleLine(true);
        field.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        field.setImeOptions(EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING | EditorInfo.IME_ACTION_DONE);
        field.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        field.setSaveEnabled(false);
        field.setHint("AuthKey · 32 位十六进制");
        FrameLayout content = new FrameLayout(app);
        int inset = Math.round(app.getResources().getDisplayMetrics().density * 22);
        content.setPadding(inset, inset / 2, inset, 0);
        content.addView(field, FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT);
        AlertDialog dialog = new AlertDialog.Builder(app).setTitle(name)
                .setMessage("请输入这块手表的设备授权密钥，仅用于本次连接。请先同步数据，暂时断开小米运动健康的连接，保留绑定。")
                .setView(content).setPositiveButton("开始安装", null).setNegativeButton("取消", null).create();
        prompt = dialog;
        dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        dialog.setOnDismissListener(d -> {
            field.getText().clear();
            if (prompt == dialog) prompt = null;
        });
        dialog.show();
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
            byte[] key = S3Auth.parseKey(field.getText());
            if (key == null) { field.setError("请输入这块手表的 32 位 AuthKey"); return; }
            field.getText().clear();
            field.clearFocus();
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(false);
            dialog.setCancelable(false);
            dialog.getButton(AlertDialog.BUTTON_NEGATIVE).setEnabled(false);
            // Finish the secure keyboard session before returning to the progress sheet.
            boolean hiding = app.getSystemService(InputMethodManager.class)
                    .hideSoftInputFromWindow(field.getWindowToken(), 0);
            app.getWindow().getDecorView().postDelayed(() -> {
                if (!dialog.isShowing() || app.isDestroyed() || app.isFinishing()) {
                    Arrays.fill(key, (byte)0);
                    return;
                }
                dialog.dismiss();
                start(device, key);
            }, hiding ? 300 : 0);
        });
        field.setOnEditorActionListener((v, action, event) -> {
            if (action != EditorInfo.IME_ACTION_DONE) return false;
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).performClick();
            return true;
        });
    }

    private void start(BluetoothDevice device, byte[] key) {
        mi.close();
        prompt = null;
        choosingCloud = false;
        job = new S3Bluetooth(app, this, device, key);
        app.getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        app.installingS3(true);
        update("正在连接手表…");
        job.start();
    }

    void report(S3Bluetooth source, int percent, String message, boolean done) {
        if (job != source) return;
        if (done) {
            job = null;
            app.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            app.installingS3(false);
        }
        progress = percent;
        update(message);
    }

    void cancel() {
        if (job == null) return;
        S3Bluetooth current = job;
        current.cancel();
        report(current, -1, current.sent ? "已停止等待，请在手表上查看安装结果" : "已取消本次连接", true);
    }

    void close() {
        mi.saved.detach();
        mi.close();
        choosingCloud = false;
        awaitingPermission = false;
        if (prompt != null) { prompt.dismiss(); prompt = null; }
        if (job != null) {
            job.cancel();
            app.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
            job = null;
            progress = -1;
            result = "";
        }
    }

    void save() {
        if (busy || installing() || mi.running()) return;
        Intent picker = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("application/octet-stream").putExtra(Intent.EXTRA_TITLE, NAME);
        try { app.startActivityForResult(picker, SAVE); }
        catch (ActivityNotFoundException error) { update("未找到文件选择器"); }
    }

    void write(Uri uri) {
        if (uri == null || !"content".equals(uri.getScheme())) return;
        busy = true;
        update("正在保存安装包");
        new Thread(() -> {
            try (InputStream input = app.getAssets().open(ASSET);
                 OutputStream output = app.getContentResolver().openOutputStream(uri, "wt")) {
                if (output == null) throw new IOException();
                byte[] buffer = new byte[8192];
                int count;
                while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
            } catch (IOException | SecurityException error) {
                app.runOnUiThread(() -> { busy = false; update("保存失败，请重新选择位置"); });
                return;
            }
            app.runOnUiThread(() -> { busy = false; update("已保存 " + NAME); });
        }, "Switchly-S3-export").start();
    }

    void openFitness() {
        refresh();
        if (fitness != null) {
            try { app.startActivity(fitness); return; }
            catch (ActivityNotFoundException | SecurityException ignored) {}
        }
        update("请在手机上打开小米运动健康");
    }
}
