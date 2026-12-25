package flutter.overlay.window.flutter_overlay_window;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.app.PendingIntent;
import android.graphics.Point;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.util.DisplayMetrics;
import android.util.Log;
import android.util.TypedValue;
import android.view.Display;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import androidx.core.app.NotificationCompat;

import java.util.HashMap;
import java.util.Map;
import java.util.Timer;
import java.util.TimerTask;

import io.flutter.embedding.android.FlutterTextureView;
import io.flutter.embedding.android.FlutterView;
import io.flutter.FlutterInjector;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineCache;
import io.flutter.embedding.engine.FlutterEngineGroup;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.BasicMessageChannel;
import io.flutter.plugin.common.JSONMessageCodec;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.Result;

import java.util.concurrent.atomic.AtomicBoolean;

public class OverlayService extends Service implements View.OnTouchListener {
    private static void debugLog(Context context, String tag, String msg) {
        if ((context.getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0) {
            Log.d(tag, msg);
        }
    }

    private final int DEFAULT_NAV_BAR_HEIGHT_DP = 48;
    private final int DEFAULT_STATUS_BAR_HEIGHT_DP = 25;

    private Integer mStatusBarHeight = -1;
    private Integer mNavigationBarHeight = -1;
    private Resources mResources;

    public static final String INTENT_EXTRA_HIDDEN = "hidden";

    /// Lets the host app restyle the foreground notification (channel,
    /// actions, text) without this library knowing the app's classes.
    public interface NotificationDecorator {
        /// Main thread. [args] is the last map the overlay isolate sent with
        /// `updateNotification`, never null here.
        void decorate(Context context, NotificationCompat.Builder builder, Map<String, Object> args);
    }

    public static volatile NotificationDecorator notificationDecorator;

    private static OverlayService instance;
    public static boolean isRunning = false;
    @Nullable
    private Map<String, Object> notificationArgs;
    private WindowManager windowManager = null;
    private FlutterView flutterView;
    private MethodChannel flutterChannel;
    private BasicMessageChannel<Object> overlayMessageChannel;
    @Nullable
    private Result pendingCloseResult;
    private int clickableFlag = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE | WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE |
            WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN;

    /// Hidden = the window stays attached (the engine keeps rendering and the
    /// foreground notification stays put) but is 1x1px, fully transparent and
    /// untouchable. The visible size/flags/alpha are parked here meanwhile.
    private boolean windowHidden = false;
    private int visibleWidth;
    private int visibleHeight;
    private int visibleFlags;
    private float visibleAlpha = 1f;

    private Handler mAnimationHandler = new Handler();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private float lastX, lastY;
    private int lastYPosition;
    private boolean dragging;
    /// 20dp — must stay at or above Flutter's kTouchSlop (18dp). The old
    /// 20 *physical* pixel threshold (~7dp on S24 Ultra) stole taps and
    /// left GestureBinding waiting for an UP that native then consumed.
    private static final float DRAG_SLOP_DP = 20f;
    private float cachedDragSlopPx = -1f;
    private boolean flutterPointerCancelled;
    private static final float MAXIMUM_OPACITY_ALLOWED_FOR_S_AND_HIGHER = 0.8f;
    private Point szWindow = new Point();
    private Timer mTrayAnimationTimer;
    private TrayAnimationTimerTask mTrayTimerTask;

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    /**
     * Asks the overlay isolate to persist pending counter deltas, then stops
     * this service. Never blocks the main thread (a latch would deadlock the
     * Flutter reply). Completes [result] from onDestroy after teardown.
     */
    public static void flushThenStop(@NonNull Result result) {
        OverlayService service = instance;
        if (service == null) {
            result.success(false);
            return;
        }
        if (service.pendingCloseResult != null) {
            result.success(false);
            return;
        }
        service.pendingCloseResult = result;
        service.flushPendingCountersThen(new Runnable() {
            @Override
            public void run() {
                service.stopSelf();
            }
        });
    }

    /** Completes closeOverlay only after the old view and engine are gone. */
    private void completePendingClose() {
        Result result = pendingCloseResult;
        pendingCloseResult = null;
        if (result != null) {
            result.success(true);
        }
    }

    private void flushPendingCountersThen(@NonNull Runnable after) {
        final BasicMessageChannel<Object> channel = overlayMessageChannel;
        final AtomicBoolean done = new AtomicBoolean(false);
        final Runnable finish = new Runnable() {
            @Override
            public void run() {
                if (!done.compareAndSet(false, true)) return;
                after.run();
            }
        };
        if (channel == null) {
            finish.run();
            return;
        }
        // Cap wait so a wedged isolate cannot leave closeOverlay hanging.
        mainHandler.postDelayed(finish, 1500);
        try {
            Map<String, Object> msg = new HashMap<>();
            msg.put("action", "flush_counters");
            channel.send(msg, new BasicMessageChannel.Reply<Object>() {
                @Override
                public void reply(@Nullable Object reply) {
                    mainHandler.removeCallbacks(finish);
                    finish.run();
                }
            });
        } catch (Exception e) {
            Log.e("OverLay", "flush before stop failed", e);
            mainHandler.removeCallbacks(finish);
            finish.run();
        }
    }

    @RequiresApi(api = Build.VERSION_CODES.M)
    @Override
    public void onDestroy() {
        debugLog(this, "OverLay", "Destroying the overlay window service");
        if (windowManager != null) {
            try {
                if (flutterView != null) {
                    windowManager.removeView(flutterView);
                    flutterView.detachFromFlutterEngine();
                }
            } catch (Exception e) {
                Log.e("OverLay", "failed to remove overlay view", e);
            }
            windowManager = null;
            flutterView = null;
        }
        isRunning = false;
        NotificationManager notificationManager = (NotificationManager) getApplicationContext().getSystemService(Context.NOTIFICATION_SERVICE);
        if (notificationManager != null) {
            notificationManager.cancel(OverlayConstants.NOTIFICATION_ID);
        }
        instance = null;
        cancelTrayAnimation();

        // Destroy the cached overlay engine so a close/reopen is a true
        // isolate restart. A hung Future queue or a stuck GestureBinding
        // pointer survives a FlutterView detach if the engine is reused.
        FlutterEngine engine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);
        if (engine != null) {
            try {
                engine.getLifecycleChannel().appIsPaused();
            } catch (Exception ignored) {
            }
            FlutterEngineCache.getInstance().remove(OverlayConstants.CACHED_TAG);
            try {
                engine.destroy();
            } catch (Exception e) {
                Log.e("OverLay", "failed to destroy overlay engine", e);
            }
        }
        flutterChannel = null;
        overlayMessageChannel = null;
        // stopSelf() only requests teardown. Waiting until here prevents a
        // close -> reopen settings change from attaching a new view to the
        // old engine while this onDestroy is still dismantling it.
        completePendingClose();
        super.onDestroy();
    }

