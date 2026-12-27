package com.kungsbackacarcommunity.app.levels

import android.animation.ValueAnimator
import android.content.Context
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import com.kungsbackacarcommunity.app.R
import kotlinx.coroutines.delay

internal data class PendingLevelCelebration(
    val level: Int,
    val starting: Boolean,
    val summaryXp: Int?,
    val acknowledge: () -> Unit,
)

internal val LocalLevelCelebration = compositionLocalOf<PendingLevelCelebration?> { null }

@Composable
internal fun rememberLevelCelebration(uid: String, progress: LevelProgress?, canShow: Boolean): PendingLevelCelebration? {
    val context = LocalContext.current.applicationContext
    val preferences = remember(context) { context.getSharedPreferences("level-celebration", Context.MODE_PRIVATE) }
    var seen by remember(preferences, uid) { mutableIntStateOf(preferences.getInt(uid, 0)) }
    val current = progress ?: return null
    if (!canShow || !shouldCelebrate(seen, current.level, current.startLevel != null)) return null
    val starting = seen == 0 && current.startLevel != null
    val level = if (starting) current.startLevel ?: current.level else current.level
    return PendingLevelCelebration(level, starting, current.startXp) {
        if (current.level > seen) {
            seen = current.level
            preferences.edit().putInt(uid, current.level).apply()
        }
    }
}

internal fun shouldCelebrate(seenLevel: Int, level: Int, migrated: Boolean): Boolean =
    level > seenLevel && (level > 1 || migrated)

internal fun celebrationDuration(level: Int, starting: Boolean): Long = when {
    starting || level == 50 -> 3000L
    level % 10 == 0 -> 2000L
    else -> 1000L
}

/** Mount only in space known to be clear of controls and messages. */
@Composable
internal fun LevelCelebration(modifier: Modifier = Modifier) {
    val celebration = LocalLevelCelebration.current ?: return
    val level = celebration.level
    val duration = celebrationDuration(level, celebration.starting)
    val motion = ValueAnimator.areAnimatorsEnabled()
    val alpha = remember(level, motion) { Animatable(if (motion) 0f else 1f) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(level, motion, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            if (motion) {
                alpha.snapTo(0f)
                alpha.animateTo(1f, tween(180))
                delay(duration - 360)
                alpha.animateTo(0f, tween(180))
            } else {
                delay(duration)
            }
            celebration.acknowledge()
        }
    }
    Row(
        modifier = modifier.heightIn(min = 40.dp).padding(horizontal = 8.dp)
            .graphicsLayer {
                this.alpha = alpha.value
                translationY = if (motion) (1f - alpha.value) * 4.dp.toPx() else 0f
            }
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        val frame = levelFrameResource(level)
        if (celebration.starting && frame != null) {
            Image(painterResource(frame), contentDescription = null, modifier = Modifier.size(38.dp))
        } else if (level >= 10) {
            CelebrationCrown(level)
        }
        Column {
            if (celebration.starting) Text(stringResource(R.string.levels_start), style = MaterialTheme.typography.labelSmall)
            LevelLabel(level)
            if (celebration.starting && level < LevelProgress.MAX_LEVEL) {
                val remaining = LevelProgress.threshold(level + 1) - (celebration.summaryXp ?: 0)
                val nextGoal = if (remaining > 0) {
                    stringResource(R.string.levels_remaining, remaining, level + 1)
                } else {
                    stringResource(challengeTitle(level + 1))
                }
                Text(nextGoal, style = MaterialTheme.typography.labelSmall)
            } else if (level in 10..40 && level % 10 == 0) {
                Text(stringResource(challengeTitle(level)), style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

@Composable
private fun CelebrationCrown(level: Int) {
    val highlight = when (level) {
        in 10..19 -> Color(0xFFFFBE87)
        in 20..29 -> Color(0xFFE5EFFF)
        else -> Color(0xFFFFDF7A)
    }
    Box(contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(30.dp, 23.dp)) {
            val w = size.width
            val h = size.height
            if (level == 50) {
                repeat(6) { i ->
                    drawRect(
                        if ((i + i / 3) % 2 == 0) Color.White else Color(0xFF202329),
                        topLeft = Offset(w * (.55f + .15f * (i % 3)), h * (.02f + .18f * (i / 3))),
                        size = Size(w * .15f, h * .18f),
                    )
                }
            }
            val crown = Path().apply {
                moveTo(w * .08f, h * .25f)
                lineTo(w * .32f, h * .49f)
                lineTo(w * .5f, h * .08f)
                lineTo(w * .68f, h * .49f)
                lineTo(w * .92f, h * .25f)
                lineTo(w * .82f, h * .87f)
                lineTo(w * .18f, h * .87f)
                close()
            }
            drawPath(crown, brush = Brush.linearGradient(listOf(highlight, Color(0xFFBE802C), highlight)))
        }
    }
}
