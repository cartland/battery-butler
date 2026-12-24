package com.chriscartland.batterybutler.datalocal.preferences

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import okio.Path.Companion.toPath

actual class DataStoreFactory {
    private val instance: DataStore<Preferences> by lazy {
        PreferenceDataStoreFactory.createWithPath(
            produceFile = {
                DesktopPreferencesFile
                    .resolve()
                    .toAbsolutePath()
                    .toString()
                    .toPath()
            },
        )
    }

    actual fun createPreferencesDataStore(): DataStore<Preferences> = instance
}
