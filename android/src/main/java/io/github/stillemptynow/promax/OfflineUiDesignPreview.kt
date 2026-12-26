package io.github.stillemptynow.promax

import androidx.compose.runtime.Composable

/** Optional visual-only content. The standard Application never implements
 * OfflineUiSnapshotSource. The only implementation lives in the isolated
 * screenshots variant, has no live account and no network permission. */
internal enum class OfflineDesignScene { MEDIA, SECURITY, PROFILE, ROOMS }

internal interface OfflineUiDesignPreview {
    val scene: OfflineDesignScene
    @Composable fun Content()
    @Composable fun RoomBadge(roomId: Long)
}
