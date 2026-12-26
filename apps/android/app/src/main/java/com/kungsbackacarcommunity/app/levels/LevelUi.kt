package com.kungsbackacarcommunity.app.levels

import androidx.annotation.StringRes
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.kungsbackacarcommunity.app.R
import com.kungsbackacarcommunity.app.design.KccSpacing
import com.kungsbackacarcommunity.app.profile.ClubBadge
import com.kungsbackacarcommunity.app.profile.SupporterBadge
import com.kungsbackacarcommunity.app.memberprofile.MemberAvatarBadges

internal enum class MemberShield(@StringRes val title: Int, val tint: Color) {
    Plus(R.string.levels_plus, Color(0xFFA8B5C8)),
    Supporter(R.string.levels_supporter, Color(0xFFE7AE46));

    companion object {
        fun visible(supporter: SupporterBadge, plus: SupporterBadge): MemberShield? = when {
            supporter.eligible -> Supporter.takeIf { supporter.visible }
            plus.visible -> Plus
            else -> null
        }
    }
}

@Composable
internal fun MemberShieldBadge(shield: MemberShield, withTitle: Boolean = false) {
    val title = stringResource(shield.title)
    // Keep a readable edge in light and dark themes.
    val darkBackground = MaterialTheme.colorScheme.background.red < .5f
    val color = if (darkBackground) shield.tint else when (shield) {
        MemberShield.Plus -> Color(0xFF53627A)
        MemberShield.Supporter -> Color(0xFF805914)
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        Canvas(Modifier.testTag("membership_shield_${shield.name.lowercase()}").size(if (withTitle) 18.dp else 15.dp).then(
            if (withTitle) Modifier else Modifier.semantics { contentDescription = title },
        )) {
            val w = size.width
            val h = size.height
            val outline = Path().apply {
                moveTo(w * .14f, h * .13f)
                lineTo(w * .86f, h * .13f)
                lineTo(w * .83f, h * .54f)
                quadraticBezierTo(w * .78f, h * .75f, w * .5f, h * .92f)
                quadraticBezierTo(w * .22f, h * .75f, w * .17f, h * .54f)
                close()
            }
            drawPath(outline, color, style = Stroke(w * .08f))
            if (shield == MemberShield.Plus) {
                val center = Offset(w * .5f, h * .45f)
                val half = w * .14f
                drawLine(color, center.copy(x = center.x - half), center.copy(x = center.x + half), w * .09f, StrokeCap.Round)
                drawLine(color, center.copy(y = center.y - half), center.copy(y = center.y + half), w * .09f, StrokeCap.Round)
            } else {
                val heart = Path().apply {
                    moveTo(w * .5f, h * .65f)
                    cubicTo(w * .1f, h * .34f, w * .43f, h * .22f, w * .5f, h * .39f)
                    cubicTo(w * .57f, h * .22f, w * .9f, h * .34f, w * .5f, h * .65f)
                    close()
                }
                drawPath(heart, color)
            }
        }
        if (withTitle) Text(title, style = MaterialTheme.typography.labelMedium, color = color, maxLines = 1)
    }
}

internal fun levelFrameResource(level: Int?): Int? = when (level ?: 0) {
    50 -> R.drawable.level_legend
    in 40..49 -> R.drawable.level_carbon
    in 30..39 -> R.drawable.level_gold
    in 20..29 -> R.drawable.level_silver
    in 10..19 -> R.drawable.level_bronze
    else -> null
}

@Composable
internal fun LevelAvatarFrame(level: Int?, compact: Boolean = false, content: @Composable BoxScope.() -> Unit) {
    val resource = levelFrameResource(level)
    Box(contentAlignment = Alignment.Center) {
        Box(Modifier.padding(if (resource == null) 0.dp else if (compact) 2.dp else 5.dp), content = content)
        if (resource != null) {
            Image(painterResource(resource), contentDescription = null, modifier = Modifier.matchParentSize())
        }
    }
}

@Composable
internal fun LevelLabel(level: Int, compact: Boolean = false) {
    Text(
        if (level == 50 && !compact) stringResource(R.string.levels_legend) else stringResource(R.string.levels_number, level),
        style = if (compact) MaterialTheme.typography.labelSmall else MaterialTheme.typography.titleMedium,
        color = if (compact) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary,
        maxLines = 1,
    )
}

@Composable
internal fun ChatMemberLevel(badges: MemberAvatarBadges?) {
    if (badges == null) return
    MemberShield.visible(badges.supporterBadge, badges.plusBadge)?.let { MemberShieldBadge(it) }
    badges.level?.let { LevelLabel(it, compact = true) }
}

