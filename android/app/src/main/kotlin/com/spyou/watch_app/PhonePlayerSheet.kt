package com.spyou.watch_app

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.DialogInterface
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.LayerDrawable
import android.text.TextUtils
import android.widget.FrameLayout
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.BaseAdapter
import android.widget.GridLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

/** Phone-only menu surfaces; selection callbacks still belong to the player. */
internal class PhonePlayerSheet(context: Context) : AlertDialog.Builder(context, R.style.PhonePlayerDialog) {
    private val activity = context as Activity
    private val accent = activity.intent.getIntExtra(PhonePlayerIntent.EXTRA_ACCENT,
        context.getColor(R.color.phone_player_accent))
    private var heading: CharSequence? = null
    private var dialog: AlertDialog? = null
    private var body: ScrollView? = null
    private var icons: List<Int> = emptyList()
    private val secondary = 0xB8FFFFFF.toInt()   // detail text: white at 72%
    private val tint = 0x17FFFFFF                  // pills and icon tiles
    private val picked = 0x1CFFFFFF                // the chosen row

    /** The tallest a sheet may be: [share] of what the bars leave on screen. */
    private fun capPx(share: Float = 0.6f): Int {
        val insets = ViewCompat.getRootWindowInsets(activity.window.decorView)
            ?.getInsets(WindowInsetsCompat.Type.systemBars())
        val bottom = (insets?.bottom ?: 0) + dp(12)
        return ((context.resources.displayMetrics.heightPixels - (insets?.top ?: 0) - bottom) * share).toInt()
    }

