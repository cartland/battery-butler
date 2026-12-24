package com.chriscartland.batterybutler.datalocal.preferences

import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.PosixFilePermissions
import kotlin.io.path.createDirectory
import kotlin.io.path.exists
import kotlin.io.path.readText
import kotlin.io.path.writeText
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class DesktopPreferencesFileTest {
    private val root = Files.createTempDirectory("desktop-preferences-test")
    private val directory = root.resolve("data/BatteryButler")
    private val legacyDirectory = root.resolve("tmp").createDirectory()
    private val legacyFile = legacyDirectory.resolve(PREFERENCES_FILE_NAME)

    @AfterTest
    fun tearDown() {
        root.toFile().deleteRecursively()
    }

    @Test
    fun `folder is readable only by its owner`() {
        // Pre-create it with open permissions, as an existing folder might have.
        Files.createDirectories(directory)
        if (!supportsPosix()) return
        Files.setPosixFilePermissions(directory, PosixFilePermissions.fromString("rwxr-xr-x"))

        DesktopPreferencesFile.resolve(directory, legacyDirectory)

        assertEquals("rwx------", PosixFilePermissions.toString(Files.getPosixFilePermissions(directory)))
    }

    @Test
    fun `file from the temp directory is moved so the user stays signed in`() {
        legacyFile.writeText("old")

        val file = DesktopPreferencesFile.resolve(directory, legacyDirectory)

        assertEquals("old", file.readText())
        assertFalse(legacyFile.exists(), "The token must not stay behind in the temp directory")
    }

    @Test
    fun `file in the temp directory never replaces current preferences`() {
        DesktopPreferencesFile.resolve(directory, legacyDirectory).writeText("current")
        legacyFile.writeText("old")

        assertEquals("current", DesktopPreferencesFile.resolve(directory, legacyDirectory).readText())
    }

    @Test
    fun `link in the temp directory is ignored`() {
        if (!supportsPosix()) return
        val target = root.resolve("planted").also { it.writeText("planted") }
        Files.createSymbolicLink(legacyFile, target)

        assertFalse(DesktopPreferencesFile.resolve(directory, legacyDirectory).exists())
        assertTrue(target.exists())
    }

    @Test
    fun `default folder follows each platform's convention`() {
        val home = Path.of("/home/me")

        fun folder(
            osName: String,
            environment: Map<String, String> = emptyMap(),
        ) = DesktopPreferencesFile.defaultDirectory(osName, home, environment::get)

        assertEquals(home.resolve("Library/Application Support/BatteryButler"), folder("Mac OS X"))
        assertEquals(home.resolve("AppData/Roaming/BatteryButler"), folder("Windows 11"))
        assertEquals(home.resolve(".local/share/BatteryButler"), folder("Linux"))
        assertEquals(home.resolve(".local/share/BatteryButler"), folder("Linux", mapOf("XDG_DATA_HOME" to "relative")))
    }

    private fun supportsPosix(): Boolean = "posix" in root.fileSystem.supportedFileAttributeViews()
}
