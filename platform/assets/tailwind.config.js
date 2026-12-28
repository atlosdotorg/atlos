const plugin = require('tailwindcss/plugin')

// The Atlos brand palette (Brand Identity Guide v1.0). Named brand colors sit at
// the steps marked below; the other steps are interpolated so that text on
// white or Parchment stays legible.
const slate = { // Parchment 50, Drift 200, Slate 400, Ink 900
  50: '#f5f4ef', 100: '#eceeeb', 200: '#d9dfdd', 300: '#c1cac6', 400: '#8d9b95',
  500: '#64716b', 600: '#4f5a55', 700: '#3e4643', 800: '#343a37', 900: '#2a2e2c', 950: '#1d201f',
}
const orange = { // Dawn 200, Atlos Orange 500
  50: '#fff6ed', 100: '#ffe8d3', 200: '#ffcea2', 300: '#ffb06b', 400: '#ff9436',
  500: '#ff7900', 600: '#ad4d00', 700: '#964300', 800: '#743400', 900: '#532500', 950: '#331700',
}
const verdant = { // Folio 200, Verdant 500
  50: '#f1f7f2', 100: '#e0ede3', 200: '#c1dac8', 300: '#a3caae', 400: '#8dbe9b',
  500: '#7bb38b', 600: '#3f7a50', 700: '#336341', 800: '#284d33', 900: '#1d3825', 950: '#122317',
}
const ledger = { // Stream 200, Ledger 500
  50: '#f1f6f9', 100: '#e5eff4', 200: '#d2e3eb', 300: '#b3cedb', 400: '#9bbfcf',
  500: '#87b1c3', 600: '#3d7089', 700: '#325c70', 800: '#274857', 900: '#1c343f', 950: '#112027',
}
const plume = { // Haze 200, Plume 500
  50: '#faf4fb', 100: '#f4e8f6', 200: '#e9d1ed', 300: '#d3afd9', 400: '#be94c5',
  500: '#aa7cb1', 600: '#865590', 700: '#6d4476', 800: '#55355c', 900: '#3d2642', 950: '#261729',
}
const dispatch = { // Edition 200, Dispatch 500
  50: '#fcf3f5', 100: '#f6e3e7', 200: '#ebc5cd', 300: '#e49dac', 400: '#df7d92',
  500: '#da5f7a', 600: '#b53753', 700: '#942c43', 800: '#732234', 900: '#521826', 950: '#330f17',
}
const highlight = { // Margin 200, Highlight 500
  50: '#fbfde9', 100: '#f5fbcf', 200: '#ecf8a0', 300: '#e2ee6c', 400: '#d9e64a',
  500: '#d0de2e', 600: '#6e7612', 700: '#5a610f', 800: '#464b0c', 900: '#323608', 950: '#1f2105',
}
const sepia = { // Sepia 500
  50: '#f8f6f2', 100: '#f0ece3', 200: '#e2dbcb', 300: '#d1c7b0', 400: '#c0b69c',
  500: '#b1a68a', 600: '#756a4e', 700: '#5f563f', 800: '#4a4331', 900: '#353023', 950: '#211e16',
}

module.exports = {
  content: [
    './js/**/*.js',
    '../lib/**/*.*ex'
  ],
  theme: {
    extend: {
      colors: {
        ink: '#2a2e2c',
        parchment: '#f5f4ef',
        gray: slate,
        neutral: slate,
        orange,
        green: verdant,
        blue: ledger,
        cyan: ledger,
        purple: plume,
        red: dispatch,
        yellow: highlight,
        sepia,
        positive: verdant,
        urge: orange,
        warning: highlight,
        info: ledger,
        critical: dispatch,
      },
      borderRadius: {
        md: '0.25rem',
        lg: '0.375rem',
        xl: '0.75rem',
      },
      boxShadow: {
        sm: '0 1px 2px 0 rgb(42 46 44 / 0.05)',
        DEFAULT: '0 1px 3px 0 rgb(42 46 44 / 0.08)',
        lg: '0 8px 24px -6px rgb(42 46 44 / 0.18)',
        xl: '0 20px 48px -12px rgb(42 46 44 / 0.35)',
      },
    },
    fontFamily: {
      'sans': ['Geist', 'system-ui', 'sans-serif'],
      'serif': ['Newsreader', 'Georgia', 'serif'],
      'mono': ["'Geist Mono'", 'ui-monospace', 'monospace'],
    }
  },
  variants: {},
  plugins: [
    require('@tailwindcss/forms'),
    require('@tailwindcss/typography'),
    require('a17t'),
    plugin(function ({ addVariant }) {
      addVariant('processing', '.processing &', 'processing')
    }),
    plugin(({ addVariant }) => addVariant("drag-item", [".drag-item&", ".drag-item &"])),
    plugin(({ addVariant }) => addVariant("drag-ghost", [".drag-ghost&", ".drag-ghost &"])),
    // Useful for hiding placeholders when dragging; active when there is a sibling with `data-sortable-id` set
    plugin(({ addVariant }) => addVariant("sibling-sortable", ["~ [data-sortable-id] ~ &", "~ [data-sortable-id] &"])),
  ]
};