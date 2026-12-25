package build

Palette_Entry :: struct {
	name: string,
	value: string,
}

// Semantics follow shadcn-style CSS variables; values are real CSS colors
// (same convention as Tailwind v4/shadcn CSS-first themes), so opacity
// modifiers can use color-mix() uniformly.
THEME_DEFAULT :: `@layer rune.theme {
	:root {
		--spacing: 0.25rem;
		--radius: 0.5rem;
		--radius-sm: 0.125rem;
		--radius-md: 0.375rem;
		--radius-lg: 0.5rem;
		--radius-xl: 0.75rem;
		--radius-2xl: 1rem;
		--radius-3xl: 1.5rem;
		--background: #ffffff;
		--foreground: #0f172a;
		--card: #ffffff;
		--card-foreground: #0f172a;
		--popover: #ffffff;
		--popover-foreground: #0f172a;
		--primary: #0f172a;
		--primary-foreground: #f8fafc;
		--secondary: #f1f5f9;
		--secondary-foreground: #0f172a;
		--muted: #f1f5f9;
		--muted-foreground: #64748b;
		--accent: #f1f5f9;
		--accent-foreground: #0f172a;
		--destructive: #ef4444;
		--destructive-foreground: #f8fafc;
		--border: #e2e8f0;
		--input: #e2e8f0;
		--ring: #0f172a;
		--sidebar: #f8fafc;
		--sidebar-foreground: #0f172a;
		--sidebar-primary: #0f172a;
		--sidebar-primary-foreground: #f8fafc;
		--sidebar-accent: #f1f5f9;
		--sidebar-accent-foreground: #0f172a;
		--sidebar-border: #e2e8f0;
		--sidebar-ring: #0f172a;
	}
	.dark {
		--background: #020617;
		--foreground: #f8fafc;
		--card: #020617;
		--card-foreground: #f8fafc;
		--popover: #020617;
		--popover-foreground: #f8fafc;
		--primary: #f8fafc;
		--primary-foreground: #0f172a;
		--secondary: #1e293b;
		--secondary-foreground: #f8fafc;
		--muted: #1e293b;
		--muted-foreground: #94a3b8;
		--accent: #1e293b;
		--accent-foreground: #f8fafc;
		--destructive: #7f1d1d;
		--destructive-foreground: #f8fafc;
		--border: #1e293b;
		--input: #1e293b;
		--ring: #cbd5e1;
		--sidebar: #0f172a;
		--sidebar-foreground: #f8fafc;
		--sidebar-primary: #6366f1;
		--sidebar-primary-foreground: #f8fafc;
		--sidebar-accent: #1e293b;
		--sidebar-accent-foreground: #f8fafc;
		--sidebar-border: #1e293b;
		--sidebar-ring: #cbd5e1;
	}
}`

PREFLIGHT_CSS :: `@layer rune.base {
	[hidden]:where(:not([hidden="until-found"])) { display: none !important; }
	*, ::before, ::after { box-sizing: border-box; border: 0 solid; border-color: var(--border, currentColor); }
	html { line-height: 1.5; -webkit-text-size-adjust: 100%; }
	body { margin: 0; line-height: inherit; }
	h1, h2, h3, h4, h5, h6, p, blockquote, pre, ul, ol, dl, dd, figure { margin: 0; }
	ul, ol { list-style: none; padding: 0; }
	button, input, select, textarea { font: inherit; color: inherit; background: transparent; }
	button { cursor: pointer; }
	img, svg, video, canvas, audio, iframe, embed, object { display: block; max-width: 100%; }
	a { color: inherit; text-decoration: inherit; }
}`

PALETTE_NAMES := []string{"zinc", "slate", "gray", "red", "orange", "amber", "yellow", "green", "emerald", "sky", "blue", "indigo", "violet", "purple", "rose"}

