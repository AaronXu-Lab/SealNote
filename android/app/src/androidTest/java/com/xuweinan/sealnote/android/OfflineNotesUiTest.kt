package com.xuweinan.sealnote.android

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasContentDescription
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
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.performScrollTo
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class OfflineNotesUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test
    fun autoSavesCopiesFindsTrashesAndRestoresWithoutGoogle() {
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        compose.waitUntil(10_000) {
            compose.onAllNodes(hasText("Choose folder") or hasContentDescription("New note"), useUnmergedTree = true)
                .fetchSemanticsNodes().isNotEmpty()
        }
        if (compose.onAllNodes(hasText("Choose folder")).fetchSemanticsNodes().isNotEmpty()) {
            compose.onNodeWithText("Connect Google Drive").assertIsDisplayed()
            compose.onNodeWithText("Choose folder").performClick()
            device.wait(Until.findObject(By.desc("New folder")), 5_000).click()
            device.wait(Until.findObject(By.clazz("android.widget.EditText")), 5_000).text =
                "SealNoteTest" + System.nanoTime()
            device.wait(Until.findObject(By.text("OK")), 5_000).click()
            device.wait(Until.findObject(By.text("USE THIS FOLDER")), 5_000).click()
            device.wait(Until.findObject(By.text("ALLOW")), 5_000).click()
        }
        val title = "Offline test " + System.nanoTime()
        val body = "Automatically saved text."
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasContentDescription("New note"), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
        val app = compose.activity.application as SealNoteApplication
        val initial = app.folderVault.snapshot.value.notes.size
        compose.onNodeWithContentDescription("New note", useUnmergedTree = true).performClick()
        compose.onNode(hasSetTextAction()).performTextInput("   ")
        compose.onNodeWithContentDescription("Close").performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasContentDescription("New note")).fetchSemanticsNodes().isNotEmpty()
        }
        check(initial == app.folderVault.snapshot.value.notes.size)
        compose.onNodeWithContentDescription("New note", useUnmergedTree = true).performClick()
        compose.onNodeWithText("Preview").assertDoesNotExist()
        compose.onNodeWithText("Edit").assertDoesNotExist()
        compose.onNodeWithText("Save").assertDoesNotExist()
        compose.onNode(hasSetTextAction()).assertIsFocused().performTextInput("# $title\n\n$body")
        compose.waitUntil(5_000) {
            app.folderVault.snapshot.value.notes.any { it.latest.title == title }
        }
        compose.onNodeWithContentDescription("Copy note text").performClick()
        compose.onNode(hasSetTextAction()).performTextReplacement("# $title\n\nFinal change")
        compose.onNodeWithContentDescription("Close").performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText(title)).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("Final change").assertDoesNotExist()
        compose.onNodeWithContentDescription("Actions for $title").performClick()
        compose.onNodeWithText("Edit note").performClick()
        compose.onNodeWithContentDescription("Close").performClick()
        compose.runOnIdle {
            val note = app.folderVault.snapshot.value.notes.single { it.latest.title == title }
            check(!note.conflicted && note.latest.body!!.endsWith("Final change"))
        }
        compose.onNode(hasSetTextAction()).performTextReplacement("no such note " + System.nanoTime())
        compose.onNodeWithText("No matching notes").assertIsDisplayed()
        compose.onNode(hasSetTextAction()).performTextReplacement(title.substringAfterLast(' '))
        compose.onNodeWithText(title).performClick()

        compose.onNodeWithContentDescription("More actions").performClick()
        compose.onNodeWithText("Delete note").performClick()
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithContentDescription("More actions").performClick()
        compose.onNodeWithText("Delete note").performClick()
        compose.onNodeWithText("Delete").performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("No matching notes")).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithContentDescription("Settings").performClick()
        compose.onNodeWithText("Trash", useUnmergedTree = true).performClick()
        compose.onNodeWithText(title).performClick()
        compose.onNodeWithText("Restore note").performClick()
        compose.onNodeWithText("Restore").performClick()
        compose.waitUntil(5_000) {
            compose.onAllNodes(hasText("Trash is empty")).fetchSemanticsNodes().isNotEmpty()
        }

        compose.onNodeWithContentDescription("Back").performClick()
        compose.onNodeWithContentDescription("Settings").performClick()
        compose.onNodeWithText("Connect Google Drive").assertIsDisplayed()
        compose.onNodeWithText("Sync is off.").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Font size").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Line height").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Hide notes in recent apps").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Cyan").performScrollTo().performClick()
        compose.onNodeWithText("Pink").performScrollTo().performClick()
    }
}
