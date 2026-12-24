package com.chriscartland.batterybutler.datalocal.preferences

import java.io.IOException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.nio.file.attribute.PosixFileAttributeView
import java.nio.file.attribute.PosixFilePermissions

/**
 * Locates the desktop preferences file, which holds the sign-in token.
 *
 * It lives in a folder only the current user can open. It used to live in the system temp
 * directory, which other users of the same computer can read on Linux.
 */
internal object DesktopPreferencesFile {
    private const val APP_FOLDER = "BatteryButler"

    /** Returns the preferences file, first moving in the one an older version left in [legacyDirectory]. */
    fun resolve(
        directory: Path = defaultDirectory(),
        legacyDirectory: Path = Path.of(System.getProperty("java.io.tmpdir")),
    ): Path {
        createPrivateDirectory(directory)
        val file = directory.resolve(PREFERENCES_FILE_NAME)
        val legacyFile = legacyDirectory.resolve(PREFERENCES_FILE_NAME)
        if (!Files.exists(file) && isOwnFile(legacyFile, directory)) {
            try {
                Files.move(legacyFile, file, REPLACE_EXISTING)
            } catch (_: IOException) {
                // Start with empty preferences: the user signs in again.
                Files.deleteIfExists(file)
            }
        }
        return file
    }

    fun defaultDirectory(
        osName: String = System.getProperty("os.name"),
        userHome: Path = Path.of(System.getProperty("user.home")),
        environment: (String) -> String? = System::getenv,
    ): Path {
        fun fromEnvironment(name: String): Path? {
            val value = environment(name)
            return if (value.isNullOrBlank()) null else Path.of(value).takeIf { it.isAbsolute }
        }

        val parent = when {
            osName.startsWith("Mac") -> userHome.resolve("Library/Application Support")
            osName.startsWith("Windows") -> fromEnvironment("APPDATA") ?: userHome.resolve("AppData/Roaming")
            else -> fromEnvironment("XDG_DATA_HOME") ?: userHome.resolve(".local/share")
        }
        return parent.resolve(APP_FOLDER)
    }

    private fun createPrivateDirectory(directory: Path) {
        Files.createDirectories(directory)
        // Null on Windows, where the user's profile folder is already private.
        Files
            .getFileAttributeView(directory, PosixFileAttributeView::class.java)
            ?.setPermissions(PosixFilePermissions.fromString("rwx------"))
    }

    /** The temp directory is shared, so ignore links and files that another user put there. */
    private fun isOwnFile(
        file: Path,
        ownDirectory: Path,
    ): Boolean {
        if (!Files.isRegularFile(file, NOFOLLOW_LINKS)) return false
        val view = Files.getFileAttributeView(file, PosixFileAttributeView::class.java, NOFOLLOW_LINKS) ?: return true
        return view.owner == Files.getOwner(ownDirectory)
    }
}
