package dev.amkyaw.nara

import dev.amkyaw.nara.core.CharMap
import dev.amkyaw.nara.core.NaraEngine
import dev.amkyaw.nara.core.NaraRules
import dev.amkyaw.nara.core.Numbers
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class NaraG2pStressTest {

    private fun loadPhonemizer() = NaraRules.load { name ->
        val candidates = listOf(
            File("src/main/assets/nara/$name"),
            File("app/src/main/assets/nara/$name"),
        )
        val f = candidates.firstOrNull { it.isFile }
            ?: error("Cannot find asset $name from ${File(".").absolutePath}")
        f.readBytes()
    }

    @Test
    fun stressTestRealMovieRecapLinesAndEdgeCases() {
        val phonemizer = loadPhonemizer()
        val samples = listOf(
            "ဒီနေ့ ပြောပြပေးမယ့် ဇာတ်ကားကတော့ အရမ်းမိုက်တဲ့ တရုတ်ဒရာမာကားလေးပါ။",
            "မင်းသားက ၂၀၂၆ ခုနှစ်မှာ 1,500 Ks နဲ့ 50% လျှော့ဈေး ရလိုက်တယ်!",
            "အပိုင်း 1-2 — ဇာတ်လမ်းအစ - ရုတ်တရက် မြွေကြီးတစ်ကောင် ထွက်လာတယ်။",
            "---",
            "-",
            "...",
            "ဟာ!",
            "ရပ်!",
            "Ko Banyar နဲ့ Ma Thida က AI ဗီဒီယို 3.5x မြန်နှုန်းနဲ့ လုပ်နေကြတယ်။",
            "🔥 🎬 平安 — Chapter 1 (100% Free)!",
            "၁၂၃၄၅ ကျပ် — 09-123456789 ကို ဖုန်းဆက်လိုက်တော့ သူ အရမ်းအံ့ဩသွားတယ်။",
            "သူမက တစ်ယောက်တည်း အခန်းထဲမှာ ငိုနေခဲ့ပြီး နောက်နေ့မနက်ကျမှ အမှန်တရားကို သိသွားခဲ့တာပါ။",
        )
        for (line in samples) {
            val pieces = NaraEngine.splitSpeech(line)
            for (piece in pieces) {
                val ph = phonemizer.phonemes(piece, true)
                // Must never throw IllegalArgumentException / PatternSyntaxException / NoSuchElementException
                assertTrue(ph.length >= 0)
            }
        }
        val mainPh = phonemizer.phonemes(samples[0], true)
        assertTrue("Expected non-empty phonemes for Burmese sentence", mainPh.isNotBlank())
        assertTrue("Expected Numbers verbalization", Numbers.verbalize("50%").contains("ရာခိုင်နှုန်း"))
        // Verify CharMap does not throw IllegalArgumentException on malformed single-part tokens
        try {
            CharMap.sylToChars("-")
        } catch (_: NoSuchElementException) {
            // expected
        }
    }

    @Test
    fun verifyExpandFramesChannelsFirstLayout() {
        // src shape [1, C=2, T=3]:
        // channel 0: [10, 20, 30], channel 1: [100, 200, 300]
        val src = floatArrayOf(10f, 20f, 30f, 100f, 200f, 300f)
        val durs = longArrayOf(2L, 1L, 3L) // totalFrames = 6
        val dst = FloatArray(2 * 6)
        NaraEngine.expandFrames(src, 2, 3, durs, dst, 6)
        // Expected [1, C=2, T=6]:
        // channel 0: [10, 10, 20, 30, 30, 30]
        // channel 1: [100, 100, 200, 300, 300, 300]
        val expected = floatArrayOf(
            10f, 10f, 20f, 30f, 30f, 30f,
            100f, 100f, 200f, 300f, 300f, 300f,
        )
        org.junit.Assert.assertArrayEquals(expected, dst, 1e-6f)
    }
}
