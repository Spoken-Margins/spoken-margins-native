package com.spokenmargins.data.notes

import androidx.core.content.FileProvider

/** Its own class, so its manifest entry can't clash with another module's FileProvider. */
class NotesFileProvider : FileProvider()
