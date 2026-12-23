package com.goal.finance

import android.content.pm.ActivityInfo

internal object DeviceOrientationPolicy {
    const val TABLET_MIN_SMALLEST_WIDTH_DP = 600

    fun isTabletClass(smallestScreenWidthDp: Int): Boolean =
        smallestScreenWidthDp >= TABLET_MIN_SMALLEST_WIDTH_DP

    fun requestedOrientation(smallestScreenWidthDp: Int): Int =
        if (isTabletClass(smallestScreenWidthDp)) {
            ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE
        } else {
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
}
