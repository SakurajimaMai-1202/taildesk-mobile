package com.taildesk.mobile

/**
 * 特殊鍵列的內容，還有示範模式的狀態和指標速度的選項。純 Kotlin，沒有用到 android.*。
 */
object SpecialKeys {
    /** label 是按鈕上的字；code 是 W3C KeyboardEvent.code；modifier 不是 null 的是黏著的修飾鍵 */
    class Key(val label: String, val code: String, val modifier: StickyModifiers.Modifier? = null)

    val ROW: List<Key> = buildRow()

    private fun buildRow(): List<Key> {
        val keys = ArrayList<Key>(32)
        keys.add(Key("Esc", "Escape"))
        keys.add(Key("Tab", "Tab"))
        keys.add(Key("Ctrl", StickyModifiers.Modifier.CTRL.code, StickyModifiers.Modifier.CTRL))
        keys.add(Key("Alt", StickyModifiers.Modifier.ALT.code, StickyModifiers.Modifier.ALT))
        keys.add(Key("Shift", StickyModifiers.Modifier.SHIFT.code, StickyModifiers.Modifier.SHIFT))
        keys.add(Key("Meta", StickyModifiers.Modifier.META.code, StickyModifiers.Modifier.META))
        keys.add(Key("←", "ArrowLeft"))
        keys.add(Key("↓", "ArrowDown"))
        keys.add(Key("↑", "ArrowUp"))
        keys.add(Key("→", "ArrowRight"))
        keys.add(Key("Home", "Home"))
        keys.add(Key("End", "End"))
        keys.add(Key("PgUp", "PageUp"))
        keys.add(Key("PgDn", "PageDown"))
        keys.add(Key("Del", "Delete"))
        keys.add(Key("⌫", "Backspace"))
        keys.add(Key("⏎", "Enter"))
        for (n in 1..12) keys.add(Key("F$n", "F$n"))
        return keys
    }

    /**
     * 按住修飾鍵時輸入單一個字（例如 Ctrl 加 c）：要送成按鍵，主機才會當成快速鍵。
     * 回傳那個字對應的 W3C code；不是英文字母、數字或空白就回 null，照一般文字送。
     */
    fun codeForChar(char: Char): String? = when (char) {
        in 'a'..'z' -> "Key" + char.uppercaseChar()
        in 'A'..'Z' -> "Key$char"
        in '0'..'9' -> "Digit$char"
        ' ' -> "Space"
        else -> null
    }
}

/** 指標速度：乘在觸控板原本的加速上 */
enum class PointerSpeed(val id: String, val multiplier: Float) {
    SLOW("slow", 0.7f),
    NORMAL("normal", 1.0f),
    FAST("fast", 1.4f);

    companion object {
        fun fromId(id: String?): PointerSpeed = values().firstOrNull { it.id == id } ?: NORMAL
    }
}

/**
 * 示範模式的狀態：`adb shell am start -n com.taildesk.mobile/.MainActivity --es demo <id>`。
 * 示範模式不連網路、不建立工作階段，畫面上一直有「示範模式」的標示。
 */
enum class DemoState(val id: String) {
    CONNECT("connect"),
    ERROR("error"),
    CONNECTING("connecting"),
    RECONNECTING("reconnecting"),
    UNSTABLE("unstable"),
    SESSION("session"),
    KEYS("keys"),
    SETTINGS("settings");

    /** 這個狀態是不是顯示工作階段的畫面（其他的是連線頁或設定頁） */
    val showsSession: Boolean
        get() = this == CONNECTING || this == RECONNECTING || this == UNSTABLE || this == SESSION || this == KEYS

    companion object {
        const val EXTRA = "demo"

        /** 認不得的值回 null，當成沒有這個 extra */
        fun fromId(id: String?): DemoState? {
            val wanted = id?.trim()?.lowercase() ?: return null
            return values().firstOrNull { it.id == wanted }
        }
    }
}
