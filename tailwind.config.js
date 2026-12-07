/** @type {import('tailwindcss').Config} */
export default {
  content: ['./index.html', './src/**/*.{js,jsx}'],
  theme: { extend: { colors: { brand: { 50:'#effcf9',100:'#d8f5ee',500:'#14b8a6',600:'#0d9488',700:'#0f766e',800:'#115e59' } }, boxShadow: { soft:'0 10px 35px rgba(15, 23, 42, .06)' } } },
  plugins: []
}