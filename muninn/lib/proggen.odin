// Server-side deterministic poster generator ("proggen"): generated cover art
// from a stable story recipe. The visual language is theme-agnostic: palettes
// are semantic roles (--pg-*) supplied by the active theme stylesheet, and the
// poster profile comes from the theme manifest. Tags never influence the art.
#+build !js
package app

import "core:fmt"
import "core:math"
import "core:strings"
import "core:unicode/utf8"

PG_BG :: "var(--pg-bg)"
PG_INK :: "var(--pg-ink)"
PG_ACCENT :: "var(--pg-accent)"
PG_ACCENT2 :: "var(--pg-accent2)"
PG_PAPER :: "var(--pg-paper)"
PG_CARBON :: "var(--pg-carbon)"
PG_CHART_BG :: "var(--pg-chart-bg)"
PG_CHART_GRID :: "var(--pg-chart-grid)"
PG_CHART_DOT2 :: "var(--pg-chart-dot2)"

Proggen_Signals :: struct {
	chars:    int,
	code:     bool,
	headings: int,
	quotes:   int,
	images:   int,
	lists:    int,
	numbers:  int,
}

Proggen_Poster :: struct {
	svg:           string,
	palette:       int,
	palette_class: string,
	profile:       string,
	plate:         string,
	plate_class:   string,
	family:        string,
	family_label:  string,
	reason:        string,
	pattern:       string,
	variant:       int,
	hash:          u32,
}

Proggen_RNG :: struct {
	a: u32,
}

proggen_rng_next :: proc(r: ^Proggen_RNG) -> f64 {
	r.a += 0x6D2B79F5
	t := r.a
	t = t ~ (t >> 15)
	t = (t + (t ~ (t >> 7)) * (61 | t)) ~ t
	return f64(t ~ (t >> 14)) / 4294967296.0
}

proggen_fnv1a :: proc(s: string) -> u32 {
	h: u32 = 2166136261
	for i in 0..<len(s) {
		h ~= u32(s[i])
		h *= 16777619
	}
	return h
}

proggen_normalize_profile :: proc(raw: string) -> string {
	switch strings.to_lower(strings.trim_space(raw)) {
	case "brutal", "acid", "swiss", "neutral":
		return strings.to_lower(strings.trim_space(raw))
	}
	return "brutal"
}

proggen_family_label :: proc(family: string) -> string {
	switch family {
	case "grid": return "GRID / 网格"
	case "orbit": return "ORBIT / 轨道"
	case "scatter": return "SCATTER / 散点"
	case "terrain": return "TERRAIN / 地形"
	case "monolith": return "MONOLITH / 大字"
	}
	return "GRID / 网格"
}

@(private = "file")
proggen_contains_ci :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 do return true
	if len(haystack) < len(needle) do return false
	for i in 0..=len(haystack) - len(needle) {
		ok := true
		for j in 0..<len(needle) {
			a := haystack[i + j]
			b := needle[j]
			if a >= 'A' && a <= 'Z' do a += 32
			if b >= 'A' && b <= 'Z' do b += 32
			if a != b { ok = false; break }
		}
		if ok do return true
	}
	return false
}

@(private = "file")
proggen_count_tag_ci :: proc(html, tag: string) -> int {
	count := 0
	n := len(tag)
	i := 0
	for i + n <= len(html) {
		ok := true
		for j in 0..<n {
			a := html[i + j]
			b := tag[j]
			if a >= 'A' && a <= 'Z' do a += 32
			if b >= 'A' && b <= 'Z' do b += 32
			if a != b { ok = false; break }
		}
		if ok {
			count += 1
			i += n
		} else {
			i += 1
		}
	}
	return count
}

