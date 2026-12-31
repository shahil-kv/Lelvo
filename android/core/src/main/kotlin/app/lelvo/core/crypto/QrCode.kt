package app.lelvo.core.crypto

/**
 * Self-contained ISO/IEC 18004 QR Code encoder (Byte mode, Error Correction Level H — 30% recovery, Versions 1..10).
 * Keeps zero third-party dependencies in `:core` while covering payloads up to 119 UTF-8 bytes
 * (a Lelvo recovery QR payload is ~83 bytes and encodes cleanly at Version 8-H with room for a centered logo mark).
 */
class QrCode private constructor(
    val version: Int,
    val size: Int,
    private val modules: BooleanArray,
) {
    /** True when the module at ([x], [y]) is dark. Out-of-bounds coordinates return false (quiet zone). */
    operator fun get(x: Int, y: Int): Boolean {
        if (x !in 0 until size || y !in 0 until size) return false
        return modules[y * size + x]
    }

    companion object {
        private data class Spec(
            val version: Int,
            val totalCodewords: Int,
            val ecPerBlock: Int,
            val group1Blocks: Int,
            val group1Data: Int,
            val group2Blocks: Int,
            val group2Data: Int,
            val alignCenters: IntArray,
        ) {
            val dataCodewords: Int get() = group1Blocks * group1Data + group2Blocks * group2Data
            val charCountBits: Int get() = if (version <= 9) 8 else 16
            val maxBytes: Int get() = (dataCodewords * 8 - 4 - charCountBits) / 8
        }

        // ISO/IEC 18004 Table 9 & Annex E — Error Correction Level H (30% recovery), Versions 1..10.
        private val SPECS = arrayOf(
            Spec(1, 26, 17, 1, 9, 0, 0, intArrayOf()),
            Spec(2, 44, 28, 1, 16, 0, 0, intArrayOf(6, 18)),
            Spec(3, 70, 22, 2, 13, 0, 0, intArrayOf(6, 22)),
            Spec(4, 100, 16, 4, 9, 0, 0, intArrayOf(6, 26)),
            Spec(5, 134, 22, 2, 11, 2, 12, intArrayOf(6, 30)),
            Spec(6, 172, 28, 4, 15, 0, 0, intArrayOf(6, 34)),
            Spec(7, 196, 26, 4, 13, 1, 14, intArrayOf(6, 22, 38)),
            Spec(8, 242, 26, 4, 14, 2, 15, intArrayOf(6, 24, 42)),
            Spec(9, 292, 24, 4, 12, 4, 13, intArrayOf(6, 26, 46)),
            Spec(10, 346, 28, 6, 15, 2, 16, intArrayOf(6, 28, 50)),
        )

        /** Encodes [text] as UTF-8 bytes into an ISO/IEC 18004 QR code at Error Correction Level H. */
        fun encode(text: String): QrCode = encodeBytes(text.toByteArray(Charsets.UTF_8))

        fun encodeBytes(payload: ByteArray): QrCode {
            val spec = SPECS.firstOrNull { payload.size <= it.maxBytes }
                ?: throw IllegalArgumentException("Payload too large for QrCode (${payload.size} bytes)")
            val size = spec.version * 4 + 17

            val dataCodewords = buildDataCodewords(payload, spec)
            val allCodewords = interleaveWithEc(dataCodewords, spec)

            val functionMask = BooleanArray(size * size)
            val baseModules = BooleanArray(size * size)
            drawFunctionPatterns(spec, size, baseModules, functionMask)
            placeCodewords(allCodewords, size, baseModules, functionMask)

            var bestMask = 0
            var bestPenalty = Int.MAX_VALUE
            var bestModules = BooleanArray(size * size)
            for (mask in 0..7) {
                val candidate = baseModules.copyOf()
                applyMask(mask, size, candidate, functionMask)
                drawFormatBits(mask, size, candidate)
                if (spec.version >= 7) drawVersionBits(spec.version, size, candidate)
                val penalty = penaltyScore(size, candidate)
                if (penalty < bestPenalty) {
                    bestPenalty = penalty
                    bestMask = mask
                    bestModules = candidate
                }
            }
            // Ensure chosen mask's format bits are present (already drawn above).
            @Suppress("UNUSED_EXPRESSION")
            bestMask
            return QrCode(spec.version, size, bestModules)
        }

        private fun buildDataCodewords(payload: ByteArray, spec: Spec): ByteArray {
            val totalBits = spec.dataCodewords * 8
            val bits = ArrayList<Int>(totalBits)
            fun append(value: Int, count: Int) {
                for (i in (count - 1) downTo 0) bits.add((value ushr i) and 1)
            }
            // Byte mode indicator (0100) + length + payload bytes.
            append(0b0100, 4)
            append(payload.size, spec.charCountBits)
            for (b in payload) append(b.toInt() and 0xFF, 8)
            // Terminator (up to 4 zero bits) and pad to byte boundary.
            val terminator = minOf(4, totalBits - bits.size)
            append(0, terminator)
            while (bits.size % 8 != 0) bits.add(0)
            // Alternating pad bytes 0xEC, 0x11.
            var pad = 0xEC
            while (bits.size < totalBits) {
                append(pad, 8)
                pad = if (pad == 0xEC) 0x11 else 0xEC
            }
            val out = ByteArray(spec.dataCodewords)
            for (i in out.indices) {
                var byte = 0
                for (b in 0..7) byte = (byte shl 1) or bits[i * 8 + b]
                out[i] = byte.toByte()
            }
            return out
        }

        private fun interleaveWithEc(data: ByteArray, spec: Spec): ByteArray {
            val blocksData = ArrayList<ByteArray>(spec.group1Blocks + spec.group2Blocks)
            val blocksEc = ArrayList<ByteArray>(spec.group1Blocks + spec.group2Blocks)
            val gen = reedSolomonGenerator(spec.ecPerBlock)
            var offset = 0
            repeat(spec.group1Blocks) {
                val block = data.copyOfRange(offset, offset + spec.group1Data)
                offset += spec.group1Data
                blocksData.add(block)
                blocksEc.add(reedSolomonRemainder(block, gen))
            }
            repeat(spec.group2Blocks) {
                val block = data.copyOfRange(offset, offset + spec.group2Data)
                offset += spec.group2Data
                blocksData.add(block)
                blocksEc.add(reedSolomonRemainder(block, gen))
            }

            val out = ByteArray(spec.totalCodewords)
            var idx = 0
            val maxDataLen = maxOf(spec.group1Data, spec.group2Data)
            for (i in 0 until maxDataLen) {
                for (b in blocksData) {
                    if (i < b.size) out[idx++] = b[i]
                }
            }
            for (i in 0 until spec.ecPerBlock) {
                for (ec in blocksEc) out[idx++] = ec[i]
            }
            return out
        }

        private fun gfMultiply(a: Int, b: Int): Int {
            var x = a
            var y = b
            var res = 0
            repeat(8) {
                if ((y and 1) != 0) res = res xor x
                val hi = (x and 0x80) != 0
                x = (x shl 1) and 0xFF
                if (hi) x = x xor 0x1D
                y = y ushr 1
            }
            return res
        }

        private fun reedSolomonGenerator(degree: Int): IntArray {
            var poly = IntArray(degree) { if (it == degree - 1) 1 else 0 }
            var root = 1
            repeat(degree) {
                val next = IntArray(degree)
                for (j in 0 until degree) {
                    val mult = gfMultiply(poly[j], root)
                    next[j] = if (j + 1 < degree) mult xor poly[j + 1] else mult
                }
                poly = next
                root = gfMultiply(root, 0x02)
            }
            return poly
        }

        private fun reedSolomonRemainder(data: ByteArray, generator: IntArray): ByteArray {
            val rem = IntArray(generator.size)
            for (raw in data) {
                val factor = (raw.toInt() and 0xFF) xor rem[0]
                for (j in 0 until rem.size - 1) {
                    rem[j] = rem[j + 1] xor gfMultiply(generator[j], factor)
                }
                rem[rem.lastIndex] = gfMultiply(generator.last(), factor)
            }
            return ByteArray(rem.size) { rem[it].toByte() }
        }

        private fun drawFunctionPatterns(spec: Spec, size: Int, modules: BooleanArray, func: BooleanArray) {
            fun setFunc(x: Int, y: Int, dark: Boolean) {
                if (x in 0 until size && y in 0 until size) {
                    modules[y * size + x] = dark
                    func[y * size + x] = true
                }
            }

            // Timing patterns.
            for (i in 0 until size) {
                setFunc(6, i, i % 2 == 0)
                setFunc(i, 6, i % 2 == 0)
            }

            // Three 7x7 finder patterns with 1-module white separators.
            fun drawFinder(cx: Int, cy: Int) {
                for (dy in -4..4) {
                    for (dx in -4..4) {
                        val dist = maxOf(kotlin.math.abs(dx), kotlin.math.abs(dy))
                        setFunc(cx + dx, cy + dy, dist != 2 && dist != 4)
                    }
                }
            }
            drawFinder(3, 3)
            drawFinder(size - 4, 3)
            drawFinder(3, size - 4)

            // Alignment patterns (skipping corners occupied by finders).
            val centers = spec.alignCenters
            for (cy in centers) {
                for (cx in centers) {
                    val onFinder = (cx == 6 && cy == 6) ||
                        (cx == 6 && cy == centers.last()) ||
                        (cx == centers.last() && cy == 6)
                    if (onFinder) continue
                    for (dy in -2..2) {
                        for (dx in -2..2) {
                            val dist = maxOf(kotlin.math.abs(dx), kotlin.math.abs(dy))
                            setFunc(cx + dx, cy + dy, dist != 1)
                        }
                    }
                }
            }

            // Reserve format info areas (skipping timing line at 6) and set dark module.
            for (i in 0..8) {
                if (i == 6) continue
                setFunc(8, i, false)
                setFunc(i, 8, false)
            }
            for (i in 0..7) {
                setFunc(size - 1 - i, 8, false)
                setFunc(8, size - 1 - i, false)
            }
            setFunc(8, size - 8, true)

            // Reserve version info areas for Version 7+.
            if (spec.version >= 7) {
                for (i in 0 until 6) {
                    for (j in 0 until 3) {
                        setFunc(size - 11 + j, i, false)
                        setFunc(i, size - 11 + j, false)
                    }
                }
            }
        }

        private fun placeCodewords(codewords: ByteArray, size: Int, modules: BooleanArray, func: BooleanArray) {
            var bitIndex = 0
            val totalBits = codewords.size * 8
            var upward = true
            var right = size - 1
            while (right >= 1) {
                if (right == 6) right = 5
                for (vert in 0 until size) {
                    val y = if (upward) size - 1 - vert else vert
                    for (dx in 0..1) {
                        val x = right - dx
                        val pos = y * size + x
                        if (!func[pos]) {
                            val dark = if (bitIndex < totalBits) {
                                ((codewords[bitIndex ushr 3].toInt() ushr (7 - (bitIndex and 7))) and 1) != 0
                            } else {
                                false
                            }
                            modules[pos] = dark
                            bitIndex++
                        }
                    }
                }
                upward = !upward
                right -= 2
            }
        }

        private fun applyMask(mask: Int, size: Int, modules: BooleanArray, func: BooleanArray) {
            for (y in 0 until size) {
                for (x in 0 until size) {
                    val pos = y * size + x
                    if (func[pos]) continue
                    val invert = when (mask) {
                        0 -> (x + y) % 2 == 0
                        1 -> y % 2 == 0
                        2 -> x % 3 == 0
                        3 -> (x + y) % 3 == 0
                        4 -> ((y / 2) + (x / 3)) % 2 == 0
                        5 -> (x * y) % 2 + (x * y) % 3 == 0
                        6 -> ((x * y) % 2 + (x * y) % 3) % 2 == 0
                        7 -> ((x + y) % 2 + (x * y) % 3) % 2 == 0
                        else -> false
                    }
                    if (invert) modules[pos] = !modules[pos]
                }
            }
        }

        private fun drawFormatBits(mask: Int, size: Int, modules: BooleanArray) {
            // EC level H = 0b10 (30% error correction).
            val data = (0b10 shl 3) or mask
            var rem = data
            repeat(10) { rem = (rem shl 1) xor ((rem ushr 9) * 0x537) }
            val bits = ((data shl 10) or rem) xor 0x5412

            for (i in 0..5) modules[i * size + 8] = ((bits ushr i) and 1) != 0
            modules[7 * size + 8] = ((bits ushr 6) and 1) != 0
            modules[8 * size + 8] = ((bits ushr 7) and 1) != 0
            modules[8 * size + 7] = ((bits ushr 8) and 1) != 0
            for (i in 9..14) modules[8 * size + (14 - i)] = ((bits ushr i) and 1) != 0

            for (i in 0..7) modules[8 * size + (size - 1 - i)] = ((bits ushr i) and 1) != 0
            for (i in 8..14) modules[(size - 15 + i) * size + 8] = ((bits ushr i) and 1) != 0
            modules[(size - 8) * size + 8] = true
        }

        private fun drawVersionBits(version: Int, size: Int, modules: BooleanArray) {
            var rem = version
            repeat(12) { rem = (rem shl 1) xor ((rem ushr 11) * 0x1F25) }
            val bits = (version shl 12) or rem
            for (i in 0 until 18) {
                val dark = ((bits ushr i) and 1) != 0
                val a = i / 3
                val b = size - 11 + (i % 3)
                modules[b * size + a] = dark
                modules[a * size + b] = dark
            }
        }

        private fun penaltyScore(size: Int, modules: BooleanArray): Int {
            var penalty = 0
            // Rule 1: adjacent modules in same color (5+ in a row/col).
            for (y in 0 until size) {
                var runColor = modules[y * size]
                var runLen = 1
                for (x in 1 until size) {
                    val c = modules[y * size + x]
                    if (c == runColor) {
                        runLen++
                        if (runLen == 5) penalty += 3 else if (runLen > 5) penalty += 1
                    } else {
                        runColor = c
                        runLen = 1
                    }
                }
            }
            for (x in 0 until size) {
                var runColor = modules[x]
                var runLen = 1
                for (y in 1 until size) {
                    val c = modules[y * size + x]
                    if (c == runColor) {
                        runLen++
                        if (runLen == 5) penalty += 3 else if (runLen > 5) penalty += 1
                    } else {
                        runColor = c
                        runLen = 1
                    }
                }
            }
            // Rule 2: 2x2 blocks of same color.
            for (y in 0 until size - 1) {
                for (x in 0 until size - 1) {
                    val c = modules[y * size + x]
                    if (c == modules[y * size + x + 1] && c == modules[(y + 1) * size + x] && c == modules[(y + 1) * size + x + 1]) {
                        penalty += 3
                    }
                }
            }
            // Rule 4: balance of dark modules vs 50%.
            var darkCount = 0
            for (m in modules) if (m) darkCount++
            val k = kotlin.math.abs(darkCount * 20 - size * size * 10) / (size * size)
            penalty += k * 10
            return penalty
        }
    }
}
