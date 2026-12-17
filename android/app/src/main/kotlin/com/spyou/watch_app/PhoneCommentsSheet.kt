package com.spyou.watch_app

import android.app.AlertDialog
import android.app.Dialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.SystemClock
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.SpannableStringBuilder
import android.text.TextWatcher
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import io.flutter.plugin.common.MethodChannel

/**
 * The comments sheet of the phone player.
 *
 * It only draws. Every rule, limit and refusal comes from Dart (the same code the
 * Detail tab uses), asked for over the player's channel as `commentsCall`.
 *
 * One recycled list (only the rows on screen exist), the composer pinned below it,
 * the next page fetched as the list nears its end, votes applied at once and
 * rolled back if the server says no.
 */
internal class PhoneCommentsSheet(
    private val activity: PhonePlayerActivity,
    private val index: Int,
) {
    // ---- rows ----

    private class CommentRow(val id: Long, val depth: Int, val data: Map<*, *>) {
        var vote = (data["vote"] as? Number)?.toInt() ?: 0
        var score = (data["score"] as? Number)?.toInt() ?: 0
        var replies = (data["replies"] as? Number)?.toInt() ?: 0
        var open = false
        var loadingReplies = false
        var revealed = false
    }

    private sealed class Row {
        class Item(val row: CommentRow) : Row()
        class Message(val title: String, val body: String?, val retry: Boolean) : Row()
        object Loading : Row()
    }

    private val rows = ArrayList<Row>()

    // ---- state ----

    private val accent = activity.intent.getIntExtra(
        PhonePlayerIntent.EXTRA_ACCENT, activity.getColor(R.color.phone_player_accent),
    )
    private val secondary = 0xB8FFFFFF.toInt()
    private val tint = 0x17FFFFFF
    private val tint2 = 0x26FFFFFF
    private val accentWash = 0x33000000 or (accent and 0x00FFFFFF)
    private val surface = tone(0.115f, 0.12f)
    private val spoilerInk = 0xFF6E6A5C.toInt()

    private var dialog: Dialog? = null
    private var alive = false
    private lateinit var recycler: RecyclerView
    private lateinit var listAdapter: Adapter
    private lateinit var pill: TextView
    private lateinit var segTop: TextView
    private lateinit var segNew: TextView
    private lateinit var composerHost: FrameLayout

    private var sort = "top"
    private var next: Map<*, *>? = null
    private var me: Map<*, *> = emptyMap<String, Any>()
    private var signedIn = false
    private var kids = false
    private var paused = false
    private var paging = false
    private var generation = 0          // bumps on every reload, so a late answer is dropped
    private var replyTo: CommentRow? = null
    private var startReplyUi: ((CommentRow) -> Unit)? = null
    private val photos = android.util.LruCache<String, android.graphics.Bitmap>(60)
    private val loading = HashSet<String>()

    private fun tone(lightness: Float, saturation: Float): Int {
        val hsl = FloatArray(3)
        androidx.core.graphics.ColorUtils.colorToHSL(accent, hsl)
        hsl[1] = saturation
        hsl[2] = lightness
        return androidx.core.graphics.ColorUtils.HSLToColor(hsl)
    }

    private fun dp(v: Int) = (v * activity.resources.displayMetrics.density + 0.5f).toInt()

    private fun shape(color: Int, radius: Int) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius).toFloat()
    }

    private fun text(value: CharSequence, size: Float, color: Int = Color.WHITE, bold: Boolean = false) =
        TextView(activity).apply {
            text = value
            textSize = size
            setTextColor(color)
            if (bold) setTypeface(typeface, Typeface.BOLD)
        }

    private fun button(label: String, primary: Boolean, onClick: () -> Unit) = TextView(activity).apply {
        text = label
        textSize = 14.5f
        gravity = Gravity.CENTER
        setTextColor(if (primary) Color.BLACK else Color.WHITE)
        setTypeface(typeface, Typeface.BOLD)
        background = shape(if (primary) accent else tint2, 24)
        setPadding(dp(18), dp(12), dp(18), dp(12))
        setOnClickListener { activity.bumpControls(); onClick() }
    }

    // ---- talking to Dart ----

    private fun call(op: String, args: Map<String, Any?> = emptyMap(), done: (Map<*, *>) -> Unit) {
        val failed = mapOf("ok" to false, "message" to "Something went wrong. Please try again.")
        val channel = PhonePlayerBridge.channel
        if (channel == null) { done(failed); return }
        val payload = args + mapOf("sessionId" to activity.sessionId, "index" to index, "op" to op)
        channel.invokeMethod("commentsCall", payload, object : MethodChannel.Result {
            override fun success(result: Any?) { if (alive) done(result as? Map<*, *> ?: failed) }
            override fun error(code: String, message: String?, details: Any?) {
                if (alive) done(mapOf("ok" to false, "message" to "No connection. Check your internet and try again."))
            }
            override fun notImplemented() { if (alive) done(failed) }
        })
    }

    // ---- the sheet ----

    fun show() {
        alive = true
        val metrics = activity.resources.displayMetrics
        val landscape = metrics.widthPixels > metrics.heightPixels

        sheet = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            val r = dp(28).toFloat()
            background = GradientDrawable().apply {
                setColor(surface)
                cornerRadii = if (landscape) FloatArray(8) { r } else floatArrayOf(r, r, r, r, 0f, 0f, 0f, 0f)
            }
            isClickable = true
        }

        // handle, title, episode pill, close
        sheet.addView(View(activity).apply { background = shape(0x40FFFFFF, 3) },
            LinearLayout.LayoutParams(dp(38), dp(4)).apply { gravity = Gravity.CENTER_HORIZONTAL; topMargin = dp(8) })
        val head = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(20), dp(10), dp(14), dp(4))
        }
        head.addView(text(activity.getString(R.string.phone_player_watch_comments), 20f, bold = true),
            LinearLayout.LayoutParams(0, -2, 1f))
        pill = text("", 12f, accent, bold = true).apply {
            background = shape(tint, 14)
            setPadding(dp(10), dp(4), dp(10), dp(4))
            visibility = View.GONE
        }
        head.addView(pill)
        head.addView(text("ⓘ", 18f, secondary).apply {
            gravity = Gravity.CENTER
            contentDescription = "Comment guidelines"
            setOnClickListener { activity.bumpControls(); rules(accept = false) }
        }, LinearLayout.LayoutParams(dp(36), dp(32)).apply { leftMargin = dp(4) })
        head.addView(text("✕", 15f, secondary).apply {
            gravity = Gravity.CENTER
            background = shape(tint, 16)
            setOnClickListener { close() }
        }, LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(10) })
        sheet.addView(head)

        // Top / Newest: Material primary tabs (label, accent underline, hairline below)
        val seg = LinearLayout(activity)
        fun tab(label: String, id: String): TextView {
            val t = text(label, 14f, secondary, bold = true).apply {
                gravity = Gravity.CENTER
                setPadding(0, dp(12), 0, dp(12))
                setOnClickListener { selectSort(id) }
            }
            seg.addView(t, LinearLayout.LayoutParams(0, -2, 1f))
            return t
        }
        segTop = tab("Top", "top"); segNew = tab("Newest", "new")
        // the accent underline slides between the two tabs
        indicator = View(activity).apply {
            background = GradientDrawable().apply {
                setColor(accent)
                cornerRadii = floatArrayOf(dp(3).toFloat(), dp(3).toFloat(), dp(3).toFloat(), dp(3).toFloat(), 0f, 0f, 0f, 0f)
            }
        }
        val tabs = FrameLayout(activity)
        tabs.addView(seg, FrameLayout.LayoutParams(-1, -2))
        tabs.addView(indicator, FrameLayout.LayoutParams(0, dp(3), Gravity.BOTTOM))
        tabs.addOnLayoutChangeListener { v, l, _, r, _, _, _, _, _ ->
            val half = (r - l) / 2
            if (indicator.layoutParams.width != half) {
                indicator.layoutParams = (indicator.layoutParams as FrameLayout.LayoutParams).apply { width = half }
            }
            indicator.translationX = if (sort == "new") half.toFloat() else 0f
        }
        sheet.addView(tabs, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
        sheet.addView(View(activity).apply { setBackgroundColor(0x24FFFFFF) }, LinearLayout.LayoutParams(-1, dp(1)))
        paintSort()

        // the list
        listAdapter = Adapter()
        recycler = RecyclerView(activity).apply {
            layoutManager = LinearLayoutManager(activity)
            adapter = listAdapter
            itemAnimator = null
            overScrollMode = View.OVER_SCROLL_NEVER
            val swipe = android.view.GestureDetector(activity, object : android.view.GestureDetector.SimpleOnGestureListener() {
                override fun onFling(a: android.view.MotionEvent?, b: android.view.MotionEvent, vx: Float, vy: Float): Boolean {
                    if (a == null || Math.abs(vx) < Math.abs(vy) * 1.5f || Math.abs(b.x - a.x) < dp(60)) return false
                    selectSort(if (vx < 0) "new" else "top")
                    return true
                }
            })
            addOnItemTouchListener(object : RecyclerView.SimpleOnItemTouchListener() {
                override fun onInterceptTouchEvent(rv: RecyclerView, e: android.view.MotionEvent): Boolean { swipe.onTouchEvent(e); return false }
            })
            addOnScrollListener(object : RecyclerView.OnScrollListener() {
                override fun onScrolled(rv: RecyclerView, dx: Int, dy: Int) {
                    val lm = rv.layoutManager as LinearLayoutManager
                    if (dy > 0 && next != null && !paging && lm.findLastVisibleItemPosition() >= rows.size - 4) loadMore()
                }
                override fun onScrollStateChanged(rv: RecyclerView, state: Int) {
                    if (state == RecyclerView.SCROLL_STATE_DRAGGING) hideKeyboard()
                }
            })
        }
        sheet.addView(recycler, LinearLayout.LayoutParams(-1, 0, 1f))

        // pinned composer
        composerHost = FrameLayout(activity).apply {
            setBackgroundColor(0x33000000)
            setPadding(dp(12), dp(10), dp(12), dp(12))
        }
        sheet.addView(composerHost, LinearLayout.LayoutParams(-1, -2))

        // the window: the whole screen, sheet docked bottom (or to the right in landscape)
        val frame = FrameLayout(activity)
        val params = if (landscape) {
            FrameLayout.LayoutParams(minOf(dp(380), metrics.widthPixels / 2), -1, Gravity.END)
                .apply { setMargins(0, dp(16), dp(16), dp(16)) }
        } else {
            FrameLayout.LayoutParams(-1, -1, Gravity.BOTTOM).apply { topMargin = minOf((metrics.widthPixels * 9f / 16f).toInt() + dp(64), (metrics.heightPixels * 0.45f).toInt()) }
        }
        val normalTop = params.topMargin
        frame.addView(sheet, params)
        frame.background = scrim
        frame.setOnClickListener { close() }
        // keep the composer above the keyboard and the sheet clear of the system bars
        ViewCompat.setOnApplyWindowInsetsListener(frame) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            val ime = insets.getInsets(WindowInsetsCompat.Type.ime())
            v.setPadding(0, bars.top, 0, maxOf(bars.bottom, ime.bottom))
            if (!landscape) {
                val want = if (ime.bottom > 0) dp(8) else normalTop
                if (params.topMargin != want) { params.topMargin = want; sheet.layoutParams = params }
            }
            insets
        }

        val d = Dialog(activity, android.R.style.Theme_Translucent_NoTitleBar)
        dialog = d
        d.setContentView(frame)
        d.setOnKeyListener { _, key, ev ->
            if (key == android.view.KeyEvent.KEYCODE_BACK && ev.action == android.view.KeyEvent.ACTION_UP) { close(); true } else key == android.view.KeyEvent.KEYCODE_BACK
        }
        d.setOnDismissListener {
            alive = false
            generation++
            activity.handler.removeCallbacksAndMessages(this)
            activity.bumpControls()
        }
        d.window?.apply {
            WindowCompat.setDecorFitsSystemWindows(this, false)
            setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
            @Suppress("DEPRECATION")
            decorView.systemUiVisibility = activity.window.decorView.systemUiVisibility
        }
        d.show()
        ViewCompat.requestApplyInsets(frame)
        sheet.post {
            if (landscape) {
                sheet.translationX = sheet.width.toFloat()
                sheet.animate().translationX(0f).setDuration(220).setInterpolator(android.view.animation.DecelerateInterpolator()).start()
            } else {
                sheet.translationY = sheet.height.toFloat()
                sheet.animate().translationY(0f).setDuration(220).setInterpolator(android.view.animation.DecelerateInterpolator()).start()
            }
            android.animation.ValueAnimator.ofInt(0, 255).apply {
                duration = 220
                addUpdateListener { scrim.alpha = it.animatedValue as Int }
            }.start()
        }
        start()
    }

    /** Asks what this account may do and which thread this is, then loads the list. */
    private fun start() {
        setRows(skeletons())
        drawComposer()
        call("open") { r ->
            when {
                r["ok"] != true -> setRows(listOf(Row.Message("Couldn't load comments", r["message"] as? String, retry = true)))
                r["available"] != true -> setRows(listOf(Row.Message("No comments here yet", "Comments aren't available for this title yet.", retry = false)))
                else -> {
                    signedIn = r["signedIn"] == true
                    kids = r["kids"] == true
                    me = r["me"] as? Map<*, *> ?: emptyMap<String, Any>()
                    (r["label"] as? String)?.takeIf { it.isNotEmpty() }?.let { pill.text = it; pill.visibility = View.VISIBLE }
                    drawComposer()
                    reload()
                }
            }
        }
    }

    private fun paintSort() {
        segTop.setTextColor(if (sort == "top") accent else secondary)
        segNew.setTextColor(if (sort == "new") accent else secondary)
    }

    private lateinit var indicator: View
    private lateinit var sheet: LinearLayout

    /** What's typed so far, kept when the composer is redrawn (a refresh must never eat it). */
    private var draft = ""
    private var closing = false
    private val scrim = ColorDrawable(0x73000000)

    /** Slides the sheet away and fades the scrim, then closes. */
    private fun close() {
        if (closing) return
        closing = true
        hideKeyboard()
        val away = if (sheet.parent is FrameLayout && (sheet.layoutParams as FrameLayout.LayoutParams).gravity and Gravity.END != 0) sheet.width.toFloat() else sheet.height.toFloat()
        val landscapeSheet = (sheet.layoutParams as FrameLayout.LayoutParams).gravity and Gravity.END != 0
        val fx = sheet.animate().setDuration(200).setInterpolator(android.view.animation.AccelerateInterpolator())
        if (landscapeSheet) fx.translationX(away) else fx.translationY(away)
        fx.withEndAction { dialog?.dismiss() }.start()
        android.animation.ValueAnimator.ofInt(0x73, 0).apply {
            duration = 200
            addUpdateListener { scrim.alpha = ((it.animatedValue as Int) * 255 / 0x73).coerceIn(0, 255) }
        }.start()
    }

    private fun selectSort(id: String) {
        if (sort == id) return
        val dir = if (id == "new") 1 else -1
        sort = id
        paintSort()
        indicator.animate().translationX(if (id == "new") (indicator.layoutParams.width).toFloat() else 0f)
            .setDuration(240).setInterpolator(android.view.animation.DecelerateInterpolator()).start()
        // the list slides out, the skeleton slides in from the side you moved towards
        val shift = recycler.width * 0.18f
        recycler.animate().translationX(-dir * shift).alpha(0f).setDuration(110).withEndAction {
            reload()
            recycler.translationX = dir * shift
            recycler.animate().translationX(0f).alpha(1f).setDuration(200)
                .setInterpolator(android.view.animation.DecelerateInterpolator()).start()
        }.start()
    }

    private fun hideKeyboard() {
        val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        imm.hideSoftInputFromWindow(recycler.windowToken, 0)
    }

    // ---- the list data ----

    private fun setRows(list: List<Row>) {
        rows.clear(); rows.addAll(list)
        listAdapter.notifyDataSetChanged()
    }

    private fun skeletons(): List<Row> = List(4) { Row.Loading }

    private fun empty() = Row.Message("No comments yet", "Be the first to say something about this one.", retry = false)

    private fun reload() {
        val gen = ++generation
        next = null; paging = false
        setRows(skeletons())
        call("list", mapOf("sort" to sort)) { r ->
            if (gen != generation) return@call
            if (r["ok"] != true) {
                setRows(listOf(Row.Message("Couldn't load comments", r["message"] as? String, retry = true)))
                return@call
            }
            val nowPaused = r["paused"] == true
            if (nowPaused != paused) { paused = nowPaused; drawComposer() }
            val list = ArrayList<Row>()
            for (c in (r["pinned"] as? List<*>).orEmpty() + (r["items"] as? List<*>).orEmpty()) {
                (c as? Map<*, *>)?.let { list.add(Row.Item(CommentRow(id(it), 0, it))) }
            }
            if (list.isEmpty()) list.add(empty())
            next = r["next"] as? Map<*, *>
            setRows(list)
        }
    }

    private fun loadMore() {
        val gen = generation
        paging = true
        rows.add(Row.Loading); listAdapter.notifyItemInserted(rows.size - 1)
        call("list", mapOf("sort" to sort, "after" to next)) { r ->
            if (gen != generation) return@call
            paging = false
            val at = rows.indexOfLast { it is Row.Loading }
            if (at >= 0) { rows.removeAt(at); listAdapter.notifyItemRemoved(at) }
            if (r["ok"] != true) { next = null; activity.toast(r["message"] as? String ?: "Couldn't load more."); return@call }
            val added = (r["items"] as? List<*>).orEmpty().mapNotNull { (it as? Map<*, *>)?.let { m -> Row.Item(CommentRow(id(m), 0, m)) } }
            val first = rows.size
            rows.addAll(added)
            listAdapter.notifyItemRangeInserted(first, added.size)
            next = r["next"] as? Map<*, *>
        }
    }

    private fun id(c: Map<*, *>) = (c["id"] as Number).toLong()

    private fun positionOf(row: CommentRow) = rows.indexOfFirst { it is Row.Item && it.row === row }

    private fun toggleReplies(row: CommentRow) {
        val at = positionOf(row)
        if (at < 0 || row.loadingReplies) return
        if (row.open) { collapse(row, at); return }
        row.open = true; row.loadingReplies = true
        listAdapter.notifyItemChanged(at)
        val gen = generation
        call("list", mapOf("parent" to row.id, "sort" to "new")) { r ->
            if (gen != generation) return@call
            row.loadingReplies = false
            val pos = positionOf(row)
            if (pos < 0) return@call
            if (r["ok"] != true) {
                row.open = false
                listAdapter.notifyItemChanged(pos)
                activity.toast(r["message"] as? String ?: "Something went wrong.")
                return@call
            }
            val children = (r["items"] as? List<*>).orEmpty().mapNotNull { (it as? Map<*, *>)?.let { m -> Row.Item(CommentRow(id(m), 1, m)) } }
            rows.addAll(pos + 1, children)
            listAdapter.notifyItemChanged(pos)
            listAdapter.notifyItemRangeInserted(pos + 1, children.size)
        }
    }

    private fun collapse(row: CommentRow, at: Int) {
        var end = at + 1
        while (end < rows.size && (rows[end] as? Row.Item)?.row?.depth == 1) end++
        row.open = false
        if (end > at + 1) {
            for (i in end - 1 downTo at + 1) rows.removeAt(i)
            listAdapter.notifyItemRangeRemoved(at + 1, end - at - 1)
        }
        listAdapter.notifyItemChanged(at)
    }

    // ---- voting, menu ----

    private fun cast(row: CommentRow, wanted: Int) {
        if (!signedIn) { activity.toast("Sign in to join the comments."); return }
        if (row.data["mine"] == true) { activity.toast("You can't vote on your own comment."); return }
        val beforeVote = row.vote
        val beforeScore = row.score
        val now = if (row.vote == wanted) 0 else wanted
        row.score += now - row.vote; row.vote = now              // shown at once
        listAdapter.notifyItemChanged(positionOf(row))
        call("vote", mapOf("id" to row.id, "value" to now)) { r ->
            if (r["ok"] == true) (r["score"] as? Number)?.let { row.score = it.toInt() }
            else { row.vote = beforeVote; row.score = beforeScore; activity.toast(r["message"] as? String ?: "Something went wrong.") }
            val pos = positionOf(row)
            if (pos >= 0) listAdapter.notifyItemChanged(pos)
        }
    }

    private fun menu(row: CommentRow) {
        val mine = row.data["mine"] == true
        val labels = if (mine) arrayOf("Copy", "Delete") else arrayOf("Copy", "Report", "Block this person")
        PhonePlayerSheet(activity)
            .setTitle(row.data["name"] as? String ?: "")
            .setItems(labels) { _, which ->
                when (labels[which]) {
                    "Copy" -> {
                        val cm = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        cm.setPrimaryClip(ClipData.newPlainText("comment", row.data["body"] as? String ?: ""))
                        activity.toast("Copied")
                    }
                    "Delete" -> call("delete", mapOf("id" to row.id)) { r ->
                        if (r["ok"] == true) removeRow(row) else activity.toast(r["message"] as? String ?: "Something went wrong.")
                    }
                    "Report" -> call("report", mapOf("id" to row.id)) { r ->
                        activity.toast(if (r["ok"] == true) "Reported. Thank you." else r["message"] as? String ?: "Something went wrong.")
                    }
                    else -> call("block", mapOf("id" to row.id)) { r ->
                        if (r["ok"] == true) { activity.toast("Blocked"); reload() } else activity.toast(r["message"] as? String ?: "Something went wrong.")
                    }
                }
            }.let { with(activity) { it.showForPlayer() } }
    }

    private fun removeRow(row: CommentRow) {
        val at = positionOf(row)
        if (at < 0) return
        var end = at + 1
        if (row.depth == 0) while (end < rows.size && (rows[end] as? Row.Item)?.row?.depth == 1) end++
        for (i in end - 1 downTo at) rows.removeAt(i)
        listAdapter.notifyItemRangeRemoved(at, end - at)
        if (rows.isEmpty()) setRows(listOf(empty()))
    }

    // ---- the pinned bar at the bottom ----

    private fun drawComposer() {
        composerHost.removeAllViews()
        startReplyUi = null
        val hasName = !(me["username"] as? String).isNullOrEmpty()
        val note: String
        var step: (() -> Unit)? = null
        when {
            kids -> note = "Kids profiles can't comment."
            !signedIn -> note = "Sign in to join the conversation."
            paused -> note = "Comments are paused here for now."
            me["banned"] == true -> note = if (me["permanent"] == true) "Commenting is turned off on this account."
                else "Commenting is paused on your account."
            me["verified"] != true -> { note = "Verify to join the conversation"; step = { verify() } }
            !hasName -> { note = "Pick a username to comment"; step = { pickUsername() } }
            me["rules"] != true -> { note = "Read and accept the comment rules"; step = { rules(accept = true) } }
            else -> { composerHost.addView(composer()); return }
        }
        val bar = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            background = shape(if (step != null) accentWash else tint, 22)
            setPadding(dp(16), dp(12), dp(8), dp(12))
        }
        bar.addView(text(note, 14f, if (step != null) accent else secondary, bold = step != null), LinearLayout.LayoutParams(0, -2, 1f))
        step?.let { go ->
            bar.addView(text("›", 22f, accent).apply { setPadding(dp(8), 0, dp(10), 0) })
            bar.setOnClickListener { activity.bumpControls(); go() }
        }
        composerHost.addView(bar)
    }

    private fun composer(): View {
        val col = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val replying = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(46), 0, dp(4), dp(6))
            visibility = View.GONE
        }
        val replyText = text("", 12.5f, secondary).apply { maxLines = 1 }
        replying.addView(replyText, LinearLayout.LayoutParams(0, -2, 1f))
        replying.addView(text("✕", 14f, secondary).apply {
            setPadding(dp(10), dp(4), dp(10), dp(4))
            setOnClickListener { replyTo = null; replying.visibility = View.GONE }
        })
        col.addView(replying)

        val input = EditText(activity).apply {
            hint = "Add a comment…"
            setHintTextColor(secondary)
            setTextColor(Color.WHITE)
            textSize = 14.5f
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            maxLines = 4
            filters = arrayOf(InputFilter.LengthFilter(500))
            background = shape(tint, 22)
            setPadding(dp(14), dp(10), dp(14), dp(10))
        }
        // select text -> Bold / Italic / Spoiler join the usual Cut / Copy menu
        input.customSelectionActionModeCallback = object : android.view.ActionMode.Callback {
            private fun wrap(mark: String) {
                val a = input.selectionStart; val b = input.selectionEnd
                if (a < 0 || b <= a) return
                input.text.insert(b, mark); input.text.insert(a, mark)
                input.setSelection(a + mark.length, b + mark.length)
            }
            override fun onCreateActionMode(mode: android.view.ActionMode, menu: android.view.Menu): Boolean {
                menu.add(0, 9001, 0, "Bold"); menu.add(0, 9002, 1, "Italic"); menu.add(0, 9003, 2, "Spoiler")
                return true
            }
            override fun onPrepareActionMode(mode: android.view.ActionMode, menu: android.view.Menu) = false
            override fun onActionItemClicked(mode: android.view.ActionMode, item: android.view.MenuItem): Boolean {
                val mark = when (item.itemId) { 9001 -> "**"; 9002 -> "*"; 9003 -> "||"; else -> return false }
                wrap(mark); mode.finish(); return true
            }
            override fun onDestroyActionMode(mode: android.view.ActionMode) {}
        }
        input.minHeight = dp(44)
        input.gravity = Gravity.CENTER_VERTICAL
        input.setPadding(dp(16), dp(8), dp(16), dp(8))
        val send = Icon(activity, "M2.5 21.5L23 12 2.5 2.5 2.5 10l14 2-14 2z").apply {
            background = shape(tint2, 22)
            tintTo(secondary)
            isEnabled = false
        }
        val initial = ((me["username"] as? String).orEmpty().take(1).ifEmpty { "?" }).uppercase()
        val myAvatar = text(initial, 16f, 0xFF14120B.toInt(), bold = true).apply {
            gravity = Gravity.CENTER
            background = avatarBg((me["username"] as? String).orEmpty())
        }
        // no baseline alignment: it pinned the avatar to the field's first text line
        val row = LinearLayout(activity).apply { gravity = Gravity.BOTTOM; isBaselineAligned = false }
        val fmt = Icon(activity, "M3 6h18v2.2H3zM3 11h18v2.2H3zM3 16h12v2.2H3z").apply {
            tintTo(secondary)
            setOnClickListener { activity.bumpControls() }
        }
        row.addView(myAvatar, LinearLayout.LayoutParams(dp(44), dp(44)).apply { rightMargin = dp(8) })
        row.addView(input, LinearLayout.LayoutParams(0, -2, 1f))
        row.addView(fmt, LinearLayout.LayoutParams(dp(44), dp(44)).apply { leftMargin = dp(2) })
        row.addView(send, LinearLayout.LayoutParams(dp(44), dp(44)).apply { leftMargin = dp(2) })
        col.addView(row)

        // formatting row: B / I / spoiler, shown by the three-line button
        fun mark(m: String) {
            val a = input.selectionStart; val b = input.selectionEnd
            if (a < 0) return
            if (b > a) { input.text.insert(b, m); input.text.insert(a, m); input.setSelection(a + m.length, b + m.length) }
            else { input.text.insert(a, m + m); input.setSelection(a + m.length) }
            input.requestFocus()
        }
        val tools = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; visibility = View.GONE; setPadding(dp(52), dp(8), 0, 0) }
        fun tool(v: View, m: String) { v.background = shape(tint, 12); v.setOnClickListener { mark(m) }; tools.addView(v, LinearLayout.LayoutParams(dp(46), dp(38)).apply { rightMargin = dp(8) }) }
        tool(text("B", 16f, Color.WHITE, bold = true).apply { gravity = Gravity.CENTER }, "**")
        tool(text("I", 16f, Color.WHITE).apply { gravity = Gravity.CENTER; setTypeface(typeface, Typeface.ITALIC) }, "*")
        tool(Icon(activity, eyeOff()).apply { tintTo(Color.WHITE) }, "||")
        col.addView(tools)
        fmt.setOnClickListener { tools.visibility = if (tools.visibility == View.VISIBLE) View.GONE else View.VISIBLE }
        val counter = text("", 12f, secondary).apply { gravity = Gravity.END; setPadding(0, dp(4), dp(52), 0); visibility = View.GONE }
        col.addView(counter)

        input.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun afterTextChanged(s: Editable?) {
                val has = !s.isNullOrBlank()
                send.isEnabled = has
                send.background = shape(if (has) accent else tint2, 22)
                send.tintTo(if (has) Color.BLACK else secondary)
                val n = s?.length ?: 0
                counter.visibility = if (n > 400) View.VISIBLE else View.GONE
                counter.text = "$n / 500"
                draft = s?.toString().orEmpty()
                s?.let { styleLive(it) }
            }
        })

        if (draft.isNotEmpty()) { input.setText(draft); input.setSelection(draft.length) }

        send.setOnClickListener {
            val body = input.text.toString().trim()
            if (body.isEmpty() || !send.isEnabled) return@setOnClickListener
            send.isEnabled = false
            val target = replyTo
            call("post", mapOf("body" to body, "spoiler" to false, "parent" to target?.id)) { r ->
                send.isEnabled = input.text.isNotBlank()
                if (r["ok"] != true) { refused(r); return@call }
                input.setText("")
                replyTo = null; replying.visibility = View.GONE
                hideKeyboard()
                val c = r["comment"] as? Map<*, *> ?: return@call
                if (target == null) {
                    if (rows.size == 1 && rows[0] is Row.Message) setRows(emptyList())
                    rows.add(0, Row.Item(CommentRow(id(c), 0, c)))
                    listAdapter.notifyItemInserted(0)
                    recycler.scrollToPosition(0)
                } else {
                    target.replies += 1
                    val pos = positionOf(target)
                    if (pos >= 0) {
                        if (target.open) collapse(target, pos)
                        toggleReplies(target)     // reopens with the new reply in it
                    }
                }
            }
        }
        startReplyUi = { parent ->
            replyTo = parent
            replyText.text = "Replying to ${parent.data["name"] ?: ""}"
            replying.visibility = View.VISIBLE
            input.requestFocus()
            val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            imm.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
        }
        return col
    }

    private fun startReply(row: CommentRow) {
        val ui = startReplyUi
        if (ui == null) { activity.toast("Verify your account first to reply."); return }
        ui(row)
    }

    /** The server said no: say why, and open the step that was missing. */
    private fun refused(r: Map<*, *>) {
        activity.toast(r["message"] as? String ?: "Something went wrong.")
        when (r["code"]) {
            "NOT_VERIFIED" -> verify()
            "USERNAME_REQUIRED" -> pickUsername()
            "RULES_NOT_ACCEPTED" -> rules(accept = true)
        }
    }

    // ---- getting an account ready to comment ----

    private fun stepSheet(title: String, build: (LinearLayout, () -> Unit) -> Unit) {
        val box = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(20), 0, dp(20), dp(8)) }
        var shown: AlertDialog? = null
        build(box) { shown?.dismiss() }
        shown = with(activity) { PhonePlayerSheet(this).setTitle(title).setView(box).showForPlayer() }
        shown?.window?.clearFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
    }

    private fun verify() = stepSheet("Verify to comment") { box, close ->
        box.addView(text("Link a Discord or Telegram account once. We keep only a private fingerprint of it, to stop ban evasion.", 14f, secondary))
        val status = text("", 13f, secondary).apply { setPadding(0, dp(12), 0, 0) }
        fun go(provider: String) {
            call("startLink", mapOf("provider" to provider)) { r ->
                if (r["ok"] != true) { status.text = r["message"] as? String ?: "Something went wrong."; return@call }
                runCatching { activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(r["url"] as String)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
                status.text = "Finish in the app that opened, then come back. Waiting…"
                waitForVerified(System.currentTimeMillis() + 10 * 60_000L) { ok ->
                    if (ok) close() else status.text = "That link expired. Start again."
                }
            }
        }
        box.addView(button("Continue with Discord", true) { go("discord") },
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(16) })
        box.addView(button("Continue with Telegram", false) { go("telegram") },
            LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        box.addView(status)
    }

    private fun waitForVerified(deadline: Long, done: (Boolean) -> Unit) {
        if (!alive) return
        call("me") { r ->
            val m = r["me"] as? Map<*, *>
            if (m != null) me = m
            when {
                m?.get("verified") == true -> { drawComposer(); done(true) }
                System.currentTimeMillis() > deadline -> done(false)
                else -> activity.handler.postAtTime(Runnable { waitForVerified(deadline, done) }, this, SystemClock.uptimeMillis() + 3000)
            }
        }
    }

    private fun pickUsername() = stepSheet("Pick a username") { box, close ->
        box.addView(text("Shown on every comment, on all your profiles. You can change it once a month.", 14f, secondary))
        val input = EditText(activity).apply {
            hint = "username"
            setHintTextColor(secondary)
            setTextColor(Color.WHITE)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            filters = arrayOf(InputFilter.LengthFilter(20))
            background = shape(tint, 14)
            setPadding(dp(16), dp(12), dp(16), dp(12))
        }
        val error = text("", 13f, accent).apply { setPadding(dp(4), dp(6), 0, 0) }
        box.addView(input, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(14) })
        box.addView(text("3–20 letters, numbers, _ .", 12f, secondary).apply { setPadding(dp(4), dp(6), 0, 0) })
        box.addView(error)
        box.addView(button("Save", true) {
            call("setUsername", mapOf("name" to input.text.toString())) { r ->
                if (r["ok"] == true) { (r["me"] as? Map<*, *>)?.let { me = it }; drawComposer(); close() }
                else error.text = r["message"] as? String ?: "Something went wrong."
            }
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
    }

    /** The guidelines. With [accept] it is the step before a first comment; without, it is just to read. */
    private fun rules(accept: Boolean = true) = stepSheet(if (accept) "Comment rules" else "Comment guidelines") { box, close ->
        box.addView(text("Keep it friendly. We want people to enjoy talking about what they watch.", 14f, secondary)
            .apply { setPadding(0, 0, 0, dp(12)) })
        for ((head, line) in listOf(
            "Be kind" to "No hate, harassment, threats or personal attacks.",
            "Mark spoilers" to "Select text and tap Spoiler, or wrap a part in ||double bars||.",
            "Stay on topic" to "No spam, ads, self-promotion or links to pirated content.",
            "Respect the team" to "Moderators can hide comments and pause accounts. Repeat or serious breaks can end in a ban.",
        )) {
            box.addView(text(head, 14.5f, Color.WHITE, bold = true))
            box.addView(text(line, 13.5f, secondary).apply { setPadding(0, dp(1), 0, dp(10)) })
        }
        box.addView(text("See something wrong? Use ⋯ → Report on that comment.", 12.5f, secondary)
            .apply { setPadding(0, dp(2), 0, dp(8)) })
        box.addView(button(if (accept) "I agree" else "Got it", true) {
            if (!accept) { close(); return@button }
            call("acceptRules") { r ->
                if (r["ok"] == true) { (r["me"] as? Map<*, *>)?.let { me = it }; drawComposer(); close() }
                else activity.toast(r["message"] as? String ?: "Something went wrong.")
            }
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) })
    }

    // ---- drawing rows ----

    private fun ago(createdMs: Long): String {
        val m = (System.currentTimeMillis() - createdMs) / 60000
        return when {
            m < 1 -> "now"
            m < 60 -> "${m}m"
            m < 1440 -> "${m / 60}h"
            m < 43200 -> "${m / 1440}d"
            m < 525600 -> "${m / 43200}mo"
            else -> "${m / 525600}y"
        }
    }

    private val palette = intArrayOf(
        0xFFE9C46A.toInt(), 0xFF8FB8E8.toInt(), 0xFF7BC47F.toInt(),
        0xFFB79AE0.toInt(), 0xFFE89A8F.toInt(), 0xFF6FCBC4.toInt(),
    )

    private fun avatarBg(name: String): GradientDrawable {
        val color = palette[(name.lowercase().hashCode() and 0x7fffffff) % palette.size]
        // a fresh drawable per view: a shared one takes its bounds from whichever view drew last
        return GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(color) }
    }

    /** Shows a profile photo in [view] once it has loaded; until then (or if it fails) the letter stays. */
    private fun loadPhoto(url: String, view: android.widget.ImageView) {
        view.tag = url
        photos.get(url)?.let { view.setImageBitmap(it); return }
        view.setImageDrawable(null)
        if (!url.startsWith("https://") || !loading.add(url)) return
        Thread {
            val bmp = runCatching {
                val c = java.net.URL(url).openConnection() as java.net.HttpURLConnection
                c.connectTimeout = 8000; c.readTimeout = 8000
                c.inputStream.use { input ->
                    val bytes = input.readBytes().takeIf { it.size <= 2_000_000 } ?: return@use null
                    val o = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size, o)
                    var sample = 1
                    while (o.outWidth / sample > 192) sample *= 2
                    android.graphics.BitmapFactory.decodeByteArray(bytes, 0, bytes.size,
                        android.graphics.BitmapFactory.Options().apply { inSampleSize = sample })
                }
            }.getOrNull()
            activity.runOnUiThread {
                loading.remove(url)
                if (bmp != null) {
                    photos.put(url, bmp)
                    if (alive && view.tag == url) view.setImageBitmap(bmp)
                }
            }
        }.start()
    }

    // ||spoiler||, **bold**, *italic*
    private val marked = Regex("\\|\\|(.+?)\\|\\||\\*\\*(.+?)\\*\\*|\\*(.+?)\\*", RegexOption.DOT_MATCHES_ALL)

    /** Styles the markers as you type, so bold looks bold in the field. */
    private fun styleLive(e: Editable) {
        for (o in e.getSpans(0, e.length, android.text.style.StyleSpan::class.java)) e.removeSpan(o)
        for (o in e.getSpans(0, e.length, BackgroundColorSpan::class.java)) e.removeSpan(o)
        for (m in marked.findAll(e)) {
            val r = m.range
            when {
                m.groups[1] != null -> e.setSpan(BackgroundColorSpan(0x55E9C46A), r.first, r.last + 1, 0)
                m.groups[2] != null -> e.setSpan(android.text.style.StyleSpan(Typeface.BOLD), r.first, r.last + 1, 0)
                else -> e.setSpan(android.text.style.StyleSpan(Typeface.ITALIC), r.first, r.last + 1, 0)
            }
        }
    }

    private fun bodyText(raw: String, revealed: Boolean): CharSequence {
        if (!raw.contains("||") && !raw.contains('*')) return raw
        val sb = SpannableStringBuilder()
        var i = 0
        for (m in marked.findAll(raw)) {
            sb.append(raw, i, m.range.first)
            val start = sb.length
            val g = m.groups
            sb.append((g[1] ?: g[2] ?: g[3])!!.value)
            when {
                g[1] != null -> if (!revealed) {
                    sb.setSpan(BackgroundColorSpan(spoilerInk), start, sb.length, 0)
                    sb.setSpan(ForegroundColorSpan(spoilerInk), start, sb.length, 0)
                }
                g[2] != null -> sb.setSpan(android.text.style.StyleSpan(Typeface.BOLD), start, sb.length, 0)
                else -> sb.setSpan(android.text.style.StyleSpan(Typeface.ITALIC), start, sb.length, 0)
            }
            i = m.range.last + 1
        }
        return sb.append(raw, i, raw.length)
    }

    /** Eye with a slash through it (spoiler), on the same 24 x 24 box. */
    private fun eyeOff() = android.graphics.Path().apply {
        moveTo(2f, 12f); quadTo(12f, 3f, 22f, 12f); quadTo(12f, 21f, 2f, 12f); close()
        addCircle(12f, 12f, 3.2f, android.graphics.Path.Direction.CCW)
        moveTo(4.2f, 20.2f); lineTo(3f, 19f); lineTo(19.8f, 3.8f); lineTo(21f, 5f); close()
    }

    /** A small vector glyph from SVG path data (24 x 24 box), drawn centred. */
    private inner class Icon(ctx: Context, private val path: android.graphics.Path) : View(ctx) {
        constructor(ctx: Context, data: String) : this(ctx, androidx.core.graphics.PathParser.createPathFromPathData(data))
        private val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        fun tintTo(c: Int) { paint.color = c; invalidate() }
        override fun onDraw(c: android.graphics.Canvas) {
            val k = minOf(width, height) * 0.5f / 24f
            c.save(); c.translate((width - 24 * k) / 2f, (height - 24 * k) / 2f); c.scale(k, k)
            c.drawPath(path, paint); c.restore()
        }
    }

    /** A comment-shaped placeholder with a soft light sweeping across it. */
    private inner class Shimmer(ctx: Context) : View(ctx) {
        private val base = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG).apply { color = 0x1AFFFFFF }
        private val shine = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
        private val shape = android.graphics.Path()
        private val m = android.graphics.Matrix()
        private var t = 0f
        private val anim = android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 1300; repeatCount = android.animation.ValueAnimator.INFINITE
            interpolator = android.view.animation.LinearInterpolator()
            addUpdateListener { t = it.animatedValue as Float; invalidate() }
        }
        override fun onAttachedToWindow() { super.onAttachedToWindow(); anim.start() }
        override fun onDetachedFromWindow() { anim.cancel(); super.onDetachedFromWindow() }
        override fun onSizeChanged(w: Int, h: Int, ow: Int, oh: Int) {
            shape.reset()
            val pad = dp(16).toFloat(); val r = dp(17).toFloat(); val x = pad + r * 2 + dp(10)
            shape.addCircle(pad + r, dp(26).toFloat(), r, android.graphics.Path.Direction.CW)
            fun bar(top: Int, frac: Float, hgt: Int = 11) =
                shape.addRoundRect(x, dp(top).toFloat(), x + (w - x - pad) * frac, dp(top + hgt).toFloat(), dp(5).toFloat(), dp(5).toFloat(), android.graphics.Path.Direction.CW)
            bar(14, 0.36f); bar(36, 0.9f); bar(56, 0.62f); bar(78, 0.24f, 18)
            val band = w * 0.45f
            shine.shader = android.graphics.LinearGradient(0f, 0f, band, 0f, intArrayOf(0x00FFFFFF, 0x2EFFFFFF, 0x00FFFFFF), null, android.graphics.Shader.TileMode.CLAMP)
        }
        override fun onDraw(c: android.graphics.Canvas) {
            c.drawPath(shape, base)
            m.setTranslate(-width * 0.45f + t * width * 1.45f, 0f)
            shine.shader.setLocalMatrix(m)
            c.drawPath(shape, shine)
        }
    }

    private inner class Adapter : RecyclerView.Adapter<RecyclerView.ViewHolder>() {
        override fun getItemCount() = rows.size
        override fun getItemViewType(position: Int) = when (rows[position]) {
            is Row.Item -> 0
            is Row.Message -> 1
            Row.Loading -> 2
        }

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): RecyclerView.ViewHolder = when (viewType) {
            0 -> ItemHolder()
            1 -> MessageHolder()
            else -> object : RecyclerView.ViewHolder(Shimmer(activity).apply {
                layoutParams = RecyclerView.LayoutParams(-1, dp(104))
            }) {}
        }

        override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {
            when (holder) {
                is ItemHolder -> holder.bind((rows[position] as Row.Item).row)
                is MessageHolder -> holder.bind(rows[position] as Row.Message)
            }
        }
    }

    private inner class MessageHolder : RecyclerView.ViewHolder(LinearLayout(activity)) {
        private val box = itemView as LinearLayout
        private val title = text("", 16f, Color.WHITE, bold = true).apply { gravity = Gravity.CENTER }
        private val sub = text("", 13.5f, secondary).apply { gravity = Gravity.CENTER; setPadding(dp(8), dp(4), dp(8), 0) }
        private val retry = button("Try again", true) { start() }

        init {
            box.orientation = LinearLayout.VERTICAL
            box.gravity = Gravity.CENTER_HORIZONTAL
            box.setPadding(dp(24), dp(40), dp(24), dp(40))
            box.layoutParams = RecyclerView.LayoutParams(-1, -2)
            box.addView(title); box.addView(sub)
            box.addView(retry, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(16) })
        }

        fun bind(m: Row.Message) {
            title.text = m.title
            sub.text = m.body ?: ""
            sub.visibility = if (m.body.isNullOrEmpty()) View.GONE else View.VISIBLE
            retry.visibility = if (m.retry) View.VISIBLE else View.GONE
        }
    }

    private inner class ItemHolder : RecyclerView.ViewHolder(LinearLayout(activity)) {
        private val root = itemView as LinearLayout
        private val avatar = text("", 14f, 0xFF14120B.toInt(), bold = true).apply { gravity = Gravity.CENTER }
        private val photo = android.widget.ImageView(activity).apply { scaleType = android.widget.ImageView.ScaleType.CENTER_CROP }
        private val avatarBox = FrameLayout(activity).apply {
            clipToOutline = true
            outlineProvider = object : android.view.ViewOutlineProvider() {
                override fun getOutline(v: View, o: android.graphics.Outline) { o.setOval(0, 0, v.width, v.height) }
            }
            addView(avatar, FrameLayout.LayoutParams(-1, -1))
            addView(photo, FrameLayout.LayoutParams(-1, -1))
        }
        private val name = text("", 13.5f, Color.WHITE, bold = true)
        private val badge = text("", 10f, accent, bold = true).apply {
            background = shape(accentWash, 6)
            setPadding(dp(6), dp(1), dp(6), dp(1))
        }
        private val meta = text("", 12f, secondary)
        private val body = text("", 14.5f)
        private val cover = text("Spoiler · tap to show", 13f, secondary).apply {
            background = shape(tint, 10)
            setPadding(dp(12), dp(9), dp(12), dp(9))
        }
        private val up = text("▲", 14f, secondary).apply { setPadding(dp(10), dp(5), dp(6), dp(5)) }
        private val score = text("0", 12.5f, Color.WHITE, bold = true)
        private val down = text("▼", 14f, secondary).apply { setPadding(dp(6), dp(5), dp(10), dp(5)) }
        private val reply = text("Reply", 12.5f, secondary, bold = true).apply { setPadding(dp(12), dp(6), dp(12), dp(6)) }
        private val replies = text("", 12.5f, accent, bold = true).apply { setPadding(dp(12), dp(6), dp(12), dp(6)) }
        private val more = text("⋯", 20f, secondary).apply { setPadding(dp(12), 0, dp(4), 0) }
        private var current: CommentRow? = null

        init {
            root.layoutParams = RecyclerView.LayoutParams(-1, -2)
            root.addView(avatarBox, LinearLayout.LayoutParams(dp(34), dp(34)).apply { rightMargin = dp(10) })
            val col = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
            val top = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL }
            top.addView(name)
            top.addView(badge, LinearLayout.LayoutParams(-2, -2).apply { leftMargin = dp(6) })
            top.addView(meta, LinearLayout.LayoutParams(-2, -2).apply { leftMargin = dp(6) })
            col.addView(top)
            col.addView(body, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(3) })
            col.addView(cover, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(4) })
            val acts = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL }
            val votes = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL; background = shape(tint, 16) }
            votes.addView(up); votes.addView(score); votes.addView(down)
            acts.addView(votes)
            acts.addView(reply)
            acts.addView(replies)
            acts.addView(View(activity), LinearLayout.LayoutParams(0, 1, 1f))
            acts.addView(more)
            col.addView(acts, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
            root.addView(col, LinearLayout.LayoutParams(0, -2, 1f))

            up.setOnClickListener { current?.let { cast(it, 1) } }
            down.setOnClickListener { current?.let { cast(it, -1) } }
            reply.setOnClickListener { current?.let { startReply(it) } }
            replies.setOnClickListener { current?.let { toggleReplies(it) } }
            more.setOnClickListener { current?.let { menu(it) } }
            val reveal = View.OnClickListener {
                current?.let { r -> r.revealed = true; val p = positionOf(r); if (p >= 0) listAdapter.notifyItemChanged(p) }
            }
            cover.setOnClickListener(reveal)
            body.setOnClickListener(reveal)
        }

        fun bind(row: CommentRow) {
            current = row
            val d = row.data
            val who = d["name"] as? String ?: ""
            val reply1 = row.depth == 1
            root.setPadding(dp(if (reply1) 54 else 16), dp(12), dp(16), dp(4))
            (avatarBox.layoutParams as LinearLayout.LayoutParams).apply { width = dp(if (reply1) 26 else 34); height = width }
            avatar.text = who.take(1).uppercase()
            avatar.background = avatarBg(who)
            val url = d["photo"] as? String
            if (url.isNullOrEmpty()) { photo.tag = null; photo.setImageDrawable(null) } else loadPhoto(url, photo)
            name.text = who
            val b = d["badge"] as? String
            badge.visibility = if (b == null) View.GONE else View.VISIBLE
            badge.text = if (b == "admin") "ADMIN" else "MOD"
            meta.text = "· ${ago((d["created"] as? Number)?.toLong() ?: 0L)}" +
                (if (d["edited"] == true) " · edited" else "") + (if (d["pinned"] == true) " · 📌" else "")
            val covered = d["spoiler"] == true && !row.revealed
            cover.visibility = if (covered) View.VISIBLE else View.GONE
            body.visibility = if (covered) View.GONE else View.VISIBLE
            if (!covered) body.text = bodyText(d["body"] as? String ?: "", row.revealed)
            score.text = row.score.toString()
            up.setTextColor(if (row.vote == 1) accent else secondary)
            down.setTextColor(if (row.vote == -1) accent else secondary)
            reply.visibility = if (reply1) View.GONE else View.VISIBLE
            replies.visibility = if (!reply1 && row.replies > 0) View.VISIBLE else View.GONE
            replies.text = when {
                row.loadingReplies -> "Loading…"
                row.open -> "Hide replies"
                row.replies == 1 -> "1 reply"
                else -> "${row.replies} replies"
            }
        }
    }
}
