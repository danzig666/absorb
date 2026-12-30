package com.barnabas.absorb

import android.content.Context
import android.content.pm.PackageManager
import android.health.connect.HealthConnectException
import android.health.connect.HealthConnectManager
import android.health.connect.ReadRecordsRequestUsingFilters
import android.health.connect.ReadRecordsResponse
import android.health.connect.TimeInstantRangeFilter
import android.health.connect.datatypes.SleepSessionRecord
import android.os.Build
import android.os.OutcomeReceiver
import androidx.annotation.RequiresApi
import java.time.Instant

/**
 * Sleep another app (a watch's) put in Health Connect. Uses the version built
 * into Android 14 and up, so there is no library to ship; older phones go
 * without.
 */
object HealthSleep {
    const val PERMISSION = "android.permission.health.READ_SLEEP"

    /** "unavailable", "denied" or "granted". */
    fun state(context: Context): String {
        if (Build.VERSION.SDK_INT < 34 ||
            context.getSystemService(HealthConnectManager::class.java) == null ||
            !declared(context)
        ) return "unavailable"
        val granted = context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED
        return if (granted) "granted" else "denied"
    }

    /** Only some builds ask for the permission in their manifest. */
    private fun declared(context: Context): Boolean = context.packageManager
        .getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
        .requestedPermissions?.contains(PERMISSION) == true

    /** Sleep sessions between two moments, with their stages, in epoch ms. */
    @RequiresApi(34)
    fun read(
        context: Context,
        fromMs: Long,
        toMs: Long,
        done: (List<Map<String, Any>>?, String?) -> Unit,
    ) {
        val request = ReadRecordsRequestUsingFilters.Builder(SleepSessionRecord::class.java)
            .setTimeRangeFilter(
                TimeInstantRangeFilter.Builder()
                    .setStartTime(Instant.ofEpochMilli(fromMs))
                    .setEndTime(Instant.ofEpochMilli(toMs))
                    .build()
            )
            .build()
        context.getSystemService(HealthConnectManager::class.java).readRecords(
            request,
            context.mainExecutor,
            object : OutcomeReceiver<ReadRecordsResponse<SleepSessionRecord>, HealthConnectException> {
                override fun onResult(result: ReadRecordsResponse<SleepSessionRecord>) = done(
                    result.records.map { r ->
                        mapOf(
                            "start" to r.startTime.toEpochMilli(),
                            "end" to r.endTime.toEpochMilli(),
                            "source" to (r.metadata.dataOrigin.packageName ?: ""),
                            "stages" to r.stages.map { s ->
                                listOf(s.startTime.toEpochMilli(), s.endTime.toEpochMilli(), s.type.toLong())
                            },
                        )
                    },
                    null,
                )

                override fun onError(error: HealthConnectException) = done(null, error.message ?: "error")
            },
        )
    }
}
