package app.lelvo.core.session

/** Telegram error text → what the user reads. Same cases and words as the iOS `TDServiceError.friendly`. */
object TelegramErrors {
    private val floodPatterns = listOf(
        Regex("FLOOD(?:_PREMIUM)?_WAIT_(\\d+)", RegexOption.IGNORE_CASE),
        Regex("retry after (\\d+)", RegexOption.IGNORE_CASE),
    )

    fun floodWaitSeconds(message: String): Int? =
        floodPatterns.firstNotNullOfOrNull { it.find(message)?.groupValues?.get(1)?.toIntOrNull() }

    fun keysRejected(message: String): Boolean =
        message.contains("API_ID_INVALID") || message.contains("API_ID_PUBLISHED_FLOOD")

    fun friendly(code: Int, message: String): String = when {
        "PHONE_NUMBER_INVALID" in message -> "That phone number isn't valid. Use international format, e.g. +91 98765 43210."
        "PHONE_NUMBER_FLOOD" in message -> "Too many sign-in attempts for this number. Wait a while and try again."
        "PHONE_NUMBER_UNOCCUPIED" in message -> "There is no Telegram account for this phone number. Create one in the official Telegram app first."
        "PHONE_CODE_EMPTY" in message -> "Enter the login code Telegram sent you."
        "PHONE_CODE_INVALID" in message -> "Wrong login code. Check the code Telegram sent you."
        "PHONE_CODE_EXPIRED" in message -> "The login code expired. Request a new one."
        "SEND_CODE_UNAVAILABLE" in message || "SMS_CODE_CREATE_FAILED" in message ->
            "Telegram couldn't send a login code right now. Try again in a moment."
        "PASSWORD_HASH_INVALID" in message -> "Wrong two-step verification password."
        "API_ID_INVALID" in message -> "api_id / api_hash are invalid. Copy them again from my.telegram.org."
        "API_ID_PUBLISHED_FLOOD" in message -> "Telegram blocked this api_id. Create your own at my.telegram.org."
        "AUTH_RESTART" in message -> "Telegram asked to restart sign-in. Try again."
        "SESSION_REVOKED" in message || "AUTH_KEY_UNREGISTERED" in message || "USER_DEACTIVATED" in message ->
            "Your Telegram session ended. Sign in again to continue."
        "USER_RESTRICTED" in message ->
            "Telegram has limited this account, so it can't create channels. In Telegram, message @SpamBot to see why and appeal, or use a different Telegram account."
        "CHANNELS_TOO_MUCH" in message ->
            "This account is in too many channels and groups. Leave some in Telegram, or pick an existing channel below."
        "CHAT_WRITE_FORBIDDEN" in message || "CHANNEL_PRIVATE" in message ->
            "Lelvo can't access your Telegram library channel. Check that you're still an admin of it."
        "PHONE_NUMBER_BANNED" in message -> "Telegram has banned this phone number. Use a different Telegram account."
        "FROZEN" in message ->
            "Telegram has frozen this account: it can still read, but it can't upload. Your library stays where it is. Open the Telegram app to see the notice and appeal."
        "FLOOD_WAIT" in message || code == 429 -> {
            val s = floodWaitSeconds(message) ?: 0
            if (s > 0) "Telegram asked us to slow down. Waiting $s s." else "Telegram asked us to slow down. Wait a moment and try again."
        }
        message.contains("setTdlibParameters", ignoreCase = true) ->
            "Telegram is still starting up. Wait a moment and try again."
        message.contains("Can't lock file", ignoreCase = true) ->
            "Telegram is still restarting. Wait a moment and try again."
        code == 400 && message.contains("unexpected", ignoreCase = true) ->
            "Telegram wasn't ready for that step. Try again."
        message.contains("timeout", ignoreCase = true) || message.contains("Connection closed", ignoreCase = true) || message.contains("Network", ignoreCase = true) ->
            "Couldn't reach Telegram. Check your internet connection and try again."
        else -> "Telegram couldn't complete that request. Try again."
    }
}