    @RequiresApi(api = Build.VERSION_CODES.JELLY_BEAN_MR1)
    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        // START_STICKY restarts deliver a NULL intent, and WindowSetup's
        // static config did not survive process death anyway — a blind
        // restart cannot restore the pill. Stop cleanly; the user re-opens
        // from the app. This also breaks the NPE -> restart -> NPE loop.
        if (intent == null) {
            stopSelf();
            return START_NOT_STICKY;
        }
        mResources = getApplicationContext().getResources();
        int startX = intent.getIntExtra("startX", OverlayConstants.DEFAULT_XY);
        int startY = intent.getIntExtra("startY", OverlayConstants.DEFAULT_XY);
        if (windowManager != null) {
            // showOverlay while a window is attached: swap the view in place.
            // No stopSelf() here; it would queue onDestroy right after this
            // call and tear down the view (and engine) attached below.
            cancelTrayAnimation();
            try {
                windowManager.removeView(flutterView);
                flutterView.detachFromFlutterEngine();
            } catch (Exception e) {
                Log.e("OverLay", "failed to remove previous overlay view", e);
            }
            windowManager = null;
            flutterView = null;
        }
        isRunning = true;
        debugLog(this, "onStartCommand", "Service started");
        FlutterEngine engine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);
        engine.getLifecycleChannel().appIsResumed();
        flutterView = new FlutterView(getApplicationContext(), new FlutterTextureView(getApplicationContext()));
        flutterView.attachToFlutterEngine(FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG));
        flutterView.setFitsSystemWindows(true);
        flutterView.setFocusable(true);
        flutterView.setFocusableInTouchMode(true);
        flutterView.setBackgroundColor(Color.TRANSPARENT);
        flutterChannel.setMethodCallHandler((call, result) -> {
            if (call.method.equals("updateFlag")) {
                Object flag = call.argument("flag");
                if (flag == null) {
                    result.error("bad_args", "updateFlag needs flag", null);
                    return;
                }
                updateOverlayFlag(result, flag.toString());
            } else if (call.method.equals("updateOverlayPosition")) {
                Integer x = intArgument(call.argument("x"));
                Integer y = intArgument(call.argument("y"));
                if (x == null || y == null) {
                    result.error("bad_args", "updateOverlayPosition needs x and y", null);
                    return;
                }
                moveOverlay(x, y, result);
            } else if (call.method.equals("resizeOverlay")) {
                Integer width = intArgument(call.argument("width"));
                Integer height = intArgument(call.argument("height"));
                Object enableDragArg = call.argument("enableDrag");
                Boolean enableDrag = enableDragArg instanceof Boolean ? (Boolean) enableDragArg : null;
                if (width == null || height == null) {
                    result.error("bad_args", "resizeOverlay needs width and height", null);
                    return;
                }
                resizeOverlay(width, height, enableDrag, result);
            } else if (call.method.equals("updateNotification")) {
                Object args = call.arguments();
                updateNotification(args instanceof Map ? (Map<String, Object>) args : null, result);
            } else if (call.method.equals("setWindowHidden")) {
                Object hiddenArg = call.argument("hidden");
                Boolean hidden = hiddenArg instanceof Boolean ? (Boolean) hiddenArg : null;
                if (hidden == null) {
                    result.error("bad_args", "setWindowHidden needs hidden", null);
                    return;
                }
                setWindowHidden(hidden, result);
            } else {
                // Without a reply the Dart Future never completes.
                result.notImplemented();
            }
        });
        // Pill → home. WindowSetup.messenger is the main engine's channel
        // (the overlay plugin must not claim it). Reply immediately: the
        // Dart send is fire-and-forget, and a missing reply hangs the Future.
        overlayMessageChannel.setMessageHandler((message, reply) -> {
            try {
                BasicMessageChannel<Object> mainMessenger = WindowSetup.messenger;
                if (mainMessenger != null) {
                    mainMessenger.send(message);
                }
            } catch (Exception e) {
                Log.e("OverLay", "forward to main failed", e);
            }
            reply.reply(null);
        });
        windowManager = (WindowManager) getSystemService(WINDOW_SERVICE);

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.HONEYCOMB) {
            windowManager.getDefaultDisplay().getSize(szWindow);
        } else {
            DisplayMetrics displaymetrics = new DisplayMetrics();
            windowManager.getDefaultDisplay().getMetrics(displaymetrics);
            int w = displaymetrics.widthPixels;
            int h = displaymetrics.heightPixels;
            szWindow.set(w, h);
        }
        int dx = startX == OverlayConstants.DEFAULT_XY ? 0 : startX;
        int dy = startY == OverlayConstants.DEFAULT_XY ? -statusBarHeightPx() : startY;
        int layoutWidth = resolveOverlayWidth(WindowSetup.width);
        int layoutHeight = resolveOverlayHeight(WindowSetup.height);
        WindowManager.LayoutParams params = new WindowManager.LayoutParams(
                layoutWidth,
                layoutHeight,
                0,
                -statusBarHeightPx(),
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O ? WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY : WindowManager.LayoutParams.TYPE_PHONE,
                WindowSetup.flag | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                        | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                        | WindowManager.LayoutParams.FLAG_LAYOUT_INSET_DECOR
                        | WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
                PixelFormat.TRANSLUCENT
        );
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && WindowSetup.flag == clickableFlag) {
            params.alpha = MAXIMUM_OPACITY_ALLOWED_FOR_S_AND_HIGHER;
        }
        params.gravity = WindowSetup.gravity;
        windowHidden = false;
        if (intent.getBooleanExtra(INTENT_EXTRA_HIDDEN, false)) {
            applyHidden(params);
        }
        flutterView.setOnTouchListener(this);
        windowManager.addView(flutterView, params);
        moveOverlay(dx, dy, null);
        return START_NOT_STICKY;
    }


    @RequiresApi(api = Build.VERSION_CODES.JELLY_BEAN_MR1)
    private int screenHeight() {
        Display display = windowManager.getDefaultDisplay();
        DisplayMetrics dm = new DisplayMetrics();
        display.getRealMetrics(dm);
        return inPortrait() ?
                dm.heightPixels + statusBarHeightPx() + navigationBarHeightPx()
                :
                dm.heightPixels + statusBarHeightPx();
    }

    private int statusBarHeightPx() {
        if (mStatusBarHeight == -1) {
            int statusBarHeightId = mResources.getIdentifier("status_bar_height", "dimen", "android");

            if (statusBarHeightId > 0) {
                mStatusBarHeight = mResources.getDimensionPixelSize(statusBarHeightId);
            } else {
                mStatusBarHeight = dpToPx(DEFAULT_STATUS_BAR_HEIGHT_DP);
            }
        }

        return mStatusBarHeight;
    }

    int navigationBarHeightPx() {
        if (mNavigationBarHeight == -1) {
            int navBarHeightId = mResources.getIdentifier("navigation_bar_height", "dimen", "android");

            if (navBarHeightId > 0) {
                mNavigationBarHeight = mResources.getDimensionPixelSize(navBarHeightId);
            } else {
                mNavigationBarHeight = dpToPx(DEFAULT_NAV_BAR_HEIGHT_DP);
            }
        }

        return mNavigationBarHeight;
    }


    private void updateOverlayFlag(MethodChannel.Result result, String flag) {
        if (windowManager != null) {
            WindowSetup.setFlag(flag);
            int flags = WindowSetup.flag | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS |
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN |
                    WindowManager.LayoutParams.FLAG_LAYOUT_INSET_DECOR | WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED;
            float alpha = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && WindowSetup.flag == clickableFlag
                    ? MAXIMUM_OPACITY_ALLOWED_FOR_S_AND_HIGHER
                    : 1;
            if (windowHidden) {
                visibleFlags = flags;
                visibleAlpha = alpha;
                result.success(true);
                return;
            }
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            params.flags = flags;
            params.alpha = alpha;
            windowManager.updateViewLayout(flutterView, params);
            result.success(true);
        } else {
            result.success(false);
        }
    }

    /// Resizes the window itself (not just the drawn widget) so the area the
    /// pill no longer covers passes touches through. The top-left corner stays
    /// put, then the rect is clamped so a pill expanded from a bubble parked
    /// at the right/bottom edge stays fully on screen. `enableDrag` null keeps
    /// the current drag setting.
    private void resizeOverlay(int widthDp, int heightDp, @Nullable Boolean enableDrag, MethodChannel.Result result) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(() -> resizeOverlay(widthDp, heightDp, enableDrag, result));
            return;
        }
        // A hidden window has no visible rect to anchor on; the caller shows
        // it first, then resizes.
        if (windowManager == null || flutterView == null || windowHidden) {
            result.success(false);
            return;
        }
        try {
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            int oldWidth = params.width >= 0 ? params.width : flutterView.getWidth();
            int oldHeight = params.height >= 0 ? params.height : flutterView.getHeight();
            int newWidth = resolveOverlayWidth(widthDp);
            int newHeight = resolveOverlayHeight(heightDp);

            DisplayMetrics dm = new DisplayMetrics();
            windowManager.getDefaultDisplay().getRealMetrics(dm);
            int hGravity = WindowSetup.gravity & Gravity.HORIZONTAL_GRAVITY_MASK;
            int vGravity = WindowSetup.gravity & Gravity.VERTICAL_GRAVITY_MASK;

            // MATCH_PARENT (-1) has no corner to anchor; leave that axis alone.
            if (newWidth >= 0 && oldWidth >= 0) {
                int screenW = dm.widthPixels;
                int left = leadingEdge(hGravity, Gravity.LEFT, Gravity.RIGHT, params.x, oldWidth, screenW);
                left = clamp(left, 0, Math.max(0, screenW - newWidth));
                params.x = offsetForLeadingEdge(hGravity, Gravity.LEFT, Gravity.RIGHT, left, newWidth, screenW);
            }
            if (newHeight >= 0 && oldHeight >= 0) {
                int screenH = dm.heightPixels;
                int top = leadingEdge(vGravity, Gravity.TOP, Gravity.BOTTOM, params.y, oldHeight, screenH);
                top = clamp(top, 0, Math.max(0, screenH - newHeight));
                params.y = offsetForLeadingEdge(vGravity, Gravity.TOP, Gravity.BOTTOM, top, newHeight, screenH);
            }

            params.width = newWidth;
            params.height = newHeight;
            if (enableDrag != null) {
                WindowSetup.enableDrag = enableDrag;
            }
            windowManager.updateViewLayout(flutterView, params);
            debugLog(this, "OverLay", "resize " + newWidth + "x" + newHeight + " at " + params.x + "," + params.y);
            result.success(true);
        } catch (Exception e) {
            Log.e("OverLay", "resizeOverlay failed", e);
            result.success(false);
        }
    }

    /// Shrinks [params] to an invisible, touch-through 1x1px window and parks
    /// the visible values. x/y stay, so showing again lands in the same spot.
    private void applyHidden(WindowManager.LayoutParams params) {
        visibleWidth = params.width;
        visibleHeight = params.height;
        visibleFlags = params.flags;
        visibleAlpha = params.alpha;
        params.width = 1;
        params.height = 1;
        params.flags = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                | WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                | WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED;
        params.alpha = 0f;
        windowHidden = true;
    }

    /// Idempotent. Showing restores the size the window had when it was
    /// hidden; the overlay isolate resizes afterwards if its state changed.
    private void setWindowHidden(boolean hidden, MethodChannel.Result result) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(() -> setWindowHidden(hidden, result));
            return;
        }
        if (windowManager == null || flutterView == null) {
            result.success(false);
            return;
        }
        if (hidden == windowHidden) {
            result.success(true);
            return;
        }
        try {
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            if (hidden) {
                applyHidden(params);
            } else {
                params.width = visibleWidth;
                params.height = visibleHeight;
                params.flags = visibleFlags;
                params.alpha = visibleAlpha;
                windowHidden = false;
            }
            windowManager.updateViewLayout(flutterView, params);
            debugLog(this, "OverLay", hidden ? "window hidden" : "window shown");
            result.success(true);
        } catch (Exception e) {
            Log.e("OverLay", "setWindowHidden failed", e);
            result.success(false);
        }
    }

    /// Screen coordinate of the window's left (or top) edge for one axis.
    /// `x`/`y` in LayoutParams are offsets from the gravity edge, not from 0.
    private static int leadingEdge(int axisGravity, int startGravity, int endGravity,
                                   int offset, int size, int screen) {
        if (axisGravity == startGravity) return offset;
        if (axisGravity == endGravity) return screen - offset - size;
        return (screen - size) / 2 + offset;
    }

    private static int offsetForLeadingEdge(int axisGravity, int startGravity, int endGravity,
                                            int edge, int size, int screen) {
        if (axisGravity == startGravity) return edge;
        if (axisGravity == endGravity) return screen - edge - size;
        return edge - (screen - size) / 2;
    }

    private static int clamp(int value, int min, int max) {
        return Math.max(min, Math.min(max, value));
    }

    private void moveOverlay(int x, int y, MethodChannel.Result result) {
        if (windowManager != null) {
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            params.x = (x == -1999 || x == -1) ? -1 : dpToPx(x);
            params.y = dpToPx(y);
            windowManager.updateViewLayout(flutterView, params);
            if (result != null)
                result.success(true);
        } else {
            if (result != null)
                result.success(false);
        }
    }


    public static Map<String, Double> getCurrentPosition() {
        if (instance != null && instance.flutterView != null) {
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) instance.flutterView.getLayoutParams();
            Map<String, Double> position = new HashMap<>();
            position.put("x", instance.pxToDp(params.x));
            position.put("y", instance.pxToDp(params.y));
            return position;
        }
        return null;
    }

    public static boolean moveOverlay(int x, int y) {
        if (instance != null && instance.flutterView != null) {
            if (instance.windowManager != null) {
                WindowManager.LayoutParams params = (WindowManager.LayoutParams) instance.flutterView.getLayoutParams();
                params.x = (x == -1999 || x == -1) ? -1 : instance.dpToPx(x);
                params.y = instance.dpToPx(y);
                instance.windowManager.updateViewLayout(instance.flutterView, params);
                return true;
            } else {
                return false;
            }
        } else {
            return false;
        }
    }


    @Override
    public void onCreate() {
        // Get the cached FlutterEngine
        FlutterEngine flutterEngine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);

        if (flutterEngine == null) {
            // Handle the error if engine is not found
            Log.e("OverlayService", "Flutter engine not found, hence creating new flutter engine");
            DartExecutor.DartEntrypoint entryPoint = new DartExecutor.DartEntrypoint(
                FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                "overlayMain"
            );  // "overlayMain" is custom entry point

            // automaticallyRegisterPlugins=false so GeneratedPluginRegistrant
            // does not load url_launcher/share_plus/wakelock into this isolate.
            // createAndRunEngine() would execute Dart before we can add plugins;
            // overlayMain immediately uses path_provider and shared_preferences,
            // so construct the engine, register, then run the entrypoint.
            FlutterEngineGroup.Options options = new FlutterEngineGroup.Options(this)
                    .setDartEntrypoint(entryPoint)
                    .setAutomaticallyRegisterPlugins(false);
            flutterEngine = new FlutterEngine(
                    this,
                    /* dartVmArgs */ null,
                    options.getAutomaticallyRegisterPlugins());
            registerOverlayPlugins(flutterEngine);
            flutterEngine.getDartExecutor().executeDartEntrypoint(options.getDartEntrypoint());

            // Cache the created FlutterEngine for future use
            FlutterEngineCache.getInstance().put(OverlayConstants.CACHED_TAG, flutterEngine);
        }

        // Create the MethodChannel with the properly initialized FlutterEngine
        if (flutterEngine != null) {
            flutterChannel = new MethodChannel(flutterEngine.getDartExecutor(), OverlayConstants.OVERLAY_TAG);
            overlayMessageChannel = new BasicMessageChannel(flutterEngine.getDartExecutor(), OverlayConstants.MESSENGER_TAG, JSONMessageCodec.INSTANCE);
        }

        createNotificationChannel();
        startForeground(OverlayConstants.NOTIFICATION_ID, buildNotification());
        instance = this;
    }

    private Notification buildNotification() {
        NotificationCompat.Builder builder = new NotificationCompat.Builder(this, OverlayConstants.CHANNEL_ID)
                .setContentTitle(WindowSetup.overlayTitle)
                .setContentText(WindowSetup.overlayContent)
                // Monochrome vector: a full-colour launcher mipmap renders as
                // a solid blob in the status bar.
                .setSmallIcon(R.drawable.notification_icon)
                .setVisibility(WindowSetup.notificationVisibility);
        PendingIntent contentIntent = launchPendingIntent();
        if (contentIntent != null) {
            builder.setContentIntent(contentIntent);
        }
        Map<String, Object> args = notificationArgs;
        NotificationDecorator decorator = notificationDecorator;
        if (args != null && decorator != null) {
            try {
                decorator.decorate(this, builder, args);
            } catch (Exception e) {
                Log.e("OverLay", "notification decorator failed", e);
            }
        }
        return builder.build();
    }

    /// Tapping the plain notification opens the host app's launcher
    /// activity. Always immutable: nothing may fill in this intent.
    @Nullable
    private PendingIntent launchPendingIntent() {
        try {
            Intent launch = getPackageManager().getLaunchIntentForPackage(getPackageName());
            if (launch == null) {
                return null;
            }
            return PendingIntent.getActivity(this, 0, launch,
                    PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        } catch (Exception e) {
            Log.e("OverLay", "notification content intent failed", e);
            return null;
        }
    }

    /// Re-posts the foreground notification under the same id, so the
    /// service stays in the foreground. [args] null restores the plain one.
    private void updateNotification(@Nullable Map<String, Object> args, MethodChannel.Result result) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(() -> updateNotification(args, result));
            return;
        }
        if (!isRunning) {
            result.success(false);
            return;
        }
        try {
            notificationArgs = args;
            NotificationManager manager = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);
            manager.notify(OverlayConstants.NOTIFICATION_ID, buildNotification());
            result.success(true);
        } catch (Exception e) {
            Log.e("OverLay", "updateNotification failed", e);
            result.success(false);
        }
    }

    // Overlay isolate only needs window IPC, prefs, and path_provider.
    // path_provider_android is JNI-backed (no FlutterPlugin class), so we
    // register JniPlugin + JniFlutterPlugin instead of PathProviderPlugin.
    private static void registerOverlayPlugins(FlutterEngine engine) {
        // Keep WindowSetup.messenger pointing at the main engine. This
        // plugin's onAttachedToEngine would otherwise steal it.
        WindowSetup.suppressMessengerClaim = true;
        try {
            String[] pluginClasses = new String[] {
                "flutter.overlay.window.flutter_overlay_window.FlutterOverlayWindowPlugin",
                "io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin",
                "com.github.dart_lang.jni.JniPlugin",
                "com.github.dart_lang.jni_flutter.JniFlutterPlugin",
            };
            for (int i = 0; i < pluginClasses.length; i++) {
                String className = pluginClasses[i];
                try {
                    Class<?> clazz = Class.forName(className);
                    Object plugin = clazz.getDeclaredConstructor().newInstance();
                    engine.getPlugins().add((FlutterPlugin) plugin);
                } catch (Exception e) {
                    Log.e("OverlayService", "Failed to register overlay plugin " + className, e);
                }
            }
        } finally {
            WindowSetup.suppressMessengerClaim = false;
        }
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel serviceChannel = new NotificationChannel(
                    OverlayConstants.CHANNEL_ID,
                    "Foreground Service Channel",
                    NotificationManager.IMPORTANCE_LOW
            );
            NotificationManager manager = getSystemService(NotificationManager.class);
            assert manager != null;
            manager.createNotificationChannel(serviceChannel);
        }
    }

    /// Channel ints arrive as Integer, or Long when large; null otherwise.
    @Nullable
    private static Integer intArgument(@Nullable Object value) {
        return value instanceof Number ? ((Number) value).intValue() : null;
    }

    private int dpToPx(int dp) {
        return (int) TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP,
                Float.parseFloat(dp + ""), mResources.getDisplayMetrics());
    }

    private int resolveOverlayWidth(int width) {
        if (width == -1 || width == -1999) {
            return -1;
        }
        return dpToPx(width);
    }

    private int resolveOverlayHeight(int height) {
        if (height == -1999) {
            return screenHeight();
        }
        if (height == -1) {
            return -1;
        }
        return dpToPx(height);
    }

    private double pxToDp(int px) {
        return (double) px / mResources.getDisplayMetrics().density;
    }

    private boolean inPortrait() {
        return mResources.getConfiguration().orientation == Configuration.ORIENTATION_PORTRAIT;
    }

    private float dragSlopPx() {
        if (cachedDragSlopPx < 0f) {
            cachedDragSlopPx = TypedValue.applyDimension(
                    TypedValue.COMPLEX_UNIT_DIP,
                    DRAG_SLOP_DP,
                    mResources.getDisplayMetrics());
        }
        return cachedDragSlopPx;
    }

    /// Deliver ACTION_CANCEL through View.onTouchEvent so the OnTouchListener
    /// is not re-entered. Flutter's GestureBinding then releases the pointer
    /// instead of waiting forever for an UP native is about to consume.
    private void cancelFlutterPointer(View view, MotionEvent event) {
        if (flutterPointerCancelled) return;
        flutterPointerCancelled = true;
        debugLog(this, "OverLay", "touch CANCEL -> Flutter (drag take-over)");
        MotionEvent cancel = MotionEvent.obtain(event);
        cancel.setAction(MotionEvent.ACTION_CANCEL);
        try {
            view.onTouchEvent(cancel);
        } catch (Exception e) {
            Log.e("OverLay", "failed to cancel Flutter pointer", e);
        } finally {
            cancel.recycle();
        }
    }

    @Override
    public boolean onTouch(View view, MotionEvent event) {
        if (windowManager != null && WindowSetup.enableDrag) {
            WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();
            switch (event.getAction()) {
                case MotionEvent.ACTION_DOWN:
                    dragging = false;
                    flutterPointerCancelled = false;
                    lastX = event.getRawX();
                    lastY = event.getRawY();
                    debugLog(this, "OverLay", "touch DOWN");
                    // Let Flutter see DOWN so a stationary press can still
                    // register as a button tap.
                    return false;
                case MotionEvent.ACTION_MOVE:
                    float dx = event.getRawX() - lastX;
                    float dy = event.getRawY() - lastY;
                    float slop = dragSlopPx();
                    // Under slop: Flutter keeps the stream (tap / long-hold).
                    // Past slop: cancel Flutter first, then native-drag the
                    // window so the pointer cannot get stuck in GestureBinding.
                    if (!dragging && dx * dx + dy * dy < slop * slop) {
                        return false;
                    }
                    if (!dragging) {
                        debugLog(this, "OverLay", "touch MOVE drag-start slopPx=" + slop);
                        cancelFlutterPointer(view, event);
                    }
                    lastX = event.getRawX();
                    lastY = event.getRawY();
                    boolean invertX = WindowSetup.gravity == (Gravity.TOP | Gravity.RIGHT)
                            || WindowSetup.gravity == (Gravity.CENTER | Gravity.RIGHT)
                            || WindowSetup.gravity == (Gravity.BOTTOM | Gravity.RIGHT);
                    boolean invertY = WindowSetup.gravity == (Gravity.BOTTOM | Gravity.LEFT)
                            || WindowSetup.gravity == Gravity.BOTTOM
                            || WindowSetup.gravity == (Gravity.BOTTOM | Gravity.RIGHT);
                    int xx = params.x + ((int) dx * (invertX ? -1 : 1));
                    int yy = params.y + ((int) dy * (invertY ? -1 : 1));
                    params.x = xx;
                    params.y = yy;
                    if (windowManager != null) {
                        windowManager.updateViewLayout(flutterView, params);
                    }
                    dragging = true;
                    return true;
                case MotionEvent.ACTION_UP:
                    debugLog(this, "OverLay", "touch UP dragging=" + dragging);
                    return finishTouch(params, true);
                case MotionEvent.ACTION_CANCEL:
                    debugLog(this, "OverLay", "touch CANCEL dragging=" + dragging);
                    if (!flutterPointerCancelled) {
                        // System interrupted the gesture (incoming call, etc.)
                        // before native drag took over — let Flutter see it.
                        dragging = false;
                        flutterPointerCancelled = false;
                        return false;
                    }
                    return finishTouch(params, false);
                default:
                    return false;
            }
        }
        return false;
    }

    private boolean finishTouch(WindowManager.LayoutParams params, boolean snapToGravity) {
        lastYPosition = params.y;
        boolean wasDragging = dragging;
        dragging = false;
        flutterPointerCancelled = false;
        if (snapToGravity && !WindowSetup.positionGravity.equals("none")) {
            if (windowManager == null) return wasDragging;
            windowManager.updateViewLayout(flutterView, params);
            cancelTrayAnimation();
            mTrayTimerTask = new TrayAnimationTimerTask();
            mTrayAnimationTimer = new Timer();
            mTrayAnimationTimer.schedule(mTrayTimerTask, 0, 25);
        }
        // Consume UP after a drag so Flutter does not fire a tap (it already
        // received ACTION_CANCEL at drag-start).
        return wasDragging;
    }

    private void cancelTrayAnimation() {
        if (mTrayTimerTask != null) {
            mTrayTimerTask.cancel();
            mTrayTimerTask = null;
        }
        if (mTrayAnimationTimer != null) {
            mTrayAnimationTimer.cancel();
            mTrayAnimationTimer.purge();
            mTrayAnimationTimer = null;
        }
    }

    private class TrayAnimationTimerTask extends TimerTask {
        int mDestX;
        int mDestY;
        WindowManager.LayoutParams params = (WindowManager.LayoutParams) flutterView.getLayoutParams();

        public TrayAnimationTimerTask() {
            super();
            mDestY = lastYPosition;
            switch (WindowSetup.positionGravity) {
                case "auto":
                    mDestX = (params.x + (flutterView.getWidth() / 2)) <= szWindow.x / 2 ? 0 : szWindow.x - flutterView.getWidth();
                    return;
                case "left":
                    mDestX = 0;
                    return;
                case "right":
                    mDestX = szWindow.x - flutterView.getWidth();
                    return;
                default:
                    mDestX = params.x;
                    mDestY = params.y;
                    break;
            }
        }

        @Override
        public void run() {
            mAnimationHandler.post(() -> {
                params.x = (2 * (params.x - mDestX)) / 3 + mDestX;
                params.y = (2 * (params.y - mDestY)) / 3 + mDestY;
                if (windowManager != null) {
                    windowManager.updateViewLayout(flutterView, params);
                }
                if (Math.abs(params.x - mDestX) < 2 && Math.abs(params.y - mDestY) < 2) {
                    TrayAnimationTimerTask.this.cancel();
                    if (mTrayAnimationTimer != null) {
                        mTrayAnimationTimer.cancel();
                        mTrayAnimationTimer.purge();
                        mTrayAnimationTimer = null;
                    }
                }
            });
        }
    }


}
