package com.eylexander.lllearner

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.database.DatabaseUtils
import android.database.sqlite.SQLiteDatabase
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

// The daily reminder: an alarm at the time chosen in the app's settings (set through
// MainActivity's "setReminder"), and again after a reboot. When it goes off, it reads
// user.db (the same file as lib/store.dart) to say how many reviews are due, and stays
// silent if the learner already practised today and nothing is due. Until they have
// practised, it comes back every 90 minutes, 3 times at most, never after 23:00; opening
// the app (which calls schedule) cancels those.
class Reminder : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED -> schedule(context)
            NAG -> notify(context, nag = true)
            else -> {
                schedule(context) // the next one: alarms are one-shot
                notify(context, nag = false)
            }
        }
    }

    private class Progress(val due: Long, val practised: Boolean, val streak: Int, val word: String?)

    companion object {
        private const val NAG = "com.eylexander.lllearner.NAG"
        private const val CHANNEL = "rappel" // not "reminder": a channel's importance can't be raised

        private fun prefs(c: Context) = c.getSharedPreferences("reminder", Context.MODE_PRIVATE)

        private fun pending(c: Context, nag: Boolean) = PendingIntent.getBroadcast(
            c, if (nag) 1 else 0, Intent(c, Reminder::class.java).setAction(if (nag) NAG else null),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

        private fun day(offset: Int) = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT)
            .format(Calendar.getInstance().apply { add(Calendar.DAY_OF_MONTH, offset) }.time)

        fun set(c: Context, on: Boolean, minutes: Int, db: String) {
            prefs(c).edit().putBoolean("on", on).putInt("minutes", minutes).putString("db", db).apply()
            schedule(c)
        }

        /** Next occurrence of the chosen time, within a 15-minute window (no exact-alarm permission needed). */
        fun schedule(c: Context) {
            val alarms = c.getSystemService(AlarmManager::class.java)
            val pending = pending(c, nag = false)
            alarms.cancel(pending)
            alarms.cancel(pending(c, nag = true))
            val p = prefs(c)
            if (!p.getBoolean("on", false)) return
            val minutes = p.getInt("minutes", 19 * 60)
            val at = Calendar.getInstance().apply {
                set(Calendar.HOUR_OF_DAY, minutes / 60)
                set(Calendar.MINUTE, minutes % 60)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
                if (timeInMillis <= System.currentTimeMillis()) add(Calendar.DAY_OF_MONTH, 1)
            }
            alarms.setWindow(AlarmManager.RTC_WAKEUP, at.timeInMillis, 15 * 60 * 1000L, pending)
        }

        /** A follow-up in 90 minutes, unless 3 were already sent today or it would come after 23:00. */
        private fun nagLater(c: Context) {
            val p = prefs(c)
            val today = day(0)
            val sent = if (p.getString("nagDay", "") == today) p.getInt("nags", 0) else 0
            val at = System.currentTimeMillis() + 90 * 60 * 1000L
            if (sent >= 3 || Calendar.getInstance().apply { timeInMillis = at }.get(Calendar.HOUR_OF_DAY) >= 23) return
            p.edit().putString("nagDay", today).putInt("nags", sent + 1).apply()
            c.getSystemService(AlarmManager::class.java)
                .setWindow(AlarmManager.RTC_WAKEUP, at, 15 * 60 * 1000L, pending(c, nag = true))
        }

        /** The current course's due count, today's practice, the streak at stake, and the
         *  most-missed due word; null if user.db can't be read. */
        private fun progress(c: Context): Progress? = try {
            SQLiteDatabase.openDatabase(prefs(c).getString("db", null)!!, null, SQLiteDatabase.OPEN_READONLY).use { db ->
                val state = JSONObject(DatabaseUtils.stringForQuery(db, "SELECT v FROM meta WHERE k = 'state'", null))
                val course = state.optString("course", "man")
                val args = arrayOf("$course:", "$course;", "${System.currentTimeMillis()}")
                val due = DatabaseUtils.longForQuery(
                    db, "SELECT count(*) FROM progress WHERE key >= ? AND key < ? AND due <= ?", args,
                )
                val word = db.rawQuery(
                    "SELECT key FROM progress WHERE key >= ? AND key < ? AND due <= ? ORDER BY lapses DESC, due LIMIT 1",
                    args,
                ).use { if (it.moveToFirst()) it.getString(0).substringAfter(':') else null }
                val last = state.optString("lastDay")
                Progress(due, last == day(0), if (last == day(-1)) state.optInt("streak") else 0, word)
            }
        } catch (e: Exception) {
            null
        }

        private fun notify(c: Context, nag: Boolean) {
            val p = progress(c) ?: Progress(0, false, 0, null)
            if (p.practised && (nag || p.due == 0L)) return
            val manager = c.getSystemService(NotificationManager::class.java)
            manager.deleteNotificationChannel("reminder")
            // High importance: it pops up over the screen instead of waiting in the shade.
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "Rappel quotidien", NotificationManager.IMPORTANCE_HIGH)
            )
            val open = PendingIntent.getActivity(
                c, 0, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
            )
            val title = when {
                p.streak > 1 && !p.practised -> "Votre série de ${p.streak} jours s’arrête à minuit"
                p.due > 1 -> "${p.due} révisions vous attendent"
                p.due == 1L -> "Une révision vous attend"
                else -> "Votre leçon du jour vous attend"
            }
            // The word itself, so even a glance at the notification is a review.
            val text = p.word?.let { "$it : vous vous en souvenez ? Vérifiez en 2 minutes." }
                ?: "Deux minutes suffisent : une leçon courte, et c’est fait pour aujourd’hui."
            // Without the notification permission (Android 13+), this does nothing.
            manager.notify(
                1,
                Notification.Builder(c, CHANNEL)
                    .setSmallIcon(R.drawable.ic_notification)
                    .setContentTitle(title)
                    .setContentText(text)
                    .setCategory(Notification.CATEGORY_REMINDER)
                    .setContentIntent(open)
                    .setAutoCancel(true)
                    .build(),
            )
            if (!p.practised) nagLater(c)
        }
    }
}
