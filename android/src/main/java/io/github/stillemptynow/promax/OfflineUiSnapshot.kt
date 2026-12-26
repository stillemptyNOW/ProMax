package io.github.stillemptynow.promax

/**
 * Optional source for an isolated, read-only rendering process. The normal
 * application's manifest and Application class do not implement this hook.
 */
internal interface OfflineUiSnapshotSource {
    val uiSnapshot: OfflineUiSnapshot
    val designPreview: OfflineUiDesignPreview? get() = null
}

internal data class OfflineUiSnapshot(
    val stage: Stage,
    val viewer: Long = 0L,
    val names: Map<Long, String> = emptyMap(),
    val rooms: List<Room> = emptyList(),
    val history: Map<Long, List<Line>> = emptyMap(),
    val openRoom: Long? = null,
    val incoming: Boolean = false,
    val calls: List<CallRecord> = emptyList(),
    val contacts: Map<Long, ContactMetadata> = emptyMap()
)
