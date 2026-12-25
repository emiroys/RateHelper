package flutter.overlay.window.flutter_overlay_window;

import android.app.Activity;
import android.app.NotificationManager;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;
import android.service.notification.StatusBarNotification;
import android.util.Log;
import android.view.WindowManager;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import androidx.core.app.NotificationManagerCompat;

import java.util.Map;

import io.flutter.FlutterInjector;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineCache;
import io.flutter.embedding.engine.FlutterEngineGroup;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.BasicMessageChannel;
import io.flutter.plugin.common.JSONMessageCodec;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;
import io.flutter.plugin.common.PluginRegistry;

public class FlutterOverlayWindowPlugin implements
        FlutterPlugin, ActivityAware, BasicMessageChannel.MessageHandler, MethodCallHandler,
        PluginRegistry.ActivityResultListener {

    private MethodChannel channel;
    private Context context;
    private Activity mActivity;
    private BasicMessageChannel<Object> messenger;
    /// True only for the main-engine plugin, which owns [WindowSetup.messenger].
    private boolean ownsWindowMessenger = false;
    private ActivityPluginBinding activityBinding;
    /// Only [requestPermission] parks a Result here — other methods must not
    /// overwrite it or an Activity result would complete the wrong call.
    private Result pendingPermissionResult;
    final int REQUEST_CODE_FOR_OVERLAY_PERMISSION = 1248;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding flutterPluginBinding) {
        this.context = flutterPluginBinding.getApplicationContext();
        channel = new MethodChannel(flutterPluginBinding.getBinaryMessenger(), OverlayConstants.CHANNEL_TAG);
        channel.setMethodCallHandler(this);

        messenger = new BasicMessageChannel(flutterPluginBinding.getBinaryMessenger(), OverlayConstants.MESSENGER_TAG,
                JSONMessageCodec.INSTANCE);
        messenger.setMessageHandler(this);

        // The overlay engine registers this same plugin. It must not replace
        // the main engine's messenger: OverlayService forwards pill taps to
        // WindowSetup.messenger, and a stolen reference loops them back into
        // the overlay isolate. Home then updates only on the next resume.
        if (!WindowSetup.suppressMessengerClaim) {
            WindowSetup.messenger = messenger;
            ownsWindowMessenger = true;
        }
    }

    @RequiresApi(api = Build.VERSION_CODES.N)
    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull Result result) {
        if (call.method.equals("checkPermission")) {
            result.success(checkOverlayPermission());
        } else if (call.method.equals("requestPermission")) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                if (mActivity == null) {
                    result.error("NO_ACTIVITY", "overlay permission requires an Activity", null);
                    return;
                }
                pendingPermissionResult = result;
                Intent intent = new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION);
                intent.setData(Uri.parse("package:" + mActivity.getPackageName()));
                mActivity.startActivityForResult(intent, REQUEST_CODE_FOR_OVERLAY_PERMISSION);
            } else {
                result.success(true);
            }
        } else if (call.method.equals("showOverlay")) {
            if (!checkOverlayPermission()) {
                result.error("PERMISSION", "overlay permission is not enabled", null);
                return;
            }
            // Every argument is optional on this side: a missing or mistyped
            // one falls back to the Dart default instead of an unboxing NPE.
            Integer height = intArgument(call.argument("height"));
            Integer width = intArgument(call.argument("width"));
            String alignment = stringArgument(call.argument("alignment"));
            String flag = stringArgument(call.argument("flag"));
            String overlayTitle = stringArgument(call.argument("overlayTitle"));
            String overlayContent = stringArgument(call.argument("overlayContent"));
            String notificationVisibility = stringArgument(call.argument("notificationVisibility"));
            boolean enableDrag = Boolean.TRUE.equals(call.argument("enableDrag"));
            String positionGravity = stringArgument(call.argument("positionGravity"));
            Object startPositionArg = call.argument("startPosition");
            int startX = OverlayConstants.DEFAULT_XY;
            int startY = OverlayConstants.DEFAULT_XY;
            if (startPositionArg instanceof Map) {
                Map<?, ?> startPosition = (Map<?, ?>) startPositionArg;
                Integer x = intArgument(startPosition.get("x"));
                Integer y = intArgument(startPosition.get("y"));
                if (x != null) startX = x;
                if (y != null) startY = y;
            }

            WindowSetup.width = width != null ? width : -1;
            WindowSetup.height = height != null ? height : -1;
            WindowSetup.enableDrag = enableDrag;
            WindowSetup.setGravityFromAlignment(alignment != null ? alignment : "center");
            WindowSetup.setFlag(flag != null ? flag : "flagNotFocusable");
            WindowSetup.overlayTitle = overlayTitle != null ? overlayTitle : WindowSetup.overlayTitle;
            WindowSetup.overlayContent = overlayContent == null ? "" : overlayContent;
            WindowSetup.positionGravity = positionGravity != null ? positionGravity : "none";
            WindowSetup.setNotificationVisibility(
                    notificationVisibility != null ? notificationVisibility : "visibilityPrivate");

            final Intent intent = new Intent(context, OverlayService.class);
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            intent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
            intent.putExtra("startX", startX);
            intent.putExtra("startY", startY);
            intent.putExtra(OverlayService.INTENT_EXTRA_HIDDEN, Boolean.TRUE.equals(call.argument("hidden")));
            context.startService(intent);
            result.success(null);
        } else if (call.method.equals("isOverlayActive")) {
            result.success(OverlayService.isRunning);
            return;
        } else if (call.method.equals("moveOverlay")) {
            Integer x = intArgument(call.argument("x"));
            Integer y = intArgument(call.argument("y"));
            if (x == null || y == null) {
                result.error("bad_args", "moveOverlay needs x and y", null);
                return;
            }
            result.success(OverlayService.moveOverlay(x, y));
        } else if (call.method.equals("getOverlayPosition")) {
            result.success(OverlayService.getCurrentPosition());
        } else if (call.method.equals("closeOverlay")) {
            if (OverlayService.isRunning) {
                // Flush pending overlay deltas before the engine dies; the
                // reply completes [result] so Dart awaits a durable close.
                OverlayService.flushThenStop(result);
            } else {
                result.success(false);
            }
            return;
        } else {
            result.notImplemented();
        }

    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        if (channel != null) {
            channel.setMethodCallHandler(null);
            channel = null;
        }
        if (messenger != null) {
            messenger.setMessageHandler(null);
            messenger = null;
        }
        // The overlay engine is destroyed on pill close. Only the main
        // engine's plugin may drop the shared messenger; otherwise the next
        // pill open has no path back to a still-living home isolate.
        if (ownsWindowMessenger) {
            WindowSetup.messenger = null;
            ownsWindowMessenger = false;
        }
    }

    @Override
    public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
        activityBinding = binding;
        mActivity = binding.getActivity();
        binding.addActivityResultListener(this);
        // Eager engine creation removed: Engine will be created lazily when the
        // overlay is actually shown, saving RAM & battery for sessions where
        // the user never opens it.
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
        if (activityBinding != null) {
            activityBinding.removeActivityResultListener(this);
            activityBinding = null;
        }
        mActivity = null;
    }

    @Override
    public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) {
        activityBinding = binding;
        mActivity = binding.getActivity();
        binding.addActivityResultListener(this);
    }

    @Override
    public void onDetachedFromActivity() {
        if (activityBinding != null) {
            activityBinding.removeActivityResultListener(this);
            activityBinding = null;
        }
        mActivity = null;
    }

    @Override
    public void onMessage(@Nullable Object message, @NonNull BasicMessageChannel.Reply reply) {
        FlutterEngine engine = FlutterEngineCache.getInstance().get(OverlayConstants.CACHED_TAG);
        if (engine == null) {
            reply.reply(null);
            return;
        }
        BasicMessageChannel overlayMessageChannel = new BasicMessageChannel(
                engine.getDartExecutor(),
                OverlayConstants.MESSENGER_TAG, JSONMessageCodec.INSTANCE);
        overlayMessageChannel.send(message, reply);
    }

    /// Channel ints arrive as Integer, or Long when large; null otherwise.
    @Nullable
    private static Integer intArgument(@Nullable Object value) {
        return value instanceof Number ? ((Number) value).intValue() : null;
    }

    @Nullable
    private static String stringArgument(@Nullable Object value) {
        return value instanceof String ? (String) value : null;
    }

    private boolean checkOverlayPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            return Settings.canDrawOverlays(context);
        }
        return true;
    }

    @Override
    public boolean onActivityResult(int requestCode, int resultCode, Intent data) {
        if (requestCode == REQUEST_CODE_FOR_OVERLAY_PERMISSION) {
            Result pending = pendingPermissionResult;
            pendingPermissionResult = null;
            if (pending != null) {
                pending.success(checkOverlayPermission());
            }
            return true;
        }
        return false;
    }

}
