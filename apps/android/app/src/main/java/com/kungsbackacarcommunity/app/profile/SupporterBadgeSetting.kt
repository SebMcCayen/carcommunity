package com.kungsbackacarcommunity.app.profile

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import com.kungsbackacarcommunity.app.R
import com.kungsbackacarcommunity.app.design.KccSpacing
import kotlinx.coroutines.launch

@Composable
fun SupporterBadgeSetting(repository: ProfileRepository, uid: String) {
    val profileState by remember(repository, uid) { repository.observeProfile(uid) }
        .collectAsState(initial = ProfileState.Loading)
    val coordinator = remember(repository, uid) {
        SupporterBadgePreferenceCoordinator { repository.updateShowSupporterBadge(uid, it) }
    }
    val status by coordinator.status.collectAsState()
    val scope = rememberCoroutineScope()
    val profile = (profileState as? ProfileState.Loaded)?.profile
    SupporterBadgeSettingRow(
        badge = profile?.supporterBadge,
        status = status,
        onToggle = { scope.launch { coordinator.save(it) } },
    )
    if (profile?.plusBadge?.eligible == true) {
        val plusCoordinator = remember(repository, uid) {
            SupporterBadgePreferenceCoordinator { repository.updateShowPlusBadge(uid, it) }
        }
        val plusStatus by plusCoordinator.status.collectAsState()
        SupporterBadgeSettingRow(
            badge = profile.plusBadge,
            status = plusStatus,
            onToggle = { scope.launch { plusCoordinator.save(it) } },
            plus = true,
        )
    }
}

@Composable
fun SupporterBadgeSettingRow(
    badge: SupporterBadge?,
    status: ProfileEditStatus,
    plus: Boolean = false,
    onToggle: (Boolean) -> Unit,
) {
    val title = stringResource(if (plus) R.string.levels_plusVisibility else R.string.supporterBadge_settingTitle)
    Column(modifier = Modifier.padding(horizontal = KccSpacing.s4)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f))
            Switch(
                checked = badge?.show ?: true,
                onCheckedChange = onToggle,
                enabled = badge != null && status != ProfileEditStatus.Saving,
                modifier = Modifier.semantics { contentDescription = title },
            )
        }
        Text(stringResource(if (plus) R.string.levels_plusVisibilityDescription else R.string.supporterBadge_settingBody), style = MaterialTheme.typography.bodySmall)
        if (status == ProfileEditStatus.Failed) {
            Text(stringResource(R.string.supporterBadge_saveFailed), color = MaterialTheme.colorScheme.error)
        }
    }
}
