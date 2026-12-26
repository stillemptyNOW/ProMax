package io.github.stillemptynow.promax

import android.graphics.Bitmap
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** User-picked media only. Returns a sanitized draft; never automatically saves
 * or changes account settings. The editor must re-check the verified account,
 * conversation and lock/access generation before Save. */
@Composable
internal fun NativeWallpaperPicker(
    scope: NativeWallpaperScope,
    onPrepared: (NativeWallpaperScope, NativeWallpaperImage) -> Unit,
    onFailure: () -> Unit
) {
    val context = LocalContext.current
    val job = rememberCoroutineScope()
    val current by rememberUpdatedState(scope)
    val prepared by rememberUpdatedState(onPrepared)
    val failure by rememberUpdatedState(onFailure)
    var requested by remember { mutableStateOf<NativeWallpaperScope?>(null) }
    var busy by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        val originalScope = requested
        requested = null
        if (uri != null && originalScope != null && current == originalScope) {
            busy = true
            job.launch {
                try {
                    val wallpaper = withContext(Dispatchers.IO) {
                        NativeWallpaperImage.prepareSelectedImage(context.contentResolver, uri)
                    }
                    if (current == originalScope) prepared(originalScope, wallpaper)
                } catch (error: CancellationException) {
                    throw error
                } catch (_: Exception) {
                    if (current == originalScope) failure()
                } finally { busy = false }
            }
        }
    }
    Button(enabled = !busy && requested == null, onClick = {
        requested = scope
        try {
            picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
        } catch (_: Exception) {
            requested = null
            failure()
        }
    }) {
        if (busy) CircularProgressIndicator()
        else Text("Выбрать фото")
    }
}

/** Decorative content only; leave messages, composer and the lock-screen cover
 * above this non-clickable layer. Matte scrim keeps text legible in dark mode. */
@Composable
internal fun NativeWallpaperBackdrop(image: Bitmap?, modifier: Modifier = Modifier) {
    val background = MaterialTheme.colorScheme.background
    Box(modifier.background(background)) {
        if (image != null) {
            Image(bitmap = image.asImageBitmap(), contentDescription = null,
                modifier = Modifier.matchParentSize(), contentScale = ContentScale.Crop)
            Box(Modifier.matchParentSize().background(Color.Black.copy(alpha = if (background.luminance() < 0.5f) 0.48f else 0.24f)))
        }
    }
}