proggen_analyze_body :: proc(html: string) -> Proggen_Signals {
	sig := Proggen_Signals{}
	sig.code = proggen_contains_ci(html, "<pre")
	sig.headings = proggen_count_tag_ci(html, "<h2")
	sig.quotes = proggen_count_tag_ci(html, "<blockquote")
	sig.images = proggen_count_tag_ci(html, "<img")
	sig.lists = proggen_count_tag_ci(html, "<ul") + proggen_count_tag_ci(html, "<ol")
	tb := strings.builder_make()
	in_tag := false
	last_digit := false
	for i in 0..<len(html) {
		ch := html[i]
		if ch == '<' {
			in_tag = true
			last_digit = false
			continue
		}
		if in_tag {
			if ch == '>' do in_tag = false
			continue
		}
		is_digit := ch >= '0' && ch <= '9'
		if is_digit && !last_digit {
			sig.numbers += 1
		}
		last_digit = is_digit
		if ch == '\n' || ch == '\r' || ch == '\t' {
			strings.write_byte(&tb, ' ')
		} else {
			strings.write_byte(&tb, ch)
		}
	}
	text := strings.trim_space(strings.to_string(tb))
	sig.chars = utf8.rune_count_in_string(text)
	return sig
}

@(private = "file")
proggen_choose_family :: proc(sig: Proggen_Signals, title: string, id: string) -> (string, string) {
	seed := proggen_fnv1a(fmt.tprintf("%s:%s:%d", id, title, sig.chars))
	if sig.code || sig.headings >= 3 {
		reason := "正文有 3+ 个小标题"
		if sig.code do reason = "正文包含代码块"
		return "grid", reason
	}
	if sig.images > 0 do return "orbit", "正文包含图片"
	if sig.quotes > 0 && sig.chars < 900 do return "monolith", "短篇 + 引用块"
	if sig.chars >= 1600 do return "terrain", fmt.tprintf("长篇（%d 字）", sig.chars)
	if sig.numbers >= 6 do return "scatter", fmt.tprintf("数字密集（%d 个数字）", sig.numbers)
	families := [?]string{"grid", "orbit", "scatter", "terrain", "monolith"}
	return families[int(seed % 5)], "结构均衡，哈希兜底"
}

@(private = "file")
proggen_pattern_svg :: proc(sb: ^strings.Builder, kind: string) {
	if kind == "graph" {
		for x := 40; x < 800; x += 80 {
			fmt.sbprintf(sb, `<path d="M%d 0V600" stroke="%s" stroke-width="1.4" opacity=".14"/>`, x, PG_INK)
		}
		for y := 40; y < 600; y += 80 {
			fmt.sbprintf(sb, `<path d="M0 %dH800" stroke="%s" stroke-width="1.4" opacity=".14"/>`, y, PG_INK)
		}
	} else if kind == "dots" {
		for dx := 34; dx < 800; dx += 46 {
			for dy := 34; dy < 600; dy += 46 {
				fmt.sbprintf(sb, `<circle cx="%d" cy="%d" r="3.5" fill="%s" opacity=".16"/>`, dx, dy, PG_INK)
			}
		}
	} else if kind == "diagonal" {
		for i := -300; i < 900; i += 68 {
			fmt.sbprintf(sb, `<path d="M%d 600L%d 0" stroke="%s" stroke-width="10" opacity=".08"/>`, i, i + 320, PG_INK)
		}
	} else if kind == "bands" {
		for j := 0; j < 10; j += 2 {
			fmt.sbprintf(sb, `<rect x="0" y="%d" width="800" height="31" fill="%s" opacity=".055"/>`, j * 62, PG_INK)
		}
	} else {
		for gx := 0; gx < 6; gx += 1 {
			for gy := 0; gy < 4; gy += 1 {
				r := 3.0 + f64(gx) * 0.6
				fmt.sbprintf(sb, `<circle cx="%d" cy="%d" r="%.1f" fill="%s" opacity=".55"/>`, 665 + gx * 20, 40 + gy * 20, r, PG_ACCENT)
			}
		}
		for hx := 0; hx < 5; hx += 1 {
			for hy := 0; hy < 5; hy += 1 {
				fmt.sbprintf(sb, `<circle cx="%d" cy="%d" r="3" fill="%s" opacity=".5"/>`, 50 + hx * 22, 490 + hy * 18, PG_ACCENT2)
			}
		}
	}
}

