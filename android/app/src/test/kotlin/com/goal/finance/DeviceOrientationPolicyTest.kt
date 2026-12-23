package com.goal.finance

import android.content.pm.ActivityInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceOrientationPolicyTest {
    @Test
    fun phoneClassBelow600dpUsesPortrait() {
        assertFalse(DeviceOrientationPolicy.isTabletClass(599))
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT,
            DeviceOrientationPolicy.requestedOrientation(599)
        )
    }

    @Test
    fun tabletClassAt600dpUsesUserLandscape() {
        assertTrue(DeviceOrientationPolicy.isTabletClass(600))
        assertEquals(
            ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE,
            DeviceOrientationPolicy.requestedOrientation(600)
        )
    }
}
