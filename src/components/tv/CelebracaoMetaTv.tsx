import { useEffect, useRef } from 'react'
import { somExplosao, somFesta, somFoguete } from '../../lib/tvSom'

// Quanto tempo a celebração fica na tela (a TvPage tira ela depois desse tempo).
export const DURACAO_CELEBRACAO_MS = 12000

const CORES_FOGOS = ['#ffd166', '#06d6a0', '#ef476f', '#118ab2', '#ffffff', '#c084fc', '#fb923c']
const CORES_BONECOS = ['#ffd166', '#06d6a0', '#ef476f', '#60a5fa', '#c084fc', '#fb923c', '#ffffff']

interface Foguete {
  x: number
  y: number
  vy: number
  alvoY: number
  cor: string
}

interface Particula {
  x: number
  y: number
  vx: number
  vy: number
  idade: number
  vida: number
  cor: string
}

// Fogos de artifício num canvas: foguete sobe (assobio), explode em partículas (estouro).
function Fogos({ duracaoMs }: { duracaoMs: number }) {
  const ref = useRef<HTMLCanvasElement>(null)

  useEffect(() => {
    const canvas = ref.current
    if (!canvas) return
    const ctx = canvas.getContext('2d')
    if (!ctx) return

    const ajustar = () => {
      canvas.width = window.innerWidth
      canvas.height = window.innerHeight
    }
    ajustar()
    window.addEventListener('resize', ajustar)

    const foguetes: Foguete[] = []
    const particulas: Particula[] = []
    const inicio = performance.now()
    let proximoLancamento = inicio
    let ultimo = inicio
    let quadro = 0

    const explodir = (x: number, y: number, cor: string) => {
      somExplosao()
      const n = 70
      for (let i = 0; i < n; i++) {
        const angulo = (Math.PI * 2 * i) / n + Math.random() * 0.2
        const velocidade = 2 + Math.random() * 4.5
        particulas.push({
          x,
          y,
          vx: Math.cos(angulo) * velocidade,
          vy: Math.sin(angulo) * velocidade,
          idade: 0,
          vida: 60 + Math.random() * 40,
          cor: Math.random() < 0.2 ? '#ffffff' : cor,
        })
      }
    }

    const lancar = () => {
      const h = canvas.height
      const alvoY = h * (0.12 + Math.random() * 0.35)
      const frames = 36 + Math.random() * 14
      foguetes.push({
        x: canvas.width * (0.1 + Math.random() * 0.8),
        y: h,
        vy: -(h - alvoY) / frames,
        alvoY,
        cor: CORES_FOGOS[Math.floor(Math.random() * CORES_FOGOS.length)],
      })
      somFoguete()
    }

    const loop = (agora: number) => {
      const dt = Math.min((agora - ultimo) / 16.67, 3)
      ultimo = agora
      const restante = duracaoMs - (agora - inicio)

      // Rastro: apaga aos poucos o que já foi desenhado.
      ctx.globalCompositeOperation = 'destination-out'
      ctx.fillStyle = 'rgba(0, 0, 0, 0.22)'
      ctx.fillRect(0, 0, canvas.width, canvas.height)
      ctx.globalCompositeOperation = 'source-over'

      // Novos foguetes enquanto há tempo (para antes do fim, pra última explosão aparecer).
      if (restante > 2500 && agora >= proximoLancamento) {
        lancar()
        proximoLancamento = agora + 450 + Math.random() * 650
      }

      for (let i = foguetes.length - 1; i >= 0; i--) {
        const f = foguetes[i]
        f.y += f.vy * dt
        ctx.fillStyle = f.cor
        ctx.beginPath()
        ctx.arc(f.x, f.y, 3, 0, Math.PI * 2)
        ctx.fill()
        if (f.y <= f.alvoY) {
          explodir(f.x, f.y, f.cor)
          foguetes.splice(i, 1)
        }
      }

      for (let i = particulas.length - 1; i >= 0; i--) {
        const p = particulas[i]
        p.vx *= 0.985
        p.vy = p.vy * 0.985 + 0.06 * dt
        p.x += p.vx * dt
        p.y += p.vy * dt
        p.idade += dt
        const alpha = Math.max(1 - p.idade / p.vida, 0)
        if (alpha <= 0) {
          particulas.splice(i, 1)
          continue
        }
        ctx.globalAlpha = alpha
        ctx.fillStyle = p.cor
        ctx.beginPath()
        ctx.arc(p.x, p.y, 2.4, 0, Math.PI * 2)
        ctx.fill()
      }
      ctx.globalAlpha = 1

      quadro = requestAnimationFrame(loop)
    }

    quadro = requestAnimationFrame(loop)
    return () => {
      cancelAnimationFrame(quadro)
      window.removeEventListener('resize', ajustar)
    }
  }, [duracaoMs])

  return <canvas ref={ref} className="pointer-events-none absolute inset-0 h-full w-full" />
}

