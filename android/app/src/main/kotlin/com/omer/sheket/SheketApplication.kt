package com.omer.sheket

import android.app.Application

/** Installs the native crash handler as early as possible, before any
 * activity or background work runs. */
class SheketApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        NativeCrashHandler.install(this)
    }
}
