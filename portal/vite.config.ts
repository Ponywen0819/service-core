import react from '@vitejs/plugin-react'
import { themeInit } from '@ponywen0819/ui-kit/vite'
import { defineConfig } from 'vite'

// themeInit：繪製前套用淺色／深色（輸出 /theme-init.js 外部檔，CSP 不用放寬 inline script）
export default defineConfig({
  plugins: [react(), themeInit()],
})
