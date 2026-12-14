package com.xuweinan.sealnote.android

import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.drawable.AdaptiveIconDrawable
import android.graphics.drawable.Drawable
import android.os.Build
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertTrue
import org.junit.Test

class LauncherIconTest {
    @Test fun adaptiveLayersFollowThemeAndStayInsideSafeCircle() {
        val app = InstrumentationRegistry.getInstrumentation().targetContext
        for (night in listOf(false, true)) {
            val config = Configuration(app.resources.configuration)
            val mode = if (night) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO
            config.uiMode = (config.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or mode
            val context = app.createConfigurationContext(config)
            val icon = context.getDrawable(app.applicationInfo.icon) as AdaptiveIconDrawable
            val background = render(icon.background, 108).getPixel(54, 54)
            assertTrue(if (night) Color.red(background) < 45 else Color.red(background) > 230)
            for (size in listOf(108, 162, 216, 324, 432)) {
                checkCircle(icon.foreground, size)
                if (Build.VERSION.SDK_INT >= 33) checkCircle(checkNotNull(icon.monochrome), size)
            }
        }
    }

    private fun render(layer: Drawable, size: Int): Bitmap {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        layer.setBounds(0, 0, size, size)
        layer.draw(Canvas(bitmap))
        return bitmap
    }

    private fun checkCircle(layer: Drawable, size: Int) {
        val bitmap = render(layer, size)
        var visible = 0
        for (y in 0 until size) for (x in 0 until size) {
            if (Color.alpha(bitmap.getPixel(x, y)) == 0) continue
            visible++
            val dx = x + .5 - size / 2
            val dy = y + .5 - size / 2
            assertTrue(dx * dx + dy * dy <= size * size / 9.0)
        }
        assertTrue(visible > 0)
    }
}