@(private = "file")
proggen_marks_svg :: proc(sb: ^strings.Builder, seed: u32, family: string) {
	rand := Proggen_RNG{a = seed ~ 0xA5A5A5A5}
	kind := seed % 6
	switch kind {
	case 0:
		fmt.sbprintf(sb, `<path d="M30 30L110 110M110 30L30 110" stroke="%s" stroke-width="14" stroke-linecap="square"/>`, PG_INK)
	case 1:
		fmt.sbprintf(sb, `<path d="M740 40L790 90L740 140L690 90Z" fill="%s" stroke="%s" stroke-width="8"/>`, PG_ACCENT, PG_INK)
	case 2:
		fmt.sbprintf(sb, `<path d="M40 560H180" stroke="%s" stroke-width="4" stroke-dasharray="14 10"/>`, PG_INK)
	case 3:
		fmt.sbprintf(sb, `<rect x="690" y="480" width="70" height="70" fill="%s" stroke="%s" stroke-width="8"/>`, PG_ACCENT, PG_INK)
		fmt.sbprintf(sb, `<circle cx="725" cy="515" r="16" fill="%s"/>`, PG_INK)
	case 4:
		px := 80.0 + proggen_rng_next(&rand) * 580.0
		fmt.sbprintf(sb, `<path d="M%.0f 70V130M%.0f 100H%.0f" stroke="%s" stroke-width="12"/>`, px, px - 30, px + 30, PG_INK)
	case 5:
		fmt.sbprintf(sb, `<path d="M30 520L130 460L230 520L130 580Z" fill="%s" stroke="%s" stroke-width="8"/>`, PG_ACCENT2, PG_INK)
	}
	if family != "monolith" {
		fmt.sbprintf(sb, `<path d="M760 560V590H730" fill="none" stroke="%s" stroke-width="6"/>`, PG_INK)
	}
}

