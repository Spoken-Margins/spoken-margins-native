package com.spokenmargins.contracts

import android.content.Context
import android.content.Intent
import android.net.Uri

/** What a build without book clubs says about an invite. */
const val CLUB_INVITE_NOT_HERE = "That’s a book club invite. Book clubs aren’t in this version of the app yet."

/** Opens an invite's Join screen, which only a build with clubs declares. */
fun Context.openClubInvite(link: String) {
    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)).setPackage(packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}
