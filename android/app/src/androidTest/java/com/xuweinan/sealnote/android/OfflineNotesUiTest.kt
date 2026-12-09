package com.xuweinan.sealnote.android

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class OfflineNotesUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test
    fun createsPreviewsFindsTrashesAndRestoresANoteWithoutGoogle() {
        val title = "Offline test " + System.nanoTime()
        val body = "This line is rendered in preview."
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("New note"), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("New note", useUnmergedTree = true).performClick()
        compose.onNode(hasSetTextAction()).performTextInput("# $title\n\n$body")
        compose.onNodeWithText("Save").performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText(title)).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("Preview", useUnmergedTree = true).performClick()
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        assertTrue(device.wait(Until.hasObject(By.textContains(body)), 5_000))

        compose.onNodeWithContentDescription("Back").performClick()
        compose.onNode(hasSetTextAction()).performTextReplacement("no such note " + System.nanoTime())
        compose.onNodeWithText("No matching notes").assertIsDisplayed()
        compose.onNode(hasSetTextAction()).performTextReplacement(title.substringAfterLast(' '))
        compose.onNodeWithText(title).performClick()

        compose.onNodeWithContentDescription("More actions").performClick()
        compose.onNodeWithText("Move to Trash").performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("No matching notes")).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("Trash", useUnmergedTree = true).performClick()
        compose.onNodeWithText(title).performClick()
        compose.onNodeWithText("Restore note").performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("Trash is empty")).fetchSemanticsNodes().isNotEmpty()
        }

        compose.onNodeWithContentDescription("Settings").performClick()
        compose.onNodeWithText("Connect Google Drive").assertIsDisplayed()
        compose.onNodeWithText("Sync is off.").assertIsDisplayed()
    }
}
