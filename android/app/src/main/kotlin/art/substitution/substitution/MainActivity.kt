package art.substitution.substitution

import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        private const val CHANNEL = "art.substitution/local_network"
        private const val REQUEST_CODE_LOCAL_NETWORK = 0x5017

        private const val LOCATION_BUTTON_CHANNEL = "art.substitution/location_button"

        private const val ACCESS_FINE_LOCATION = "android.permission.ACCESS_FINE_LOCATION"

        // Android 17 (API 37) enforces this permission for local-area-network traffic. It is
        // spelled out instead of referenced as a constant so the file also compiles against
        // older compile SDKs.
        // https://developer.android.com/about/versions/17/behavior-changes-17
        private const val ACCESS_LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"

        // Local network protection ships with Android 16 (API 36); on anything older the
        // permission does not exist and LAN traffic is unrestricted anyway.
        private const val LOCAL_NETWORK_PROTECTION_API = 36
    }

    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isGranted" -> result.success(hasLocalNetworkPermission())
                    "request" -> {
                        if (hasLocalNetworkPermission()) {
                            result.success(true)
                        } else {
                            pendingResult = result
                            requestPermissions(
                                arrayOf(ACCESS_LOCAL_NETWORK),
                                REQUEST_CODE_LOCAL_NETWORK
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LOCATION_BUTTON_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(isLocationButtonSupported())
                "isPreciseGranted" -> result.success(isPreciseLocationGranted())
                else -> result.notImplemented()
            }
        }

        flutterEngine.platformViewsController.registry.registerViewFactory(
            LOCATION_BUTTON_VIEW_TYPE,
            LocationButtonPlatformViewFactory(
                flutterEngine.dartExecutor.binaryMessenger,
                this
            )
        )
    }

    /**
     * Whether the system location button can be rendered here.
     *
     * Only the platform version decides: `USE_LOCATION_BUTTON` is a normal permission that the
     * manifest declares, so probing it would only hide the button on devices that predate the
     * permission definition. [LocationButtonPlatformView] reports the real failure instead.
     */
    private fun isLocationButtonSupported(): Boolean =
        Build.VERSION.SDK_INT >= LOCATION_BUTTON_API

    /**
     * Whether the button already handed us precise location for this session.
     *
     * `geolocator` reports a coarse-only grant as "while in use", which would quietly downgrade
     * the shared pin to city level, so the fine permission is inspected directly.
     */
    private fun isPreciseLocationGranted(): Boolean =
        Build.VERSION.SDK_INT >= LOCATION_BUTTON_API &&
            ContextCompat.checkSelfPermission(
                this,
                ACCESS_FINE_LOCATION
            ) == PackageManager.PERMISSION_GRANTED

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_CODE_LOCAL_NETWORK) return

        val result = pendingResult
        pendingResult = null
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        result?.success(granted)
    }

    private fun hasLocalNetworkPermission(): Boolean {
        if (Build.VERSION.SDK_INT < LOCAL_NETWORK_PROTECTION_API) return true
        return ContextCompat.checkSelfPermission(this, ACCESS_LOCAL_NETWORK) ==
            PackageManager.PERMISSION_GRANTED
    }

    override fun onDestroy() {
        pendingResult = null
        super.onDestroy()
    }
}
