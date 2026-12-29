package com.spyou.watch_app

import android.app.Application

class ZangetsuApp : Application() {
    override fun onCreate() {
        super.onCreate()
        FlickerFix.applyAtProcessStart(this)
    }
}
