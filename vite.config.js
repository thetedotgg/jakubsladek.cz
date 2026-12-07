import { defineConfig } from 'vite'
import { ViteImageOptimizer } from 'vite-plugin-image-optimizer'
import i18nPlugin from './vite-plugin-i18n.js'

export default defineConfig({
  server: {
    port: 3000
  },
  build: {
    outDir: 'dist',
    assetsDir: 'assets',
    cssMinify: true,
    sourcemap: process.env.NODE_ENV === 'development',
    chunkSizeWarningLimit: 800,
    rolldownOptions: {
      input: {
        main: './index.html'
      },
      output: {
        entryFileNames: 'assets/[name].[hash].js',
        chunkFileNames: 'assets/[name].[hash].js',
        assetFileNames: 'assets/[name].[hash].[ext]',
        codeSplitting: {
          groups: [
            { name: 'vendor_gsap', test: /node_modules[\\/]gsap/, priority: 3 },
            { name: 'vendor', test: /node_modules/, priority: 2 },
            { name: 'animations', test: /src[\\/]modules[\\/]animations\.js/, priority: 1 },
            { name: 'effects', test: /src[\\/]effects[\\/]/, priority: 1 },
          ],
        },
      }
    },
    assetsInlineLimit: 2048,
  },
  optimizeDeps: {
    include: ['gsap'],
  },
  publicDir: 'public',
  plugins: [
    ViteImageOptimizer({
      // v2 porovnává celou cestu souboru, ne jen název
      exclude: /(^|\/)(js-|logo)[^/]*$/,
      png: {
        quality: 75,
      },
      jpeg: {
        quality: 75,
        progressive: true,
      },
      jpg: {
        quality: 75,
        progressive: true,
      },
      webp: {
        quality: 75,
        effort: 6,
        nearLossless: false,
      },
      svg: {
        plugins: [
          { name: 'removeViewBox', active: false },
          { name: 'removeEmptyAttrs', active: false },
          { name: 'cleanupIds', active: true },
          { name: 'removeUselessStrokeAndFill', active: true },
        ],
      },
    }),
    i18nPlugin(),
  ],
})