    private fun dp(value: Int) = (value * context.resources.displayMetrics.density + 0.5f).toInt()
    private fun shape(color: Int, radius: Int = 10) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = dp(radius).toFloat()
    }

    private fun ripple(radius: Int = 10) = RippleDrawable(
        ColorStateList.valueOf(0x1AFFFFFF), null, shape(Color.WHITE, radius),
    )

    private var flush: (() -> Unit)? = null

    /** Also runs [flush] first, so a sheet with a pending change never loses it on close. */
    override fun setOnDismissListener(listener: DialogInterface.OnDismissListener?): PhonePlayerSheet = apply {
        super.setOnDismissListener { d ->
            flush?.invoke()
            listener?.onDismiss(d)
        }
    }

    override fun setTitle(title: CharSequence?): PhonePlayerSheet = apply { heading = title }
    override fun setTitle(titleId: Int): PhonePlayerSheet = setTitle(context.getText(titleId))

    fun setItemIcons(values: List<Int>): PhonePlayerSheet = apply { icons = values }

    override fun setItems(items: Array<out CharSequence>?, listener: DialogInterface.OnClickListener?): PhonePlayerSheet = apply {
        super.setAdapter(itemsAdapter(items.orEmpty()), listener)
    }

    override fun setSingleChoiceItems(items: Array<out CharSequence>?, checkedItem: Int,
                                      listener: DialogInterface.OnClickListener?): PhonePlayerSheet = apply {
        super.setSingleChoiceItems(itemsAdapter(items.orEmpty()), checkedItem, listener)
    }

    private fun itemsAdapter(items: Array<out CharSequence>) = object : BaseAdapter() {
        override fun getCount() = items.size
        override fun getItem(position: Int) = items[position]
        override fun getItemId(position: Int) = position.toLong()
        override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
            val list = parent as android.widget.ListView
            val active = list.choiceMode != android.widget.AbsListView.CHOICE_MODE_NONE &&
                position == list.checkedItemPosition
            return buildRow(getItem(position).toString(), null, active, icons.getOrNull(position))
        }
    }

    /** The picked-row mark: a red ring with a dot inside. */
    private fun ring(): Drawable {
        val outer = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(Color.TRANSPARENT)
            setStroke(dp(2), accent)
        }
        val dot = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(accent) }
        return LayerDrawable(arrayOf(outer, dot)).apply { setLayerInset(1, dp(5), dp(5), dp(5), dp(5)) }
    }

    private val medium: Typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)

    /** One line of a sheet: [icon] in a soft tile, the label, a grey detail, the ring when picked. */
    private fun buildRow(label: CharSequence, detail: CharSequence?, selected: Boolean, icon: Int?): LinearLayout {
        val line = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(52)
            setPadding(dp(12), dp(8), dp(12), dp(8))
            background = if (selected) shape(picked, 12).apply { setStroke(dp(1), 0x1AFFFFFF) }
            else shape(Color.TRANSPARENT, 12)
            foreground = ripple(12)
            isSelected = selected
        }
        icon?.let {
            line.addView(FrameLayout(context).apply {
                background = shape(tint, 12)
                addView(ImageView(context).apply {
                    setImageResource(it)
                    setColorFilter(Color.WHITE)
                }, FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER))
            }, LinearLayout.LayoutParams(dp(38), dp(38)).apply { marginEnd = dp(12) })
        }
        val text = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        text.addView(TextView(context).apply {
            textSize = 16f
            typeface = medium
            this.text = label
            setTextColor(Color.WHITE)
        })
        detail?.let {
            text.addView(TextView(context).apply {
                textSize = 12.5f
                this.text = it
                setTextColor(secondary)
            }, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(2) })
        }
        line.addView(text, LinearLayout.LayoutParams(0, -2, 1f))
        if (selected) {
            line.addView(ImageView(context).apply { setImageDrawable(ring()) },
                LinearLayout.LayoutParams(dp(20), dp(20)).apply { marginStart = dp(8) })
        }
        return line
    }

    /** A round, soft button for an action or an option. */
    private fun pill(text: CharSequence, selected: Boolean = false): TextView = TextView(context).apply {
        textSize = 13f
        typeface = if (selected) Typeface.DEFAULT_BOLD else medium
        gravity = Gravity.CENTER
        maxLines = 2
        minimumHeight = dp(40)
        setPadding(dp(10), dp(8), dp(10), dp(8))
        this.text = text
        setTextColor(Color.WHITE)
        background = shape(if (selected) 0x24FFFFFF else tint, 22).apply { if (selected) setStroke(dp(2), accent) }
        foreground = ripple(22)
        isSelected = selected
    }

    private fun scroll(content: View) {
        body = ScrollView(context).apply {
            isFillViewport = false
            addView(content)
        }
        setView(body)
    }

    fun setChips(labels: Array<String>, selected: Int,
                 listener: DialogInterface.OnClickListener): PhonePlayerSheet = apply {
        val widthDp = context.resources.displayMetrics.run { widthPixels / density }.coerceAtMost(560f)
        val grid = GridLayout(context).apply { columnCount = if (widthDp >= 480) 5 else 3 }
        for ((index, text) in labels.withIndex()) {
            val chip = pill(text, index == selected).apply {
                setOnClickListener { dialog?.let { listener.onClick(it, index) } }
            }
            grid.addView(chip, GridLayout.LayoutParams().apply {
                width = 0
                columnSpec = GridLayout.spec(GridLayout.UNDEFINED, 1f)
                setMargins(dp(4), dp(4), dp(4), dp(4))
            })
        }
        scroll(grid)
    }

    /** One line in the Audio & subtitles sheet. */
    internal class SheetRow(
        val label: String,
        val detail: String? = null,
        val selected: Boolean = false,
        val icon: Int? = null,
        val onLongClick: (() -> Unit)? = null,
        val onClick: () -> Unit,
    )

    /** A scroll area that never grows past [maxPx]. */
    private class CappedScroll(context: Context, private val maxPx: Int) : ScrollView(context) {
        init {
            // Rows are tapped, never focused; focus would scroll the list on open.
            isFocusable = false
            isFocusableInTouchMode = false
            descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
        }

        override fun onMeasure(widthSpec: Int, heightSpec: Int) = super.onMeasure(
            widthSpec, View.MeasureSpec.makeMeasureSpec(maxPx, View.MeasureSpec.AT_MOST),
        )
    }

    private fun sheetRow(row: SheetRow, close: () -> Unit): View =
        buildRow(row.label, row.detail, row.selected, row.icon).apply {
            setOnClickListener { close(); row.onClick() }
            row.onLongClick?.let { long -> setOnLongClickListener { long(); true } }
        }

    private var rowsHost: LinearLayout? = null

    /** A list that opens at once with a loading line; [fillRows] swaps the real rows in. */
    fun setLoadingRows(): PhonePlayerSheet = apply {
        val host = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        host.addView(LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(14), dp(12), dp(14))
            addView(android.widget.ProgressBar(context).apply {
                isIndeterminate = true
                indeterminateTintList = ColorStateList.valueOf(accent)
            }, LinearLayout.LayoutParams(dp(22), dp(22)).apply { marginEnd = dp(14) })
            addView(TextView(context).apply {
                textSize = 16f
                typeface = medium
                text = context.getString(R.string.phone_player_loading)
                setTextColor(secondary)
            })
        })
        rowsHost = host
        setView(CappedScroll(context, capPx()).apply { addView(host) })
    }

    fun fillRows(rows: List<SheetRow>) {
        val host = rowsHost ?: return
        host.removeAllViews()
        for (row in rows) {
            host.addView(sheetRow(row) { dialog?.dismiss() },
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(2); bottomMargin = dp(2) })
        }
    }

    /**
     * The Audio & subtitles sheet: two tabs over one list, then the actions as round
     * buttons underneath.
     */
    fun setAudioSubtitleSheet(audio: List<SheetRow>, subtitles: List<SheetRow>, footer: List<SheetRow>): PhonePlayerSheet = apply {
        val content = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        fun close() { dialog?.dismiss() }
        val widthDp = context.resources.displayMetrics.run { widthPixels / density }.coerceAtMost(560f)
        val footerColumns = 3
        val footerRows = (footer.size + footerColumns - 1) / footerColumns
        val footerPx = if (footer.isEmpty()) 0 else footerRows * dp(48) + dp(20)
        val cap = (capPx(0.85f) - footerPx - dp(72)).coerceAtLeast(dp(96))
        val sections = listOf(
            context.getText(R.string.phone_player_watch_audio) to audio,
            context.getText(R.string.phone_player_title_subtitles) to subtitles,
        )
        val tabs = LinearLayout(context).apply { setPadding(dp(4), 0, dp(4), dp(8)) }
        val pages = FrameLayout(context)
        val titles = ArrayList<TextView>()
        val scrolls = ArrayList<CappedScroll>()
        val currents = ArrayList<View?>()
        var shown = -1
        fun open(index: Int, animate: Boolean = true) {
            val previous = shown
            shown = index
            titles.forEachIndexed { i, t -> t.setTextColor(if (i == index) Color.WHITE else 0x73FFFFFF) }
            for (i in scrolls.indices) {
                val page = scrolls[i]
                page.animate().cancel()
                if (i == index) {
                    page.visibility = View.VISIBLE
                    if (animate && previous >= 0 && previous != index) {
                        val dir = if (index > previous) 1 else -1
                        page.alpha = 0f
                        page.translationX = dir * dp(48).toFloat()
                        page.animate().alpha(1f).translationX(0f).setDuration(220)
                            .setInterpolator(android.view.animation.DecelerateInterpolator()).start()
                    } else { page.alpha = 1f; page.translationX = 0f }
                } else if (animate && previous == i) {
                    val dir = if (index > previous) -1 else 1
                    page.animate().alpha(0f).translationX(dir * dp(48).toFloat()).setDuration(180)
                        .withEndAction { if (shown != i) page.visibility = View.INVISIBLE }.start()
                } else {
                    page.visibility = View.INVISIBLE
                }
            }
            // Open at the top, or at the playing track when it sits far down.
            scrolls[index].post { scrolls[index].scrollTo(0, ((currents[index]?.top ?: 0) - dp(56)).coerceAtLeast(0)) }
        }
        for ((index, section) in sections.withIndex()) {
            val (title, rows) = section
            titles.add(TextView(context).apply {
                textSize = 20f
                typeface = Typeface.DEFAULT_BOLD
                text = title
                setPadding(dp(8), dp(4), dp(8), dp(4))
                setOnClickListener { open(index) }
            })
            tabs.addView(titles[index])
            val list = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
            var current: View? = null
            for (row in rows) {
                val view = sheetRow(row, ::close)
                if (row.selected && current == null) current = view
                list.addView(view, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(2); bottomMargin = dp(2) })
            }
            currents.add(current)
            scrolls.add(CappedScroll(context, cap).apply { addView(list) })
            pages.addView(scrolls[index])
        }
        content.addView(tabs)
        content.addView(pages)
        open(if (subtitles.isNotEmpty()) 1 else 0, animate = false)
        if (footer.isNotEmpty()) {
            val actions = GridLayout(context).apply { columnCount = footerColumns }
            for (row in footer) {
                actions.addView(pill(row.label).apply { setOnClickListener { close(); row.onClick() } },
                    GridLayout.LayoutParams().apply {
                        width = 0
                        columnSpec = GridLayout.spec(GridLayout.UNDEFINED, 1f)
                        setMargins(dp(4), dp(4), dp(4), dp(4))
                    })
            }
            content.addView(actions, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        }
        // No outer scroll view: the list scrolls on its own, and a second scroller around it
        // would fight for the same swipe.
        setView(content)
    }

    /**
     * The delay control, laid out like the MPV sheet's: a label, then − value +
     * and a reset, in 0.25 s steps. [onChange] gets the new total after the
     * viewer pauses for a moment, so a run of taps moves the subtitles once.
     */
    fun setDelayControl(initialMs: Int, onChange: (totalMs: Int) -> Unit): PhonePlayerSheet = apply {
        var total = initialMs
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        var pending = false
        val send = Runnable { pending = false; onChange(total) }
        val content = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val value = TextView(context).apply {
            textSize = 15f
            gravity = Gravity.CENTER
            setTypeface(typeface, Typeface.BOLD)
        }
        val reset = ImageView(context).apply {
            setImageResource(R.drawable.sheet_ic_reset)
            setColorFilter(secondary)
            setPadding(dp(8), dp(8), dp(8), dp(8))
            foreground = ripple(20)
        }
        fun show() {
            val secs = String.format(java.util.Locale.US, "%.2f", total / 1000f)
            value.text = if (total > 0) "+${secs}s" else "${secs}s"
            value.setTextColor(if (total == 0) secondary else accent)
            reset.alpha = if (total == 0) 0.35f else 1f
        }
        fun bump(delta: Int) {
            total = (total + delta).coerceIn(-30000, 30000)
            show()
            pending = true
            handler.removeCallbacks(send)
            handler.postDelayed(send, 700)
        }
        fun stepButton(icon: Int, description: String, delta: Int) = ImageView(context).apply {
            setImageResource(icon)
            setColorFilter(Color.WHITE)
            setPadding(dp(10), dp(10), dp(10), dp(10))
            background = shape(tint, 20)
            foreground = ripple(20)
            contentDescription = description
            setOnClickListener { bump(delta) }
        }
        reset.setOnClickListener { if (total != 0) bump(-total) }
        val row = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
        row.addView(TextView(context).apply {
            textSize = 16f
            typeface = medium
            text = "Delay"
            setTextColor(Color.WHITE)
        }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
        row.addView(stepButton(R.drawable.sheet_ic_minus, "Earlier", -250), LinearLayout.LayoutParams(dp(40), dp(40)))
        row.addView(value, LinearLayout.LayoutParams(dp(76), -2))
        row.addView(stepButton(R.drawable.sheet_ic_plus, "Later", 250), LinearLayout.LayoutParams(dp(40), dp(40)))
        row.addView(reset, LinearLayout.LayoutParams(dp(40), dp(40)).apply { marginStart = dp(4) })
        content.addView(row, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        content.addView(TextView(context).apply {
            textSize = 12.5f
            setTextColor(secondary)
            text = "Later (+) if the words come too early, earlier (-) if they come too late."
        }, LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(8), dp(12), dp(8), dp(4)) })
        show()
        // Anything still waiting goes through, so closing the sheet never drops a change.
        flush = { if (pending) { handler.removeCallbacks(send); send.run() } }
        setOnDismissListener(null)
        scroll(content)
    }

    override fun create(): AlertDialog {
        val header = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(4), 0, dp(4), dp(10))
            heading?.let { title ->
                addView(TextView(context).apply {
                    text = title
                    textSize = 28f
                    setTextColor(Color.WHITE)
                    setTypeface(typeface, Typeface.BOLD)
                    letterSpacing = -0.01f
                })
            }
        }
        setCustomTitle(header)
        return super.create().also { created ->
            dialog = created
            body?.let { created.setView(it, 0, 0, 0, 0) }
        }
    }

    override fun show(): AlertDialog = super.show().also { style(it) }

    /** The whole screen dims a little, so the video stays visible behind the menu. */
    private fun scrim(): Drawable = ColorDrawable(0x73000000)

    /**
     * The screen behind the menu, drawn from where the menu is *right now*, so it can't go
     * stale when the menu grows (a list that fills in) or moves. Portrait: lightly dimmed above
     * the menu, almost solid from its top edge down. Landscape: an almost solid band behind it
     * that fades out on both sides, so the picture stays visible around it.
     */
    private inner class MenuScrim(private val panel: View, private val landscape: Boolean) : Drawable() {
        private val paint = android.graphics.Paint()
        private var key = 0L

        private fun current() = panel.top.toLong() * 31 + panel.left * 17L + panel.right + bounds.width()

        override fun draw(canvas: android.graphics.Canvas) {
            val w = bounds.width().toFloat().coerceAtLeast(1f)
            paint.shader = if (landscape) {
                val fade = dp(72).toFloat()
                fun at(x: Float) = (x / w).coerceIn(0f, 1f)
                android.graphics.LinearGradient(
                    0f, 0f, w, 0f,
                    intArrayOf(0x40000000, 0x40000000, 0xFC000000.toInt(), 0xFC000000.toInt(), 0x40000000, 0x40000000),
                    floatArrayOf(0f, at(panel.left - fade), at(panel.left.toFloat()), at(panel.right.toFloat()),
                        at(panel.right + fade), 1f),
                    android.graphics.Shader.TileMode.CLAMP,
                )
            } else {
                android.graphics.LinearGradient(
                    0f, (panel.top - dp(40)).toFloat(), 0f, panel.top.toFloat(),
                    intArrayOf(0x73000000, 0xFC000000.toInt()), null,
                    android.graphics.Shader.TileMode.CLAMP,
                )
            }
            key = current()
            canvas.drawRect(bounds.left.toFloat(), bounds.top.toFloat(), bounds.right.toFloat(), bounds.bottom.toFloat(), paint)
        }

        /**
         * Called every frame; repaints only when the menu actually moved. The new position is
         * stored here, not in draw(): when a frame is skipped, waiting for draw() to store it
         * made this ask for another repaint on every frame, forever.
         */
        fun follow() {
            val now = current()
            if (now != key) { key = now; invalidateSelf() }
        }

        override fun setAlpha(alpha: Int) {}
        override fun setColorFilter(colorFilter: android.graphics.ColorFilter?) {}
        @Suppress("OVERRIDE_DEPRECATION")
        override fun getOpacity() = android.graphics.PixelFormat.TRANSLUCENT
    }

    private fun style(shown: AlertDialog) {
        val window = shown.window ?: return
        val metrics = context.resources.displayMetrics
        val insets = ViewCompat.getRootWindowInsets(activity.window.decorView)
            ?.getInsets(WindowInsetsCompat.Type.systemBars())
        val bottom = (insets?.bottom ?: 0) + dp(20)
        val width = minOf(metrics.widthPixels - dp(48), dp(480))
        val cap = capPx()
        window.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        window.addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN)
        window.setGravity(Gravity.BOTTOM or Gravity.START)
        window.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
        window.decorView.systemUiVisibility = activity.window.decorView.systemUiVisibility
        // The window is the whole screen; the menu hugs the bottom-left, and a tap anywhere
        // else closes it.
        val frame = window.findViewById<ViewGroup>(android.R.id.content)
        val panel = frame.getChildAt(0)
        val landscape = metrics.widthPixels > metrics.heightPixels
        val start = maxOf(dp(16), (metrics.widthPixels - width) / 2)
        panel.layoutParams = FrameLayout.LayoutParams(width, ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.START).apply { marginStart = start }
        panel.setPadding(0, dp(12), 0, bottom)
        val scrim = MenuScrim(panel, landscape)
        window.setBackgroundDrawable(scrim)
        panel.viewTreeObserver.addOnPreDrawListener { scrim.follow(); true }
        panel.isClickable = true
        frame.setOnClickListener { shown.cancel() }
        for (button in listOf(DialogInterface.BUTTON_POSITIVE, DialogInterface.BUTTON_NEGATIVE, DialogInterface.BUTTON_NEUTRAL)) {
            shown.getButton(button)?.setTextColor(accent)
        }
        body?.let {
            it.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(cap, View.MeasureSpec.AT_MOST))
            if (it.measuredHeight >= cap) it.layoutParams = it.layoutParams.apply { height = cap }
        }
        val list = shown.listView ?: return
        list.divider = null
        list.selector = ColorDrawable(Color.TRANSPARENT)
        list.setPadding(0, 0, 0, dp(4))
        list.clipToPadding = false
        var height = 0
        for (index in 0 until list.count) {
            val row = list.adapter.getView(index, null, list)
            row.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
            height += row.measuredHeight
            if (height >= cap) break
        }
        list.layoutParams = list.layoutParams.apply { this.height = minOf(height + dp(4), cap) }
    }
}