PALETTE := [][11]string{
	// zinc
	{"#fafafa", "#f4f4f5", "#e4e4e7", "#d4d4d8", "#a1a1aa", "#71717a", "#52525b", "#3f3f46", "#27272a", "#18181b", "#09090b"},
	// slate
	{"#f8fafc", "#f1f5f9", "#e2e8f0", "#cbd5e1", "#94a3b8", "#64748b", "#475569", "#334155", "#1e293b", "#0f172a", "#020617"},
	// gray
	{"#f9fafb", "#f3f4f6", "#e5e7eb", "#d1d5db", "#9ca3af", "#6b7280", "#4b5563", "#374151", "#1f2937", "#111827", "#030712"},
	// red
	{"#fef2f2", "#fee2e2", "#fecaca", "#fca5a5", "#f87171", "#ef4444", "#dc2626", "#b91c1c", "#991b1b", "#7f1d1d", "#450a0a"},
	// orange
	{"#fff7ed", "#ffedd5", "#fed7aa", "#fdba74", "#fb923c", "#f97316", "#ea580c", "#c2410c", "#9a3412", "#7c2d12", "#431407"},
	// amber
	{"#fffbeb", "#fef3c7", "#fde68a", "#fcd34d", "#fbbf24", "#f59e0b", "#d97706", "#b45309", "#92400e", "#78350f", "#451a03"},
	// yellow
	{"#fefce8", "#fef9c3", "#fef08a", "#fde047", "#facc15", "#eab308", "#ca8a04", "#a16207", "#854d0e", "#713f12", "#422006"},
	// green
	{"#f0fdf4", "#dcfce7", "#bbf7d0", "#86efac", "#4ade80", "#22c55e", "#16a34a", "#15803d", "#166534", "#14532d", "#052e16"},
	// emerald
	{"#ecfdf5", "#d1fae5", "#a7f3d0", "#6ee7b7", "#34d399", "#10b981", "#059669", "#047857", "#065f46", "#064e3b", "#022c22"},
	// sky
	{"#f0f9ff", "#e0f2fe", "#bae6fd", "#7dd3fc", "#38bdf8", "#0ea5e9", "#0284c7", "#0369a1", "#075985", "#0c4a6e", "#082f49"},
	// blue
	{"#eff6ff", "#dbeafe", "#bfdbfe", "#93c5fd", "#60a5fa", "#3b82f6", "#2563eb", "#1d4ed8", "#1e40af", "#1e3a8a", "#172554"},
	// indigo
	{"#eef2ff", "#e0e7ff", "#c7d2fe", "#a5b4fc", "#818cf8", "#6366f1", "#4f46e5", "#4338ca", "#3730a3", "#312e81", "#1e1b4b"},
	// violet
	{"#f5f3ff", "#ede9fe", "#ddd6fe", "#c4b5fd", "#a78bfa", "#8b5cf6", "#7c3aed", "#6d28d9", "#5b21b6", "#4c1d95", "#2e1065"},
	// purple
	{"#faf5ff", "#f3e8ff", "#e9d5ff", "#d8b4fe", "#c084fc", "#a855f7", "#9333ea", "#7e22ce", "#6b21a8", "#581c87", "#3b0764"},
	// rose
	{"#fff1f2", "#ffe4e6", "#fecdd3", "#fda4af", "#fb7185", "#f43f5e", "#e11d48", "#be123c", "#9f1239", "#881337", "#4c0519"},
}

palette_lookup :: proc(color: string) -> (string, bool) {
	dash := -1
	for i := len(color) - 1; i >= 0; i -= 1 {
		if color[i] == '-' {
			dash = i
			break
		}
	}
	if dash <= 0 do return "", false
	name := color[:dash]
	shade := color[dash + 1:]
	shade_index := -1
	switch shade {
	case "50": shade_index = 0
	case "100": shade_index = 1
	case "200": shade_index = 2
	case "300": shade_index = 3
	case "400": shade_index = 4
	case "500": shade_index = 5
	case "600": shade_index = 6
	case "700": shade_index = 7
	case "800": shade_index = 8
	case "900": shade_index = 9
	case "950": shade_index = 10
	}
	if shade_index < 0 do return "", false
	for n, i in PALETTE_NAMES {
		if n == name do return PALETTE[i][shade_index], true
	}
	return "", false
}
