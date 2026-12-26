package io.github.stillemptynow.promax

import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.IBinder
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.ViewModelStoreOwner

open class ProMaxApplication : Application(), ViewModelStoreOwner {
    override val viewModelStore = ViewModelStore()
    internal val session by lazy {
        ViewModelProvider(viewModelStore,ViewModelProvider.AndroidViewModelFactory.getInstance(this))[MaxClient::class.java]
    }
}

class MessageService : Service() {
    override fun onBind(intent:Intent?):IBinder? = null

    override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int {
        val client = (application as ProMaxApplication).session
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("connection","Подключение MAX",NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this,1,Intent(this,MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this,2,Intent(this,MessageService::class.java).setAction("STOP"),PendingIntent.FLAG_IMMUTABLE)
        val notice = Notification.Builder(this,"connection").setSmallIcon(android.R.drawable.sym_action_chat)
            .setContentTitle("ProMax").setContentText("Фоновая синхронизация сообщений")
            .setContentIntent(open).setOngoing(true)
            .addAction(Notification.Action.Builder(null,"Отключить",stop).build()).build()
        startForeground(710,notice)
        if (intent?.action == "STOP" || !client.alerts || !manager.areNotificationsEnabled()) {
            client.changeAlerts(false)
            stopSelf()
            return START_NOT_STICKY
        }
        client.resumeSync()
        return START_STICKY
    }
}
