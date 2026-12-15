package org.localsend.localsend_app

import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.annotation.RequiresApi

@RequiresApi(Build.VERSION_CODES.N)
class KeepAliveTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        refreshTileState()
    }

    override fun onClick() {
        super.onClick()
        if (KeepAliveForegroundService.isRunning) {
            KeepAliveForegroundService.stop(applicationContext)
            updateTile(active = false)
        } else {
            val started = KeepAliveForegroundService.start(applicationContext)
            updateTile(active = started)
        }
    }

    private fun refreshTileState() {
        updateTile(active = KeepAliveForegroundService.isRunning)
    }

    private fun updateTile(active: Boolean) {
        val tile = qsTile ?: return
        tile.icon = Icon.createWithResource(this, R.mipmap.ic_launcher_quicktile_foreground)
        tile.label = getString(R.string.tile_keep_alive_discovery)
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (active) "已开启" else "已关闭"
        }
        tile.updateTile()
    }
}