@(private = "file")
proggen_motif_svg :: proc(sb: ^strings.Builder, family: string, seed: u32, title: string) {
	rand := Proggen_RNG{a = seed ~ 0x9E3779B9}
	variant := int(seed % 3)

	// Most families keep the palette background; scatter resets to a chart grid.
	if family != "scatter" {
		fmt.sbprintf(sb, `<rect width="800" height="600" fill="%s"/>`, PG_BG)
		patterns := [?]string{"graph", "dots", "diagonal", "bands", "halftone"}
		proggen_pattern_svg(sb, patterns[int((seed >> 8) % 5)])
	}

	if family == "grid" {
		if variant == 0 {
			bx := 70 + int(proggen_rng_next(&rand) * 70)
			fmt.sbprintf(sb, `<rect x="%d" y="92" width="230" height="270" fill="%s" stroke="%s" stroke-width="10"/>`, bx, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<rect x="%d" y="110" width="230" height="270" fill="none" stroke="%s" stroke-width="4" opacity=".4"/>`, bx + 18, PG_INK)
			fmt.sbprintf(sb, `<rect x="%d" y="130" width="330" height="80" fill="%s" opacity=".92"/>`, bx + 280, PG_INK)
			for i := 0; i < 4; i += 1 {
				fmt.sbprintf(sb, `<path d="M%d %dH%d" stroke="%s" stroke-width="10"/>`, bx + 300, 160 + i * 48, bx + 300 + 230 - i * 30, PG_INK)
			}
			fmt.sbprintf(sb, `<rect x="%d" y="300" width="280" height="150" fill="%s" stroke="%s" stroke-width="10"/>`, bx + 280, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<circle cx="%d" cy="375" r="42" fill="%s" stroke="%s" stroke-width="8"/>`, bx + 470, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<path d="M%d 375H%dM%d 350V400" stroke="%s" stroke-width="4"/>`, bx + 445, bx + 495, bx + 470, PG_INK)
		} else if variant == 1 {
			fmt.sbprintf(sb, `<rect x="64" y="70" width="240" height="300" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			for l := 0; l < 5; l += 1 {
				fill := PG_INK
				if l == 1 do fill = PG_ACCENT
				fmt.sbprintf(sb, `<rect x="88" y="%d" width="%d" height="14" fill="%s"/>`, 104 + l * 48, 180 - l * 18, fill)
			}
			cols := [?][5]int{
				{390, 70, 150, 130, 0}, {570, 70, 170, 130, 1}, {390, 230, 170, 130, 2},
				{590, 230, 150, 130, 0}, {390, 390, 130, 130, 1}, {550, 390, 190, 130, 3},
			}
			for c in cols {
				fill := PG_INK
				switch c[4] {
				case 0: fill = PG_ACCENT
				case 1: fill = PG_ACCENT2
				case 2: fill = PG_INK
				case 3: fill = PG_BG
				}
				fmt.sbprintf(sb, `<rect x="%d" y="%d" width="%d" height="%d" fill="%s" stroke="%s" stroke-width="10"/>`, c[0], c[1], c[2], c[3], fill, PG_INK)
			}
			fmt.sbprintf(sb, `<circle cx="475" cy="460" r="34" fill="%s" stroke="%s" stroke-width="8"/>`, PG_BG, PG_INK)
		} else {
			fmt.sbprintf(sb, `<path d="M80 120H270V250H80Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<path d="M260 250H450V380H260Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_INK, PG_INK)
			fmt.sbprintf(sb, `<path d="M440 380H630V510H440Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<circle cx="660" cy="170" r="70" fill="none" stroke="%s" stroke-width="12"/>`, PG_INK)
			fmt.sbprintf(sb, `<path d="M590 290H740M590 330H740M590 370H740" stroke="%s" stroke-width="12"/>`, PG_INK)
			fmt.sbprintf(sb, `<rect x="70" y="450" width="300" height="80" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
		}
		fmt.sbprintf(sb, `<rect x="0" y="540" width="800" height="60" fill="%s" opacity=".92"/>`, PG_INK)
		fmt.sbprintf(sb, `<path d="M60 570H740" stroke="%s" stroke-width="4" stroke-dasharray="18 12"/>`, PG_ACCENT)
	} else if family == "orbit" {
		if variant == 0 {
			fmt.sbprintf(sb, `<rect x="60" y="70" width="210" height="210" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<circle cx="545" cy="320" r="185" fill="%s" stroke="%s" stroke-width="12"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<circle cx="545" cy="320" r="96" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<circle cx="545" cy="320" r="30" fill="%s"/>`, PG_INK)
			fmt.sbprintf(sb, `<path d="M70 420L360 170" stroke="%s" stroke-width="10"/>`, PG_INK)
			fmt.sbprintf(sb, `<circle cx="250" cy="470" r="68" fill="none" stroke="%s" stroke-width="14"/>`, PG_ACCENT2)
		} else if variant == 1 {
			fmt.sbprintf(sb, `<circle cx="220" cy="260" r="150" fill="%s" stroke="%s" stroke-width="12"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<circle cx="220" cy="260" r="72" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<circle cx="520" cy="340" r="120" fill="none" stroke="%s" stroke-width="26"/>`, PG_ACCENT)
			fmt.sbprintf(sb, `<circle cx="520" cy="340" r="42" fill="%s"/>`, PG_INK)
			for k := 0; k < 4; k += 1 {
				fill := PG_ACCENT
				if k % 2 == 1 do fill = PG_INK
				fmt.sbprintf(sb, `<rect x="%d" y="70" width="20" height="%d" fill="%s" stroke="%s" stroke-width="6"/>`, 650 + k * 34, 160 + (k % 2) * 70, fill, PG_INK)
			}
			fmt.sbprintf(sb, `<path d="M60 500H740" stroke="%s" stroke-width="10"/>`, PG_INK)
			fmt.sbprintf(sb, `<path d="M80 550H300M330 550H700" stroke="%s" stroke-width="6" stroke-dasharray="12 10"/>`, PG_INK)
		} else {
			fmt.sbprintf(sb, `<circle cx="400" cy="620" r="360" fill="%s" stroke="%s" stroke-width="12"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<circle cx="400" cy="620" r="245" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<circle cx="400" cy="620" r="120" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<rect x="540" y="70" width="190" height="190" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<path d="M540 165H730M635 70V260" stroke="%s" stroke-width="8"/>`, PG_INK)
			for d := 0; d < 18; d += 1 {
				fmt.sbprintf(sb, `<circle cx="%d" cy="%d" r="4" fill="%s"/>`, 110 + d * 30, 80 + (d % 3) * 14, PG_INK)
			}
		}
		fmt.sbprintf(sb, `<circle cx="760" cy="550" r="46" fill="%s" stroke="%s" stroke-width="8"/>`, PG_ACCENT, PG_INK)
	} else if family == "scatter" {
		fmt.sbprintf(sb, `<rect width="800" height="600" fill="%s"/>`, PG_CHART_BG)
		for x := 60; x < 800; x += 90 {
			fmt.sbprintf(sb, `<path d="M%d 40V540" stroke="%s" stroke-width="1.2"/>`, x, PG_CHART_GRID)
		}
		for y := 50; y < 560; y += 80 {
			fmt.sbprintf(sb, `<path d="M50 %dH770" stroke="%s" stroke-width="1.2"/>`, y, PG_CHART_GRID)
		}
		dot_cols := [?]string{PG_ACCENT, PG_CHART_DOT2, PG_ACCENT2, PG_PAPER}
		if variant == 0 {
			for n := 0; n < 86; n += 1 {
				px := 110.0 + proggen_rng_next(&rand) * 580.0
				py := 470.0 - (px - 110.0) * 0.43 + (proggen_rng_next(&rand) - 0.5) * 200.0
				if py < 60 do py = 60
				if py > 510 do py = 510
				rad := 3.0 + proggen_rng_next(&rand) * 4.5
				col := dot_cols[int(proggen_rng_next(&rand) * 4) % 4]
				if proggen_rng_next(&rand) < 0.1 {
					fmt.sbprintf(sb, `<circle cx="%.1f" cy="%.1f" r="%.1f" fill="none" stroke="%s" stroke-width="1.5"/>`, px, py, rad + 3.0, col)
				}
				fmt.sbprintf(sb, `<circle cx="%.1f" cy="%.1f" r="%.1f" fill="%s" opacity="%.2f"/>`, px, py, rad, col, 0.68 + proggen_rng_next(&rand) * 0.3)
			}
			fmt.sbprintf(sb, `<path d="M100 470L690 190" stroke="%s" stroke-width="4" stroke-dasharray="10 9" opacity=".8"/>`, PG_ACCENT)
		} else if variant == 1 {
			for cx := 100; cx <= 700; cx += 100 {
				count := 3 + int(proggen_rng_next(&rand) * 6)
				for q := 0; q < count; q += 1 {
					r2 := 5.0 + proggen_rng_next(&rand) * 12.0
					col := dot_cols[int(proggen_rng_next(&rand) * 4) % 4]
					fmt.sbprintf(sb, `<circle cx="%.1f" cy="%.1f" r="%.1f" fill="%s" opacity="%.2f"/>`, f64(cx) + (proggen_rng_next(&rand) - 0.5) * 40.0, 310.0 + (proggen_rng_next(&rand) - 0.5) * 260.0, r2, col, 0.55 + proggen_rng_next(&rand) * 0.4)
				}
			}
			fmt.sbprintf(sb, `<path d="M60 420L220 340L360 380L510 250L660 300L760 170" fill="none" stroke="%s" stroke-width="8"/>`, PG_ACCENT)
			fmt.sbprintf(sb, `<rect x="60" y="490" width="680" height="4" fill="%s"/>`, PG_CHART_GRID)
		} else {
			centers := [?][2]int{{230, 230}, {520, 340}, {680, 180}}
			for c, cc in centers {
				for k := 0; k < 26; k += 1 {
					ang := proggen_rng_next(&rand) * 2.0 * math.PI
					dist := math.pow(proggen_rng_next(&rand), 0.6) * f64(55 + cc * 18)
					col := dot_cols[int(proggen_rng_next(&rand) * 4) % 4]
					fmt.sbprintf(sb, `<circle cx="%.1f" cy="%.1f" r="%.1f" fill="%s" opacity=".85"/>`, f64(c[0]) + math.cos(ang) * dist, f64(c[1]) + math.sin(ang) * dist * 0.7, 3.0 + proggen_rng_next(&rand) * 4.0, col)
				}
				fmt.sbprintf(sb, `<circle cx="%d" cy="%d" r="%d" fill="none" stroke="%s" stroke-width="3" stroke-dasharray="8 10"/>`, c[0], c[1], 70 + cc * 8, PG_ACCENT)
			}
		}
		fmt.sbprintf(sb, `<rect x="50" y="35" width="700" height="515" fill="none" stroke="%s" stroke-width="2" opacity=".22"/>`, PG_PAPER)
	} else if family == "terrain" {
		if variant == 0 {
			sunx := 600 + int(proggen_rng_next(&rand) * 80)
			fmt.sbprintf(sb, `<circle cx="%d" cy="130" r="74" fill="%s" stroke="%s" stroke-width="10"/>`, sunx, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<path d="M-20 600L220 250L360 430L470 320L650 540L760 420L840 600Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<path d="M80 600L280 380L400 520L520 420L680 580L820 520L840 600Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_PAPER, PG_INK)
			fmt.sbprintf(sb, `<path d="M240 600L390 440L480 520L570 450L700 600Z" fill="%s"/>`, PG_CARBON)
			fmt.sbprintf(sb, `<path d="M330 490L390 440L440 486L405 500L390 472L365 496Z" fill="%s"/>`, PG_PAPER)
			fmt.sbprintf(sb, `<path d="M480 520L570 450L640 520L590 530L570 490L535 526Z" fill="%s"/>`, PG_PAPER)
			fmt.sbprintf(sb, `<path d="M120 560C230 500 300 540 380 470C430 425 450 445 480 390" fill="none" stroke="%s" stroke-width="10" stroke-dasharray="4 20" stroke-linecap="round"/>`, PG_ACCENT)
		} else if variant == 1 {
			fmt.sbprintf(sb, `<circle cx="170" cy="160" r="86" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<path d="M0 260C120 210 220 310 350 260C470 214 560 280 680 230C730 210 770 220 800 200V600H0Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<path d="M0 360C140 300 230 410 380 350C500 302 600 390 800 310V600H0Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<path d="M0 460C150 410 260 500 420 450C560 406 670 480 800 430V600H0Z" fill="%s" opacity=".92"/>`, PG_INK)
			for w := 0; w < 4; w += 1 {
				fmt.sbprintf(sb, `<path d="M%d 520H%d" stroke="%s" stroke-width="8"/>`, 80 + w * 170, 180 + w * 170, PG_ACCENT)
			}
		} else {
			fmt.sbprintf(sb, `<path d="M40 560L230 180L400 560Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<path d="M240 560L470 100L720 560Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<path d="M500 560L660 260L800 560Z" fill="%s" stroke="%s" stroke-width="10"/>`, PG_PAPER, PG_INK)
			fmt.sbprintf(sb, `<path d="M390 370L470 100L550 370L490 400L470 330L440 395Z" fill="%s"/>`, PG_PAPER)
			fmt.sbprintf(sb, `<circle cx="670" cy="128" r="60" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<path d="M80 520C180 470 260 530 340 480C430 425 500 460 610 420" fill="none" stroke="%s" stroke-width="10" stroke-dasharray="4 18" stroke-linecap="round"/>`, PG_ACCENT)
		}
		fmt.sbprintf(sb, `<path d="M0 540H800V600H0Z" fill="%s" opacity=".92"/>`, PG_INK)
	} else {
		glyph := "文"
		t := strings.trim_space(title)
		if len(t) > 0 {
			_, size := utf8.decode_rune_in_string(t)
			if size > 0 do glyph = t[:size]
		}
		eg := html_escape_text(glyph)
		if variant == 0 {
			fmt.sbprintf(sb, `<rect x="50" y="55" width="330" height="490" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<rect x="360" y="110" width="390" height="490" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<circle cx="590" cy="310" r="145" fill="%s" stroke="%s" stroke-width="12"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<circle cx="590" cy="310" r="68" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<circle cx="590" cy="310" r="18" fill="%s"/>`, PG_INK)
			fmt.sbprintf(sb, `<rect x="455" y="455" width="250" height="95" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<text class="pg-glyph" x="215" y="425" text-anchor="middle" font-family="serif" font-weight="900" font-size="290" fill="%s">%s</text>`, PG_ACCENT, eg)
		} else if variant == 1 {
			fmt.sbprintf(sb, `<rect x="50" y="55" width="700" height="240" fill="%s" opacity=".92"/>`, PG_INK)
			fmt.sbprintf(sb, `<text class="pg-glyph" x="400" y="245" text-anchor="middle" font-family="serif" font-weight="900" font-size="230" fill="%s">%s</text>`, PG_ACCENT, eg)
			fmt.sbprintf(sb, `<rect x="50" y="330" width="220" height="230" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<circle cx="470" cy="445" r="108" fill="%s" stroke="%s" stroke-width="12"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<circle cx="470" cy="445" r="38" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<rect x="610" y="330" width="140" height="230" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			for b := 0; b < 4; b += 1 {
				fmt.sbprintf(sb, `<path d="M632 %dH730" stroke="%s" stroke-width="10"/>`, 366 + b * 44, PG_INK)
			}
		} else {
			fmt.sbprintf(sb, `<rect x="50" y="55" width="190" height="490" fill="%s" stroke="%s" stroke-width="10"/>`, PG_ACCENT2, PG_INK)
			fmt.sbprintf(sb, `<rect x="260" y="55" width="490" height="490" fill="none" stroke="%s" stroke-width="10"/>`, PG_INK)
			fmt.sbprintf(sb, `<circle cx="540" cy="300" r="170" fill="%s" stroke="%s" stroke-width="12"/>`, PG_ACCENT, PG_INK)
			fmt.sbprintf(sb, `<circle cx="540" cy="300" r="82" fill="%s" stroke="%s" stroke-width="10"/>`, PG_BG, PG_INK)
			fmt.sbprintf(sb, `<rect x="350" y="130" width="300" height="52" fill="%s"/>`, PG_INK)
			fmt.sbprintf(sb, `<text class="pg-glyph" x="145" y="430" text-anchor="middle" font-family="serif" font-weight="900" font-size="190" fill="%s">%s</text>`, PG_PAPER, eg)
			fmt.sbprintf(sb, `<path d="M300 480H700" stroke="%s" stroke-width="10" stroke-dasharray="20 12"/>`, PG_INK)
		}
		fmt.sbprintf(sb, `<rect x="0" y="568" width="800" height="32" fill="%s" opacity=".9"/>`, PG_INK)
	}
	proggen_marks_svg(sb, seed, family)
}


proggen_poster :: proc(story_id: i64, title, body, profile_raw: string) -> Proggen_Poster {
	profile := proggen_normalize_profile(profile_raw)
	fam_title := title
	if len(strings.trim_space(fam_title)) == 0 do fam_title = "Untitled"
	id_str := fmt.tprintf("%d", story_id)
	sig := proggen_analyze_body(body)
	family, reason := proggen_choose_family(sig, fam_title, id_str)
	hash := proggen_fnv1a(fmt.tprintf("%s:%s", id_str, fam_title))
	palette := int(hash % 6)
	variant := int((hash >> 4) % 3)
	plates := [?]string{"is-bl", "is-br", "is-tl", "is-band"}
	patterns := [?]string{"graph", "dots", "diagonal", "bands", "halftone"}
	pattern := patterns[int((hash >> 8) % 5)]
	seed := hash ~ proggen_fnv1a(fmt.tprintf("%s:%d:%s", family, variant, pattern))
	sb := strings.builder_make()
	strings.write_string(&sb, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 600" preserveAspectRatio="xMidYMid slice" aria-hidden="true" focusable="false">`)
	proggen_motif_svg(&sb, family, seed, fam_title)
	strings.write_string(&sb, `</svg>`)
	return Proggen_Poster{
		svg = strings.to_string(sb),
		palette = palette,
		palette_class = fmt.tprintf("pg-palette-%d", palette),
		profile = profile,
		plate = plates[int((hash >> 12) % 4)],
		plate_class = fmt.tprintf("pg-plate-%s", plates[int((hash >> 12) % 4)]),
		family = family,
		family_label = proggen_family_label(family),
		reason = reason,
		pattern = pattern,
		variant = variant,
		hash = hash,
	}
}
