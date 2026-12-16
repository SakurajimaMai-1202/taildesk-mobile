package com.taildesk.mobile

/**
 * 黏著修飾鍵（Ctrl、Alt、Shift、Meta）的狀態機。純 Kotlin，沒有用到 android.*，可以在 JVM 上測。
 *
 * 規則：
 * - 點一下修飾鍵：在主機上按住它，按鈕亮起來。
 * - 再點一下同一個：放開。
 * - 送出下一個不是修飾鍵的按鍵或一段文字之後，按住的全部放開（一次性）。
 * - 中斷連線、退到背景、工作階段結束時，全部放開。
 *
 * 這裡只算「該送什麼」，回傳 [Op] 的清單，真正的送出由呼叫端做。
 * 按下和放開用真的按鍵事件（W3C 的 code），同時更新之後事件要帶的修飾鍵遮罩。
 * 遮罩先更新、按鍵事件後送，所以每個事件帶的遮罩都是「這個事件發生之後」的狀態，跟瀏覽器一樣。
 */
class StickyModifiers {
    /** code 是 W3C KeyboardEvent.code；bit 跟 NativeBridge.MOD_* 的值一樣 */
    enum class Modifier(val code: String, val bit: Int) {
        CTRL("ControlLeft", 2),
        ALT("AltLeft", 4),
        SHIFT("ShiftLeft", 1),
        META("MetaLeft", 8)
    }

    sealed class Op {
        /** 送一個鍵的按下或放開 */
        data class Key(val code: String, val down: Boolean) : Op()

        /** 設定之後的事件要帶的修飾鍵遮罩 */
        data class Mask(val mods: Int) : Op()
    }

    private var held = 0

    /** 目前按住的修飾鍵的遮罩 */
    val mask: Int get() = held

    val anyHeld: Boolean get() = held != 0

    fun isHeld(modifier: Modifier): Boolean = (held and modifier.bit) != 0

    /** 點了一下修飾鍵：沒按住就按住，按住了就放開 */
    fun toggle(modifier: Modifier): List<Op> {
        val down = !isHeld(modifier)
        held = if (down) held or modifier.bit else held and modifier.bit.inv()
        return listOf(Op.Mask(held), Op.Key(modifier.code, down))
    }

    /** 放開全部按住的修飾鍵。沒有按住任何一個時回空的清單 */
    fun releaseAll(): List<Op> {
        if (held == 0) return emptyList()
        val ops = ArrayList<Op>(5)
        ops.add(Op.Mask(0))
        for (modifier in Modifier.values()) {
            if (isHeld(modifier)) ops.add(Op.Key(modifier.code, false))
        }
        held = 0
        return ops
    }

    /** 主機那邊的工作階段已經不在了（重連、結束）：只清掉本地的狀態，不用送任何東西 */
    fun forget() {
        held = 0
    }
}
