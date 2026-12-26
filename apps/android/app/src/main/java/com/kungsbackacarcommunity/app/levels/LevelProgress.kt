package com.kungsbackacarcommunity.app.levels

import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.WeekFields

/** XP and the unlocked level come from the server. Thresholds are display-only. */
data class LevelProgress(
    val level: Int,
    val xp: Int,
    val weekXp: Int,
    val profilePicture: Boolean,
    val garageCar: Boolean,
    val fiveFriends: Boolean,
    val wavesSent: Int,
    val meetFive: Boolean,
    val convoysLed: Int,
    val silverCategories: Int,
    val goldCategories: Int,
    val startLevel: Int?,
    val startXp: Int?,
) {
    val stepStart get() = threshold(level)
    val stepEnd get() = threshold((level + 1).coerceAtMost(MAX_LEVEL))
    val xpInStep get() = (xp - stepStart).coerceIn(0, stepEnd - stepStart)
    val xpRemaining get() = (stepEnd - xp).coerceAtLeast(0)
    val nextMilestone get() = ((level / 10 + 1) * 10).takeIf { it <= MAX_LEVEL }
    val bankedXp get() = if (level < MAX_LEVEL) (xp - stepEnd).coerceAtLeast(0) else 0

    companion object {
        const val MAX_LEVEL = 50
        const val MAX_XP = 10_400
        const val WEEKLY_CAP = 200
        private val early = listOf(0, 5, 15, 30, 50, 70, 95, 125, 160, 200)

        fun threshold(level: Int): Int {
            require(level in 1..MAX_LEVEL)
            if (level <= 10) return early[level - 1]
            val steps = level - 10
            return 200 + 55 * steps + 5 * steps * steps
        }

        fun fromFields(fields: Map<String, Any?>?): LevelProgress? {
            fields ?: return null
            val level = publicLevel(fields["level"]) ?: return null
            val xp = fields.count("xp", MAX_XP)
            if (xp < threshold(level)) return null
            return LevelProgress(
                level = level,
                xp = xp,
                weekXp = if (fields["weekKey"] == stockholmWeekKey()) fields.count("weekXp", WEEKLY_CAP) else 0,
                profilePicture = fields["profilePicture"] == true,
                garageCar = fields["garageCar"] == true,
                fiveFriends = fields["fiveFriends"] == true,
                wavesSent = fields.count("wavesSent", 20),
                meetFive = fields["meetFive"] == true,
                convoysLed = fields.count("convoysLed", 3),
                silverCategories = fields.count("silverCategories", 3),
                goldCategories = fields.count("goldCategories", 1),
                startLevel = if (fields["migratedAt"] != null) publicLevel(fields["startLevel"]) ?: level else null,
                startXp = if (fields["migratedAt"] != null) fields.count("startXp", MAX_XP) else null,
            )
        }

        private fun Map<String, Any?>.count(key: String, cap: Int): Int =
            ((get(key) as? Number)?.toLong() ?: 0L).coerceIn(0L, cap.toLong()).toInt()
    }
}

internal fun publicLevel(value: Any?): Int? = (value as? Number)?.toDouble()?.let {
    it.toInt().takeIf { level -> it == level.toDouble() && level in 1..LevelProgress.MAX_LEVEL }
}

internal fun stockholmWeekKey(day: LocalDate = LocalDate.now(ZoneId.of("Europe/Stockholm"))): String {
    val iso = WeekFields.ISO
    return "${day.get(iso.weekBasedYear())}-W${day.get(iso.weekOfWeekBasedYear()).toString().padStart(2, '0')}"
}