@Composable
internal fun ChatClubLine(club: ClubBadge?) {
    if (club == null) return
    Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.size(16.dp).clip(CircleShape).background(MaterialTheme.colorScheme.secondaryContainer),
            contentAlignment = Alignment.Center,
        ) {
            Text(club.initials, style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSecondaryContainer, maxLines = 1)
            club.logoUrl?.let {
                AsyncImage(it, contentDescription = null, modifier = Modifier.matchParentSize(), contentScale = ContentScale.Crop)
            }
        }
        Text(club.clubName, style = MaterialTheme.typography.labelSmall, maxLines = 1,
            color = MaterialTheme.colorScheme.onSurfaceVariant, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
internal fun ProfileLevelCard(
    progress: LevelProgress,
    onOpenEvents: (() -> Unit)?,
    onOpenGarage: (() -> Unit)?,
) {
    var showOverview by rememberSaveable { mutableStateOf(false) }
    Card(Modifier.fillMaxWidth()) {
        Column(
            Modifier.fillMaxWidth().padding(KccSpacing.s4),
            verticalArrangement = Arrangement.spacedBy(KccSpacing.s2),
        ) {
            LevelLabel(progress.level)
            Text(stringResource(R.string.levels_total, progress.xp), style = MaterialTheme.typography.bodyMedium)
            if (progress.level == LevelProgress.MAX_LEVEL) {
                Text(stringResource(R.string.levels_max), style = MaterialTheme.typography.titleMedium)
            } else {
                val fraction = progress.xpInStep.toFloat() / (progress.stepEnd - progress.stepStart)
                val segments = if (progress.level >= 20) 4 else 1
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    repeat(segments) { index ->
                        val filled = (fraction * segments - index).coerceIn(0f, 1f)
                        LinearProgressIndicator(progress = { filled }, modifier = Modifier.weight(1f))
                    }
                }
                Text(stringResource(R.string.levels_step, progress.xpInStep, progress.stepEnd - progress.stepStart))
                if (progress.xpRemaining > 0) {
                    Text(stringResource(R.string.levels_remaining, progress.xpRemaining, progress.level + 1))
                } else {
                    Text(stringResource(R.string.levels_ready))
                }
                if (progress.bankedXp > 0) Text(stringResource(R.string.levels_saved, progress.bankedXp))
                if (progress.xp >= LevelProgress.MAX_XP) {
                    Text(stringResource(R.string.levels_cap))
                } else {
                    Text(stringResource(R.string.levels_week, progress.weekXp, LevelProgress.WEEKLY_CAP))
                }
                progress.nextMilestone?.takeIf { it == 10 || it - progress.level <= 5 }?.let { milestone ->
                    Milestone(progress, milestone)
                    if (milestone == 10 && !progress.garageCar && onOpenGarage != null) {
                        TextButton(onClick = onOpenGarage) { Text(stringResource(R.string.levels_openGarage)) }
                    } else if (milestone == 30 && !progress.meetFive && onOpenEvents != null) {
                        TextButton(onClick = onOpenEvents) { Text(stringResource(R.string.levels_findEvents)) }
                    }
                }
            }
            TextButton(onClick = { showOverview = true }) { Text(stringResource(R.string.levels_all)) }
        }
    }
    if (showOverview) {
        AlertDialog(
            onDismissRequest = { showOverview = false },
            title = { Text(stringResource(R.string.levels_overview)) },
            text = {
                Column(
                    Modifier.heightIn(max = 480.dp).verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(KccSpacing.s4),
                ) {
                    Text(stringResource(R.string.levels_requirements))
                    Text(stringResource(R.string.levels_earningRules))
                    for (milestone in 10..50 step 10) Milestone(progress, milestone)
                }
            },
            confirmButton = {
                TextButton(onClick = { showOverview = false }) { Text(stringResource(R.string.levels_close)) }
            },
        )
    }
}

@StringRes
internal fun challengeTitle(milestone: Int): Int = when (milestone) {
    10 -> R.string.levels_challenge10
    20 -> R.string.levels_challenge20
    30 -> R.string.levels_challenge30
    40 -> R.string.levels_challenge40
    else -> R.string.levels_challenge50
}

@Composable
private fun Milestone(progress: LevelProgress, milestone: Int) {
    Column(verticalArrangement = Arrangement.spacedBy(KccSpacing.s1)) {
        Text(
            "${stringResource(R.string.levels_number, milestone)} · ${stringResource(challengeTitle(milestone))}",
            style = MaterialTheme.typography.titleSmall,
        )
        Text(
            stringResource(R.string.levels_requiresXp, LevelProgress.threshold(milestone)),
            style = MaterialTheme.typography.labelMedium,
        )
        when (milestone) {
            10 -> {
                MilestoneTask(R.string.levels_taskPicture, progress.profilePicture)
                MilestoneTask(R.string.levels_taskCar, progress.garageCar)
            }
            20 -> {
                MilestoneTask(R.string.levels_taskFriends, progress.fiveFriends)
                MilestoneTask(R.string.levels_taskWaves, progress.wavesSent, 20)
                Text(stringResource(R.string.levels_wavesLive), style = MaterialTheme.typography.labelMedium)
            }
            30 -> MilestoneTask(R.string.levels_taskMeet, progress.meetFive)
            40 -> MilestoneTask(R.string.levels_taskConvoys, progress.convoysLed, 3)
            50 -> {
                MilestoneTask(R.string.levels_taskSilver, progress.silverCategories, 3)
                MilestoneTask(R.string.levels_taskGold, progress.goldCategories, 1)
                Text(stringResource(R.string.levels_badgeTiers), style = MaterialTheme.typography.labelMedium)
            }
        }
    }
}

@Composable
private fun MilestoneTask(@StringRes task: Int, done: Boolean) {
    Text(
        "${stringResource(if (done) R.string.levels_done else R.string.levels_todo)} · ${stringResource(task)}",
        style = MaterialTheme.typography.bodySmall,
    )
}

@Composable
private fun MilestoneTask(@StringRes task: Int, count: Int, goal: Int) {
    Text(
        "${stringResource(R.string.levels_counter, count, goal)} · ${stringResource(task)}",
        style = MaterialTheme.typography.bodySmall,
    )
}
