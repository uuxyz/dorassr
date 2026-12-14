package org.ippclub.dorassr;

import android.graphics.ImageFormat;
import android.graphics.Rect;
import android.graphics.SurfaceTexture;
import android.graphics.YuvImage;
import android.hardware.Camera;
import android.os.Handler;
import android.os.HandlerThread;
import java.io.ByteArrayOutputStream;

/** One capture session. Camera work stays off the UI and Dora logic threads. */
@SuppressWarnings("deprecation")
public final class CameraInput {
    private final HandlerThread thread = new HandlerThread("Dora camera");
    private final Handler worker;
    private final boolean front;
    private Camera camera;
    private SurfaceTexture surface;
    private byte[] latest;
    private boolean closed;
    private boolean requested = true;
    private long timestamp;
    private int width, height, rotation;
    public volatile String state = "opening";

    CameraInput(boolean front) {
        this.front = front;
        thread.start();
        worker = new Handler(thread.getLooper());
    }

    void start() {
        worker.post(() -> {
            synchronized (this) { if (closed) return; }
            try {
                Camera.CameraInfo info = new Camera.CameraInfo();
                int id = 0;
                int facing = front ? Camera.CameraInfo.CAMERA_FACING_FRONT : Camera.CameraInfo.CAMERA_FACING_BACK;
                while (id < Camera.getNumberOfCameras()) {
                    Camera.getCameraInfo(id, info);
                    if (info.facing == facing) break;
                    id++;
                }
                if (id == Camera.getNumberOfCameras()) { finish("unavailable"); return; }
                rotation = info.orientation;
                camera = Camera.open(id);
                Camera.Parameters p = camera.getParameters();
                Camera.Size best = null;
                for (Camera.Size size : p.getSupportedPreviewSizes()) {
                    if (best == null || Math.abs((long)size.width * size.height - 640*480)
                            < Math.abs((long)best.width * best.height - 640*480)) best = size;
                }
                if (best == null) { finish("no preview format"); return; }
                width = best.width; height = best.height;
                p.setPreviewSize(width, height);
                p.setPreviewFormat(ImageFormat.NV21);
                java.util.List<String> focusModes = p.getSupportedFocusModes();
                if (focusModes != null && focusModes.contains(Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE)) {
                    p.setFocusMode(Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE);
                }
                camera.setParameters(p);
                surface = new SurfaceTexture(false);
                camera.setPreviewTexture(surface);
                camera.setPreviewCallback((bytes, source) -> {
                    synchronized (this) { if (closed || !requested) return; requested = false; }
                    try {
                        ByteArrayOutputStream output = new ByteArrayOutputStream();
                        YuvImage image = new YuvImage(bytes, ImageFormat.NV21, width, height, null);
                        if (!image.compressToJpeg(new Rect(0,0,width,height), 75, output)) {
                            finish("JPEG encoding failed"); return;
                        }
                        synchronized (this) {
                            if (!closed) { latest = output.toByteArray(); timestamp = android.os.SystemClock.elapsedRealtimeNanos()/1000; }
                        }
                    } catch (RuntimeException e) { finish("invalid camera frame"); }
                });
                camera.setErrorCallback((code, source) -> finish("camera error " + code));
                camera.startPreview();
                synchronized (this) { if (!closed) state = "running"; }
            } catch (Exception error) { finish("camera open failed: " + error.getMessage()); }
        });
    }

    public synchronized byte[] read(long[] info) {
        byte[] frame = latest;
        latest = null;
        if (frame != null) {
            info[0]=width; info[1]=height; info[2]=rotation; info[3]=timestamp;
        }
        requested = true;
        return frame;
    }

    synchronized void finish(String reason) {
        if (closed) return;
        closed = true;
        state = reason;
        latest = null;
        worker.post(() -> {
            try { if (camera != null) camera.release(); }
            finally {
                if (surface != null) surface.release();
                thread.quitSafely();
            }
        });
    }

    public void close() { finish("closed"); }
}
