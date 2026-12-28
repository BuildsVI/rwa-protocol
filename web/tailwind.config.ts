import type { Config } from "tailwindcss";

/**
 * Design tokens.
 *
 * The palette is a warm paper canvas (#f4f1e9) with white cards and a single
 * saturated green for action — closer to Aave/Morpho than to a crypto dark
 * dashboard. Every value here is taken verbatim from the handoff rather than
 * rounded to the nearest Tailwind default, because the greens sit close enough
 * together that rounding visibly muddies them.
 *
 * Typography is the deliberate part: a real serif (Newsreader) for display and
 * numerals, IBM Plex Sans for UI, IBM Plex Mono for eyebrows and addresses.
 * The previous build used Inter for everything, which is what made it read as
 * generic. Loaded via next/font in app/layout.tsx and exposed here as CSS
 * variables so Tailwind classes and raw CSS agree.
 */
const config: Config = {
  content: ["./app/**/*.{ts,tsx}", "./components/**/*.{ts,tsx}", "./lib/**/*.{ts,tsx}"],
  theme: {
    extend: {
      colors: {
        canvas:        "#f4f1e9",
        surface:       "#ffffff",
        "surface-sunk": "#faf8f2",
        "surface-subtle": "#fbf9f3",
        "table-head":  "#f8f5ee",

        border:        "#e6e1d5",
        "border-head": "#e5dfd0",
        "border-strong": "#d4cebd",
        "border-input": "#e0dacb",
        divider:       "#ece7db",
        track:         "#eee9dd",

        brand:         "#00c805",
        "brand-text":  "#00a805",
        "brand-tint":  "#eef6e8",
        "brand-surface": "#e7f5df",
        "brand-border": "#dfead6",
        "brand-border-strong": "#cfe0c4",
        "brand-rule":  "#d3e2c9",
        "on-brand":    "#062a0f",

        ink:           "#14201a",
        body:          "#3f463f",
        "body-muted":  "#5c6157",
        "body-green":  "#556053",
        muted:         "#6b7169",
        "muted-green": "#6f7a68",
        label:         "#8a8f80",
        hint:          "#9a9a8b",

        "on-dark":       "#ffffff",
        "on-dark-body":  "#c3ccc4",
        "on-dark-body2": "#dfe4df",
        "on-dark-muted": "#a9b3ab",
        "on-dark-muted2": "#8a948c",
        "on-dark-accent": "#7fe08f",

        danger:        "#e0574a",
        "danger-text": "#c0392b",
        "danger-tint": "#fbece9"
      },
      fontFamily: {
        display: ["var(--font-newsreader)", "Iowan Old Style", "Georgia", "serif"],
        sans:    ["var(--font-plex-sans)", "system-ui", "sans-serif"],
        mono:    ["var(--font-plex-mono)", "ui-monospace", "SFMono-Regular", "monospace"]
      },
      backgroundImage: {
        "green-card":  "linear-gradient(165deg,#eaf5e4,#f2f7ec)",
        "green-card-alt": "linear-gradient(165deg,#e7f5df,#eff7e9)",
        "hero-card":   "linear-gradient(160deg,#e9f4e2,#f0f6ea)",
        "ink-card":    "linear-gradient(165deg,#14201a,#0f1c14)",
        "brand-blob":  "radial-gradient(circle, rgba(0,200,5,.22), transparent 70%)"
      },
      borderRadius: {
        pill: "999px",
        card: "22px",
        hero: "24px",
        step: "20px",
        panel: "16px",
        field: "14px",
        chip: "12px"
      },
      boxShadow: {
        mark:     "0 3px 10px rgba(0,168,5,.28)",
        dot:      "0 0 6px rgba(0,200,5,.6)",
        modal:    "0 24px 60px rgba(20,32,26,.28)",
        dropdown: "0 20px 50px rgba(20,32,26,.24)"
      },
      letterSpacing: {
        eyebrow: ".14em",
        "eyebrow-wide": ".16em",
        "eyebrow-tight": ".1em",
        display: "-.02em",
        "display-tight": "-.03em"
      },
      keyframes: {
        pulse2: { "0%,100%": { opacity: "1" }, "50%": { opacity: ".3" } },
        fade: {
          from: { opacity: "0", transform: "translateY(6px)" },
          to:   { opacity: "1", transform: "none" }
        },
        shimmer: {
          "100%": { transform: "translateX(100%)" }
        }
      },
      animation: {
        pulse2: "pulse2 2s ease infinite",
        fade: "fade .22s ease",
        shimmer: "shimmer 1.4s infinite"
      },
      maxWidth: {
        container: "1200px",
        article: "760px"
      }
    }
  },
  plugins: []
};
export default config;