// Boneco palito: cabeça, corpo, braços pra cima que acenam, pernas. Pula em ritmo próprio.
function BonecoPalito({ x, cor, atraso, escala }: { x: number; cor: string; atraso: number; escala: number }) {
  return (
    <svg
      viewBox="0 0 60 120"
      className="absolute bottom-[6%]"
      style={{
        left: `${x}%`,
        width: 90 * escala,
        height: 180 * escala,
        animation: `celebra-pula 0.7s ${atraso}s ease-in-out infinite`,
        overflow: 'visible',
      }}
    >
      <g fill="none" stroke={cor} strokeWidth="5" strokeLinecap="round" strokeLinejoin="round">
        <circle cx="30" cy="16" r="11" />
        <line x1="30" y1="27" x2="30" y2="80" />
        <line x1="30" y1="80" x2="14" y2="116" />
        <line x1="30" y1="80" x2="46" y2="116" />
        <g style={{ transformOrigin: '30px 40px', animation: `celebra-braco-esq 0.5s ${atraso}s ease-in-out infinite alternate` }}>
          <line x1="30" y1="40" x2="6" y2="10" />
        </g>
        <g style={{ transformOrigin: '30px 40px', animation: `celebra-braco-dir 0.5s ${atraso}s ease-in-out infinite alternate` }}>
          <line x1="30" y1="40" x2="54" y2="10" />
        </g>
      </g>
    </svg>
  )
}

export default function CelebracaoMetaTv() {
  useEffect(() => {
    somFesta()
  }, [])

  // Bonecos espalhados pela base da tela, com pulos e ritmos diferentes.
  const bonecos = [6, 17, 28, 39, 50, 61, 72, 83, 92].map((x, i) => ({
    x,
    cor: CORES_BONECOS[i % CORES_BONECOS.length],
    atraso: (i * 0.13) % 0.6,
    escala: i % 3 === 1 ? 1.25 : 1,
  }))

  return (
    <div className="pointer-events-none fixed inset-0 z-40 overflow-hidden bg-[#06130f]/75" style={{ animation: 'celebra-entra 0.6s ease-out' }}>
      <style>{`
        @keyframes celebra-entra { 0% { opacity: 0 } 100% { opacity: 1 } }
        @keyframes celebra-pula { 0%, 100% { transform: translateY(0) } 50% { transform: translateY(-46px) } }
        @keyframes celebra-braco-esq { 0% { transform: rotate(-14deg) } 100% { transform: rotate(10deg) } }
        @keyframes celebra-braco-dir { 0% { transform: rotate(14deg) } 100% { transform: rotate(-10deg) } }
        @keyframes celebra-banner { 0%, 100% { transform: translate(-50%, 0) scale(1) } 50% { transform: translate(-50%, 0) scale(1.06) } }
      `}</style>

      <Fogos duracaoMs={DURACAO_CELEBRACAO_MS} />

      {bonecos.map((b, i) => (
        <BonecoPalito key={i} x={b.x} cor={b.cor} atraso={b.atraso} escala={b.escala} />
      ))}

      <div
        className="absolute left-1/2 top-[10%] whitespace-nowrap rounded-3xl border-2 border-[#ffd166] bg-[#00b499] px-12 py-5 text-center text-6xl font-black text-white shadow-2xl"
        style={{ transform: 'translate(-50%, 0)', animation: 'celebra-banner 1s ease-in-out infinite' }}
      >
        META DO DIA BATIDA! 🎉
      </div>
    </div>
  )
}
