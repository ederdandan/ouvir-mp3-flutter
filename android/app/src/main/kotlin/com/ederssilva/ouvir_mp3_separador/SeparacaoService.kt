package com.ederssilva.ouvir_mp3_separador

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.os.IBinder

// Mantém o processo vivo enquanto separa, mesmo com a tela fechada
// ou outro app na frente. Sem isso o Android congela/mata o trabalho.
class SeparacaoService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel("separacao", "Separação", NotificationManager.IMPORTANCE_LOW)
        )
        val texto = intent?.getStringExtra("texto") ?: "Separando os instrumentos…"
        val notif: Notification = Notification.Builder(this, "separacao")
            .setContentTitle("Ouvir MP3 — Separador")
            .setContentText(texto)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setOngoing(true)
            .build()
        startForeground(7, notif)
        return START_STICKY
    }
}
