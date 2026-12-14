package com.antonvanke.switchly;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.ImageFormat;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.Image;
import android.media.ImageReader;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.util.Size;
import android.view.Gravity;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.TextView;
import android.widget.Toast;
import com.google.zxing.BinaryBitmap;
import com.google.zxing.PlanarYUVLuminanceSource;
import com.google.zxing.ReaderException;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import java.util.Arrays;
import java.util.Comparator;

public final class ScannerActivity extends Activity implements SurfaceHolder.Callback {
    private FrameLayout viewport;
    private SurfaceView preview;
    private float previewRatio;
    private CameraDevice camera;
    private HandlerThread worker;
    private Handler decoder;
    private ImageReader reader;
    private final QRCodeReader qr = new QRCodeReader();
    private boolean opening;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON | WindowManager.LayoutParams.FLAG_SECURE);
        FrameLayout layout = new FrameLayout(this);
        layout.setBackgroundColor(Color.BLACK);
        layout.setFitsSystemWindows(true);
        viewport = new FrameLayout(this);
        layout.addView(viewport);
        preview = new SurfaceView(this);
        preview.getHolder().addCallback(this);
        viewport.addView(preview);
        viewport.addOnLayoutChangeListener((v, l, t, r, b, oldL, oldT, oldR, oldB) -> resizePreview());

        int inset = Math.round(24 * getResources().getDisplayMetrics().density);
        TextView label = new TextView(this);
        label.setText("扫描 Mac 上的配对码");
        label.setTextColor(Color.WHITE);
        label.setTextSize(18);
        label.setShadowLayer(8, 0, 2, Color.BLACK);
        label.setPadding(inset, inset, inset, inset);
        layout.addView(label, new FrameLayout.LayoutParams(-2, -2, Gravity.TOP | Gravity.CENTER_HORIZONTAL));
        Button cancel = new Button(this);
        cancel.setText("取消");
        cancel.setOnClickListener(v -> finish());
        FrameLayout.LayoutParams position = new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
        position.bottomMargin = inset;
        layout.addView(cancel, position);
        setContentView(layout);
    }

    @Override protected void onResume() {
        super.onResume();
        if (preview.getHolder().getSurface().isValid()) start();
    }

    @Override protected void onPause() {
        stop();
        super.onPause();
    }

    @Override public void surfaceCreated(SurfaceHolder holder) { start(); }
    @Override public void surfaceChanged(SurfaceHolder holder, int format, int w, int h) {}
    @Override public void surfaceDestroyed(SurfaceHolder holder) { stop(); }

    private void resizePreview() {
        if (previewRatio == 0) return;
        int w = viewport.getWidth(), h = viewport.getHeight();
        preview.setLayoutParams(new FrameLayout.LayoutParams(Math.max(w, Math.round(h * previewRatio)),
                Math.max(h, Math.round(w / previewRatio)), Gravity.CENTER));
    }

    private void start() {
        if (opening || camera != null) return;
        CameraManager manager = getSystemService(CameraManager.class);
        try {
            for (String id : manager.getCameraIdList()) {
                CameraCharacteristics info = manager.getCameraCharacteristics(id);
                if (info.get(CameraCharacteristics.LENS_FACING) != CameraCharacteristics.LENS_FACING_BACK) continue;
                StreamConfigurationMap config = info.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
                Size size = Arrays.stream(config.getOutputSizes(ImageFormat.YUV_420_888))
                        .filter(s -> Arrays.asList(config.getOutputSizes(SurfaceHolder.class)).contains(s))
                        .min(Comparator.comparingInt(s -> Math.abs(Math.max(s.getWidth(), s.getHeight()) - 1280)))
                        .orElse(null);
                if (size == null) continue;
                int sensor = info.get(CameraCharacteristics.SENSOR_ORIENTATION);
                int display = getWindowManager().getDefaultDisplay().getRotation() * 90;
                boolean swap = (sensor - display) % 180 != 0;
                float ratio = (float) size.getWidth() / size.getHeight();
                previewRatio = swap ? 1 / ratio : ratio;
                resizePreview();
                preview.getHolder().setFixedSize(size.getWidth(), size.getHeight());
                worker = new HandlerThread("QR");
                worker.start();
                decoder = new Handler(worker.getLooper());
                reader = ImageReader.newInstance(size.getWidth(), size.getHeight(), ImageFormat.YUV_420_888, 2);
                reader.setOnImageAvailableListener(this::decode, decoder);
                boolean autoFocus = Arrays.stream(info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES))
                        .anyMatch(mode -> mode == CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE);
                opening = true;
                manager.openCamera(id, new CameraDevice.StateCallback() {
                    @Override public void onOpened(CameraDevice device) {
                        opening = false;
                        if (reader == null) { device.close(); return; }
                        camera = device;
                        stream(device, autoFocus);
                    }
                    @Override public void onDisconnected(CameraDevice device) { device.close(); unavailable(); }
                    @Override public void onError(CameraDevice device, int reason) { device.close(); unavailable(); }
                }, null);
                return;
            }
        } catch (CameraAccessException | SecurityException e) {
            unavailable();
            return;
        }
        unavailable();
    }

    private void stream(CameraDevice device, boolean autoFocus) {
        Surface display = preview.getHolder().getSurface(), frames = reader.getSurface();
        try {
            CaptureRequest.Builder request = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
            request.addTarget(display);
            request.addTarget(frames);
            if (autoFocus) request.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE);
            device.createCaptureSession(Arrays.asList(display, frames), new CameraCaptureSession.StateCallback() {
                @Override public void onConfigured(CameraCaptureSession session) {
                    if (device != camera) return;
                    try {
                        session.setRepeatingRequest(request.build(), null, null);
                    } catch (CameraAccessException e) { unavailable(); }
                }
                @Override public void onConfigureFailed(CameraCaptureSession session) { unavailable(); }
            }, null);
        } catch (CameraAccessException e) { unavailable(); }
    }

    private void decode(ImageReader source) {
        try (Image image = source.acquireLatestImage()) {
            if (image == null) return;
            Image.Plane plane = image.getPlanes()[0];
            byte[] luminance = new byte[plane.getBuffer().remaining()];
            plane.getBuffer().get(luminance);
            PlanarYUVLuminanceSource y = new PlanarYUVLuminanceSource(luminance,
                    plane.getRowStride(), image.getHeight(), 0, 0, image.getWidth(), image.getHeight(), false);
            String value = qr.decode(new BinaryBitmap(new HybridBinarizer(y))).getText();
            runOnUiThread(() -> {
                if (source != reader || isFinishing()) return;
                if (Pairing.parse(value) == null) {
                    Toast.makeText(this, "请使用 Mac 上的 Switchly 配对码", Toast.LENGTH_SHORT).show();
                } else {
                    setResult(RESULT_OK, new Intent().putExtra("link", value));
                }
                finish();
            });
        } catch (ReaderException noCode) {
            qr.reset();
        }
    }

    private void stop() {
        if (camera != null) { camera.close(); camera = null; }
        if (reader != null) {
            reader.setOnImageAvailableListener(null, null);
            decoder.post(reader::close);
            worker.quitSafely();
            reader = null;
        }
    }

    private void unavailable() {
        Toast.makeText(this, "相机不可用，请粘贴配对链接", Toast.LENGTH_SHORT).show();
        finish();
    }
}
