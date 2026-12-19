package com.spyou.watch_app

import android.app.Activity
import android.app.Dialog
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.view.ContextThemeWrapper
import android.view.Gravity
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.appcompat.widget.AppCompatImageButton
import com.google.android.material.button.MaterialButton
import com.google.android.material.color.MaterialColors
import com.google.firebase.inappmessaging.FirebaseInAppMessaging
import com.google.firebase.inappmessaging.FirebaseInAppMessagingDisplayCallbacks
import com.google.firebase.inappmessaging.FirebaseInAppMessagingDisplayCallbacks.InAppMessagingDismissType
import com.google.firebase.inappmessaging.FirebaseInAppMessagingDisplayCallbacks.InAppMessagingErrorReason
import com.google.firebase.inappmessaging.display.FirebaseInAppMessagingDisplay
import com.google.firebase.inappmessaging.model.Action
import com.google.firebase.inappmessaging.model.CardMessage
import com.google.firebase.inappmessaging.model.InAppMessage
import com.google.firebase.inappmessaging.model.MessageType

/** Firebase still selects campaigns and records their impressions and actions. */
internal class FirebaseCampaignDisplay(private val activity: Activity) {
    private data class Campaign(
        val message: InAppMessage,
        val callbacks: FirebaseInAppMessagingDisplayCallbacks,
    )

    private var firebase: FirebaseInAppMessaging? = null
    private var pending: Campaign? = null
    private var dialog: Dialog? = null
    private var homeVisible = false
    private var closed = false
    private val seen = mutableSetOf<String>()

    private companion object {
        /** The display that currently owns Firebase's listener. A newer activity
         *  can start before the older one is destroyed; the old one must not
         *  clear what the new one registered. */
        @Volatile var owner: FirebaseCampaignDisplay? = null
    }

    fun attach() {
        // Firebase builds campaigns inside an RxJava chain with no onError, so one malformed
        // campaign (e.g. a Card action with no button) killed the app on every launch.
        // Swallow and log it instead.
        runCatching {
            if (io.reactivex.plugins.RxJavaPlugins.getErrorHandler() == null) {
                io.reactivex.plugins.RxJavaPlugins.setErrorHandler {
                    android.util.Log.w("ZangCampaign", "Bad campaign ignored", it.cause ?: it)
                }
            }
        }
        runCatching {
            val messaging = FirebaseInAppMessaging.getInstance()
            val stockDisplay = FirebaseInAppMessagingDisplay.getInstance()
            activity.application.unregisterActivityLifecycleCallbacks(stockDisplay)
            messaging.setMessageDisplayComponent { message, callbacks ->
                activity.runOnUiThread {
                    if (closed) return@runOnUiThread
                    drop(pending) // an older, never-shown campaign is replaced
                    pending = Campaign(message, callbacks)
                    showPending()
                }
            }
            firebase = messaging
            owner = this
        }.onFailure { android.util.Log.w("ZangCampaign", "Could not attach campaign renderer", it) }
    }

    fun setHomeVisible(visible: Boolean) {
        homeVisible = visible
        if (visible) showPending() else dialog?.dismiss()
    }

    fun close() {
        closed = true
        drop(pending)
        pending = null
        dialog?.dismiss()
        if (owner === this) {
            owner = null
            firebase?.clearDisplayListener()
        }
    }

    /** Tell Firebase a campaign we will not show is finished, so it isn't left hanging. */
    private fun drop(campaign: Campaign?) {
        campaign?.callbacks?.displayErrorEncountered(InAppMessagingErrorReason.UNSPECIFIED_RENDER_ERROR)
    }

    private fun dp(value: Int): Int =
        (activity.resources.displayMetrics.density * value + 0.5f).toInt()

    private fun webLink(value: String?): Uri? = value?.let(Uri::parse)
        ?.takeIf { it.scheme in listOf("https", "http") && !it.host.isNullOrBlank() }

