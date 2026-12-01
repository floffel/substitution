package art.substitution.substitution

import android.app.Activity
import android.app.permissionui.LocationButtonClient
import android.app.permissionui.LocationButtonProviderFactory
import android.app.permissionui.LocationButtonRequest
import android.app.permissionui.LocationButtonSession
import android.content.Context
import android.os.IBinder
import android.view.SurfaceControlViewHost
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/** Android 17 is the first release that renders the system location button. */
internal const val LOCATION_BUTTON_API = 37

/** View type registered with Flutter in [MainActivity.configureFlutterEngine]. */
internal const val LOCATION_BUTTON_VIEW_TYPE = "art.substitution/location_button"

/**
 * Hosts the Android location button inside Flutter.
 *
 * Google Play requires apps that target API 37 and only need location for one-time,
 * user-initiated actions to use this button instead of the plain `ACCESS_FINE_LOCATION`
 * permission (see https://developer.android.com/guide/topics/permissions/private-alternatives/location-button).
 * The button itself is drawn by a trusted system process; all we can do is style it and get
 * told whether the user tapped it and granted the session.
 */
class LocationButtonPlatformViewFactory(
    private val messenger: BinaryMessenger,
    private val activity: Activity,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        LocationButtonPlatformView(context, activity, messenger, viewId, args)
}

@RequiresApi(LOCATION_BUTTON_API)
class LocationButtonPlatformView internal constructor(
    private val context: Context,
    private val activity: Activity,
    messenger: BinaryMessenger,
    viewId: Int,
    args: Any?,
) : PlatformView {

    companion object {
        private const val CHANNEL = "art.substitution/location_button"
    }

    private val container = FrameLayout(context)
    private val surfaceView = SurfaceView(context)
    private val events = MethodChannel(messenger, "$CHANNEL/$viewId")
    private val params: Map<*, *> = args as? Map<*, *> ?: emptyMap<Any, Any>()

    private var session: LocationButtonSession? = null
    private var surfacePackage: SurfaceControlViewHost.SurfacePackage? = null
    private var surfaceReady = false
    private var requested = false

    init {
        container.layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT
        )
        container.addView(
            surfaceView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        )

        surfaceView.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                surfaceReady = true
                attachPackage()
            }

            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

            override fun surfaceDestroyed(holder: SurfaceHolder) {
                surfaceReady = false
            }
        })

        // The system renders the button at the exact size we ask for, so the session can only
        // be opened once Flutter has laid the platform view out.
        container.post { openSession() }
    }

    override fun getView(): View = container

    override fun dispose() {
        closeSession()
    }

    private fun openSession() {
        if (requested) return

        val width = container.width
        val height = container.height
        if (width <= 0 || height <= 0) {
            fail("not-laid-out", "The location button view has no size yet.")
            return
        }

        val hostToken: IBinder? = activity.window.decorView.windowToken
        if (hostToken == null) {
            fail("no-host-token", "The activity window is not attached yet.")
            return
        }

        requested = true
        val request = LocationButtonRequest.Builder(
            width,
            height,
            context.resources.configuration
        ).apply {
            intParam("textType")?.let { setTextType(it) }
            intParam("backgroundColor")?.let { setBackgroundColor(it) }
            intParam("textColor")?.let { setTextColor(it) }
            intParam("iconTint")?.let { setIconTint(it) }
            intParam("strokeColor")?.let { setStrokeColor(it) }
            intParam("strokeWidthPx")?.let { setStrokeWidth(it) }
            floatParam("cornerRadiusPx")?.let { setCornerRadius(it) }
            floatParam("pressedCornerRadiusPx")?.let { setPressedCornerRadius(it) }
            intParam("paddingLeftPx")?.let { setPaddingLeft(it) }
            intParam("paddingTopPx")?.let { setPaddingTop(it) }
            intParam("paddingRightPx")?.let { setPaddingRight(it) }
            intParam("paddingBottomPx")?.let { setPaddingBottom(it) }
        }

        try {
            LocationButtonProviderFactory.create(context).openSession(
                activity,
                hostToken,
                activity.display?.displayId ?: 0,
                request.build(),
                ContextCompat.getMainExecutor(context),
                object : LocationButtonClient {
                    override fun onSessionOpened(locationSession: LocationButtonSession) {
                        session = locationSession
                        surfacePackage = locationSession.surfacePackage
                        attachPackage()
                    }

                    override fun onPermissionResult(granted: Boolean) {
                        events.invokeMethod("onPermissionResult", granted)
                    }

                    override fun onSessionError(error: Throwable) {
                        fail("session-error", error.message ?: error.toString())
                    }
                }
            )
        } catch (error: Throwable) {
            requested = false
            fail("unavailable", error.message ?: error.toString())
        }
    }

    private fun attachPackage() {
        val surfacePackage = surfacePackage ?: return
        if (!surfaceReady) return

        try {
            surfaceView.setChildSurfacePackage(surfacePackage)
            events.invokeMethod("onReady", null)
        } catch (error: Throwable) {
            fail("surface-rejected", error.message ?: error.toString())
        }
    }

    private fun closeSession() {
        val session = session ?: return
        this.session = null
        surfacePackage = null
        try {
            session.close()
        } catch (_: Throwable) {
            // The remote session may already be gone; nothing left to release.
        }
    }

    private fun intParam(name: String): Int? = (params[name] as? Number)?.toInt()

    private fun floatParam(name: String): Float? = (params[name] as? Number)?.toFloat()

    private fun fail(code: String, message: String) {
        events.invokeMethod("onError", mapOf("code" to code, "message" to message))
    }
}