    private fun showPending() {
        if (!homeVisible || dialog != null || closed || activity.isFinishing) return
        val (message, callbacks) = pending ?: return
        pending = null
        val test = message.isTestMessage == true
        val campaignId = message.campaignId
        if (!test && campaignId != null && campaignId in seen) {
            drop(Campaign(message, callbacks)) // already shown this launch
            return
        }
        if (message.messageType == MessageType.UNSUPPORTED) {
            callbacks.displayErrorEncountered(InAppMessagingErrorReason.UNSPECIFIED_RENDER_ERROR)
            return
        }

        val banner = message.messageType == MessageType.BANNER
        val imageOnly = message.messageType == MessageType.IMAGE_ONLY
        val card = message as? CardMessage
        val landscape = activity.resources.configuration.orientation ==
            android.content.res.Configuration.ORIENTATION_LANDSCAPE
        val imageData = if (card != null && landscape) {
            card.landscapeImageData ?: card.portraitImageData
        } else {
            message.imageData
        }
        val imageUrl = webLink(imageData?.imageUrl)?.toString()
        if (imageOnly && imageUrl == null && imageData?.bitmapData == null) {
            callbacks.displayErrorEncountered(InAppMessagingErrorReason.IMAGE_UNSUPPORTED_FORMAT)
            return
        }
        val theme = ContextThemeWrapper(
            activity, com.google.android.material.R.style.Theme_Material3_DayNight_NoActionBar,
        )
        val popup = Dialog(theme)
        val foreground = MaterialColors.getColor(
            theme, com.google.android.material.R.attr.colorOnSurface, Color.WHITE,
        )
        val surface = MaterialColors.getColor(
            theme, com.google.android.material.R.attr.colorSurface, Color.DKGRAY,
        )
        val surfaceContainer = FrameLayout(theme).apply {
            background = GradientDrawable().apply {
                cornerRadius = dp(if (banner) 20 else 28).toFloat()
                setColor(surface)
            }
            clipToOutline = true
        }
        val panel = LinearLayout(theme).apply {
            orientation = LinearLayout.VERTICAL
            when {
                imageOnly -> setPadding(0, 0, 0, 0)
                banner -> setPadding(dp(16), dp(14), dp(52), dp(14))
                else -> setPadding(dp(22), dp(16), dp(22), dp(22))
            }
        }
        surfaceContainer.addView(ScrollView(theme).apply {
            isFillViewport = true
            addView(panel)
        })
        var clicked = false
        var impressed = false
        var userClosed = false // the user closed it, as opposed to us (rotate, pause, leave Home)
        var failed = false
        fun recordImpression() {
            if (impressed || !popup.isShowing) return
            impressed = true
            if (!test && campaignId != null) seen.add(campaignId)
            callbacks.impressionDetected()
        }
        fun open(action: Action, target: Uri) {
            val opened = runCatching { activity.startActivity(Intent(Intent.ACTION_VIEW, target)) }
            if (opened.isSuccess) {
                clicked = true
                callbacks.messageClicked(action)
                popup.dismiss()
            }
        }
        fun label(parent: LinearLayout, value: String?, size: Float, bold: Boolean) {
            if (value.isNullOrBlank()) return
            parent.addView(TextView(theme).apply {
                text = value
                textSize = size
                setTextColor(foreground)
                if (bold) setTypeface(typeface, Typeface.BOLD)
                setPadding(0, 0, 0, dp(if (bold) 6 else if (banner) 0 else 10))
                if (!bold) setLineSpacing(dp(3).toFloat(), 1f)
            })
        }
        val bannerRow = if (banner) LinearLayout(theme).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            panel.addView(this)
        } else null
        val art = if (imageUrl != null || imageData?.bitmapData != null) {
            ImageView(theme).apply {
                scaleType = if (banner || card != null) {
                    ImageView.ScaleType.CENTER_CROP
                } else {
                    ImageView.ScaleType.FIT_CENTER
                }
                background = GradientDrawable().apply {
                    cornerRadius = dp(if (banner) 14 else 20).toFloat()
                    setColor(surface)
                }
                clipToOutline = true
                imageData?.bitmapData?.let(::setImageBitmap)
                if (bannerRow != null) {
                    bannerRow.addView(this, LinearLayout.LayoutParams(dp(58), dp(58)).apply {
                        marginEnd = dp(12)
                    })
                } else {
                    panel.addView(this, LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        dp(when {
                            imageOnly -> 310
                            card != null -> 170
                            else -> 120
                        }),
                    ).apply { bottomMargin = dp(if (imageOnly) 0 else 16) })
                }
            }
        } else null
        val copy = if (bannerRow != null) LinearLayout(theme).apply {
            orientation = LinearLayout.VERTICAL
            bannerRow.addView(this, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        } else panel
        if (!imageOnly) {
            label(copy, message.title?.text, if (banner) 17f else 24f, true)
            label(copy, message.body?.text, if (banner) 13f else 15f, false)
        }

        val primary = card?.primaryAction ?: message.action
        val secondary = card?.secondaryAction
        val config = activity.resources.configuration
        val stackActions = config.screenWidthDp < 360 || config.fontScale > 1.2f
        val actions = LinearLayout(theme).apply {
            orientation = if (stackActions) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
            gravity = Gravity.END
        }
        fun addAction(action: Action?, isPrimary: Boolean) {
            if (action == null) return
            val target = webLink(action.actionUrl)
            val buttonText = action.button?.text?.text
            if (buttonText.isNullOrBlank() || banner || imageOnly) {
                if (target != null && isPrimary) {
                    val targetView = if (banner) panel else art ?: panel
                    targetView.contentDescription =
                        buttonText ?: message.title?.text ?: activity.getString(android.R.string.ok)
                    targetView.setOnClickListener { open(action, target) }
                }
                return
            }
            val style = if (isPrimary) com.google.android.material.R.attr.materialButtonStyle
                else com.google.android.material.R.attr.materialButtonOutlinedStyle
            actions.addView(MaterialButton(theme, null, style).apply {
                text = buttonText
                isAllCaps = false
                setOnClickListener {
                    if (target == null) {
                        userClosed = true
                        popup.dismiss()
                    } else {
                        open(action, target)
                    }
                }
            }, LinearLayout.LayoutParams(
                if (stackActions) LinearLayout.LayoutParams.MATCH_PARENT else 0,
                LinearLayout.LayoutParams.WRAP_CONTENT,
                if (stackActions) 0f else 1f,
            ).apply {
                if (actions.childCount > 0 && !stackActions) marginStart = dp(8)
            })
        }
        if (stackActions) {
            addAction(primary, isPrimary = true)
            addAction(secondary, isPrimary = false)
        } else {
            addAction(secondary, isPrimary = false)
            addAction(primary, isPrimary = true)
        }
        if (actions.childCount > 0) {
            panel.addView(actions, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(8) })
        }
        val close = AppCompatImageButton(theme).apply {
            setImageResource(R.drawable.phone_player_close)
            imageTintList = ColorStateList.valueOf(foreground)
            contentDescription = activity.getString(android.R.string.cancel)
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(surface)
            }
            setOnClickListener {
                userClosed = true
                popup.dismiss()
            }
        }
        if (banner || imageOnly) {
            surfaceContainer.addView(close, FrameLayout.LayoutParams(
                dp(48), dp(48), Gravity.TOP or Gravity.END,
            ).apply { marginEnd = dp(4); topMargin = dp(2) })
        } else if (actions.childCount == 0) {
            panel.addView(MaterialButton(theme).apply {
                text = activity.getString(android.R.string.ok)
                isAllCaps = false
                setOnClickListener {
                    userClosed = true
                    popup.dismiss()
                }
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { gravity = Gravity.END })
        }
        popup.setContentView(surfaceContainer)
        // Back press or a tap outside also cancels: that is the user too.
        popup.setOnCancelListener { userClosed = true }
        popup.setOnDismissListener {
            when {
                clicked || failed -> Unit // already reported
                userClosed -> if (impressed) {
                    callbacks.messageDismissed(InAppMessagingDismissType.CLICK)
                }
                // We closed it (rotate, pause, left Home). It is not a user dismissal.
                impressed -> callbacks.messageDismissed(InAppMessagingDismissType.AUTO)
                // Never seen yet: keep it for the next time Home is visible.
                !closed && pending == null -> pending = Campaign(message, callbacks)
                else -> drop(Campaign(message, callbacks))
            }
            dialog = null
            showPending()
        }
        dialog = popup
        popup.show()
        android.util.Log.i("ZangCampaign", "Showing Firebase ${message.messageType} on Home")
        popup.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            val available = activity.resources.displayMetrics.widthPixels - dp(32)
            setLayout(minOf(available, dp(if (banner) 480 else 400)), WindowManager.LayoutParams.WRAP_CONTENT)
            if (banner) {
                setGravity(Gravity.TOP or Gravity.CENTER_HORIZONTAL)
                attributes = attributes.apply { y = dp(36) }
                clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
                addFlags(WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL)
            }
        }
        if (!imageOnly || imageData?.bitmapData != null) recordImpression()
        if (imageUrl != null) art?.loadPlaybackArtwork(imageUrl, onFailed = {
            art.visibility = android.view.View.GONE
            if (imageOnly && !impressed) {
                failed = true
                callbacks.displayErrorEncountered(InAppMessagingErrorReason.IMAGE_FETCH_ERROR)
                popup.dismiss()
            }
        }) { recordImpression() }
    }
}
